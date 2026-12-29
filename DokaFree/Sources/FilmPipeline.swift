import CoreImage
import CoreImage.CIFilterBuiltins
import ImageIO
import Metal
import UIKit

final class FilmPipeline {
    let device: MTLDevice?
    let context: CIContext

    init() {
        let dev = MTLCreateSystemDefaultDevice()
        self.device = dev
        if let dev {
            self.context = CIContext(mtlDevice: dev, options: [.cacheIntermediates: false])
        } else {
            self.context = CIContext(options: [.useSoftwareRenderer: true, .cacheIntermediates: false])
        }
    }

    func cropToAspect(_ image: CIImage, ratio: AspectRatioMode) -> CIImage {
        let extent = image.extent
        guard extent.width > 0, extent.height > 0 else { return image }
        let targetAspect = CGFloat(ratio.widthOverHeight)
        let currentAspect = extent.width / extent.height

        var cropRect = extent
        if currentAspect > targetAspect {
            let newW = extent.height * targetAspect
            cropRect.origin.x += (extent.width - newW) * 0.5
            cropRect.size.width = newW
        } else {
            let newH = extent.width / targetAspect
            cropRect.origin.y += (extent.height - newH) * 0.5
            cropRect.size.height = newH
        }
        // Keep the crop inside the sensor bounds, on whole pixels.
        cropRect = CGRect(x: cropRect.minX.rounded(), y: cropRect.minY.rounded(),
                          width: cropRect.width.rounded(), height: cropRect.height.rounded())
            .intersection(extent)
        return image.cropped(to: cropRect)
            .transformed(by: CGAffineTransform(translationX: -cropRect.origin.x, y: -cropRect.origin.y))
    }

    func apply(to input: CIImage, params: FilmParams, includeGrain: Bool = true) -> CIImage {
        var img = input
        let extent = img.extent

        // 1. Exposure EV
        if abs(params.exposure) > 0.005 {
            let exp = CIFilter.exposureAdjust()
            exp.inputImage = img
            exp.ev = Float(params.exposure)
            if let out = exp.outputImage { img = out }
        }

        // 2. White Balance Warmth & Tint
        if abs(params.warmth) > 0.005 || abs(params.tint) > 0.005 {
            let temp = CIFilter.temperatureAndTint()
            temp.inputImage = img
            temp.neutral = CIVector(x: 6500, y: 0)
            let targetKelvin = 6500.0 - params.warmth * 2600.0
            let targetTint = params.tint * 80.0
            temp.targetNeutral = CIVector(x: targetKelvin, y: targetTint)
            if let out = temp.outputImage { img = out }
        }

        // 3. Contrast & Saturation / Monochrome
        if params.mono {
            let bw = CIFilter.colorMonochrome()
            bw.inputImage = img
            bw.color = CIColor(red: 0.96, green: 0.95, blue: 0.93)
            bw.intensity = 1.0
            if let out = bw.outputImage { img = out }
        }
        let ctrl = CIFilter.colorControls()
        ctrl.inputImage = img
        ctrl.contrast = Float(params.contrast)
        ctrl.saturation = params.mono ? 0.0 : Float(params.saturation)
        ctrl.brightness = Float(params.fade * 0.25)
        if let out = ctrl.outputImage { img = out }

        // 4. Filmic shadow lift (fade) + subtle split-tone bias
        let s = params.shadowRGB
        let h = params.highlightRGB
        if params.fade > 0.001 || s.0 != 0 || s.1 != 0 || s.2 != 0 || h.0 != 0 || h.1 != 0 || h.2 != 0 {
            let mat = CIFilter.colorMatrix()
            mat.inputImage = img
            let scale = 1.0 - params.fade * 0.65
            mat.rVector = CIVector(x: scale + h.0 * 0.55, y: 0, z: 0, w: 0)
            mat.gVector = CIVector(x: 0, y: scale + h.1 * 0.55, z: 0, w: 0)
            mat.bVector = CIVector(x: 0, y: 0, z: scale + h.2 * 0.55, w: 0)
            mat.biasVector = CIVector(
                x: params.fade * 0.45 + s.0 * 0.5,
                y: params.fade * 0.45 + s.1 * 0.5,
                z: params.fade * 0.45 + s.2 * 0.5,
                w: 0
            )
            if let out = mat.outputImage { img = out }
        }

        // 5. Highlight Halation Bloom
        if params.halation > 0.02 {
            let bloom = CIFilter.bloom()
            bloom.inputImage = img
            bloom.intensity = Float(params.halation * 0.65)
            bloom.radius = Float(max(6.0, min(extent.width, extent.height) * 0.012))
            if let out = bloom.outputImage { img = out.cropped(to: extent) }
        }

        // 6. Lens Vignette
        if params.vignette > 0.01 {
            let vig = CIFilter.vignette()
            vig.inputImage = img
            vig.intensity = Float(params.vignette * 1.45)
            vig.radius = 1.65
            if let out = vig.outputImage { img = out }
        }

        // 7. Organic Silver-Halide Film Grain
        if includeGrain && params.grain > 0.005 {
            if let noise = CIFilter.randomGenerator().outputImage?.cropped(to: extent) {
                let monoNoise = CIFilter.colorMatrix()
                monoNoise.inputImage = noise
                let g = params.grain * 0.65
                monoNoise.rVector = CIVector(x: g, y: 0, z: 0, w: 0)
                monoNoise.gVector = CIVector(x: g, y: 0, z: 0, w: 0)
                monoNoise.bVector = CIVector(x: g, y: 0, z: 0, w: 0)
                monoNoise.aVector = CIVector(x: 0, y: 0, z: 0, w: g * 2.2)
                if let grainImg = monoNoise.outputImage {
                    let blend = CIFilter.softLightBlendMode()
                    blend.inputImage = grainImg
                    blend.backgroundImage = img
                    if let out = blend.outputImage { img = out.cropped(to: extent) }
                }
            }
        }

        // Split toning can reintroduce a colour cast after desaturation.
        if params.mono {
            let grayscale = CIFilter.colorControls()
            grayscale.inputImage = img
            grayscale.saturation = 0
            if let out = grayscale.outputImage { img = out }
        }
        return img.cropped(to: extent)
    }

    func computeAutoRetouch(for image: CIImage, photographerId: String) -> FilmParams {
        let avg = CIFilter.areaAverage()
        avg.inputImage = image
        avg.extent = image.extent
        guard let output = avg.outputImage else {
            return CompositionSolver.computeRetouchAdjustments(meanR: 0.48, meanG: 0.48, meanB: 0.48, photographerId: photographerId)
        }
        var pixel = [UInt8](repeating: 128, count: 4)
        context.render(
            output,
            toBitmap: &pixel,
            rowBytes: 4,
            bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
            format: .RGBA8,
            colorSpace: CGColorSpaceCreateDeviceRGB()
        )
        return CompositionSolver.computeRetouchAdjustments(
            meanR: Double(pixel[0]) / 255.0,
            meanG: Double(pixel[1]) / 255.0,
            meanB: Double(pixel[2]) / 255.0,
            photographerId: photographerId
        )
    }

    func renderUIImage(_ ciImage: CIImage, scale: CGFloat = 1) -> UIImage? {
        let bounds = ciImage.extent
        guard !bounds.isEmpty, !bounds.isInfinite,
              let cg = context.createCGImage(ciImage, from: bounds) else { return nil }
        return UIImage(cgImage: cg, scale: scale, orientation: .up)
    }

    /// Materialize orientation once, preserving every pixel of an imported image.
    func uprightOriginal(_ image: UIImage) -> UIImage? {
        if image.imageOrientation == .up, image.cgImage != nil { return image }
        guard let source = image.cgImage.map({ CIImage(cgImage: $0) }) ?? image.ciImage else { return nil }
        let orientation: CGImagePropertyOrientation
        switch image.imageOrientation {
        case .up: orientation = .up
        case .upMirrored: orientation = .upMirrored
        case .down: orientation = .down
        case .downMirrored: orientation = .downMirrored
        case .left: orientation = .left
        case .leftMirrored: orientation = .leftMirrored
        case .right: orientation = .right
        case .rightMirrored: orientation = .rightMirrored
        @unknown default: return nil
        }
        return renderUIImage(source.oriented(orientation), scale: image.scale)
    }

    /// Both the first render and subsequent filter changes start from the same original.
    func grade(_ original: UIImage, filterId: String, photographerId: String,
               exposureEV: Double, autoRetouch: Bool) -> UIImage? {
        if filterId == "natural" { return original }
        guard let cgImage = original.cgImage,
              let preset = FilmPreset.all.first(where: { $0.id == filterId }) else { return nil }
        let source = CIImage(cgImage: cgImage)
        let retouch = autoRetouch ? computeAutoRetouch(for: source, photographerId: photographerId) : nil
        let params = CompositionSolver.merge(base: preset.params, extraEV: exposureEV, retouch: retouch)
        return renderUIImage(apply(to: source, params: params), scale: original.scale)
    }
}
