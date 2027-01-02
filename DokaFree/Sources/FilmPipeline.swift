import CoreImage
import CoreImage.CIFilterBuiltins
import ImageIO
import Metal
import UIKit
import Vision

/// Measure illumination only. A darker face in even light is not backlighting.
enum PortraitLight {
    /// Measure the difference between cheeks rather than targeting one
    /// complexion. A side-lit face receives a small, local fill on its dark side.
    static func sideFill(left: Double, right: Double, manualEV: Double) -> Double {
        guard (0...1).contains(left), (0...1).contains(right), manualEV.isFinite else { return 0 }
        let weight = max(0, 1 - abs(manualEV) / 0.6)
        return weight * min(0.24, max(0, abs(left-right) - 0.12) * 0.9)
    }

    static func colorWeight(saturation: Double, warmth: Double, light: Double,
                            manualEV: Double) -> Double {
        guard saturation.isFinite, warmth.isFinite, (0...1).contains(light), manualEV.isFinite else { return 0 }
        let risk = max(0, saturation - 0.22) * 0.57 + abs(warmth) * 0.40 + max(0, light - 0.64) * 0.52
        return min(0.56, 0.30 + risk) * max(0, 1 - abs(manualEV) / 0.6)
    }

    static func correctionEV(face: Double, scene: Double, manualEV: Double) -> Double {
        guard (0...1).contains(face), (0...1).contains(scene), manualEV.isFinite else { return 0 }
        // Give priority to the photographer's EV slider, including its endpoints.
        let weight = max(0, 1 - abs(manualEV) / 0.6)
        if face > 0.74 {
            return -weight * min(0.25, (face - 0.74) * 1.5)
        }
        let backlight = max(0, scene - face - 0.10)
        let headroom = max(0, 0.48 - face)
        return weight * min(0.50, backlight * 1.6, headroom * 1.8)
    }
}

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

    private func averageColor(in image: CIImage) -> (r: Double, g: Double, b: Double)? {
        let avg = CIFilter.areaAverage()
        avg.inputImage = image
        avg.extent = image.extent
        guard let output = avg.outputImage else { return nil }
        var pixel = [UInt8](repeating: 128, count: 4)
        context.render(
            output,
            toBitmap: &pixel,
            rowBytes: 4,
            bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
            format: .RGBA8,
            colorSpace: CGColorSpaceCreateDeviceRGB()
        )
        return (Double(pixel[0]) / 255, Double(pixel[1]) / 255, Double(pixel[2]) / 255)
    }

    func computeAutoRetouch(for image: CIImage, photographerId: String) -> FilmParams {
        let rgb = averageColor(in: image) ?? (r: 0.48, g: 0.48, b: 0.48)
        return CompositionSolver.computeRetouchAdjustments(
            meanR: rgb.r, meanG: rgb.g, meanB: rgb.b, photographerId: photographerId)
    }

    /// Re-detect faces on the actual cropped still. Viewfinder boxes can be stale
    /// when the subject moves between preview and the shutter callback.
    func meteredInput(_ image: CIImage, photographerId: String, manualEV: Double,
                      autoRetouch: Bool, portraitMetering: Bool) -> CIImage {
        preparePortrait(image, photographerId: photographerId, manualEV: manualEV,
                        autoRetouch: autoRetouch, portraitMetering: portraitMetering).image
    }

    struct MeteredPortrait {
        let image: CIImage
        var colorMask: CIImage? = nil

        func protectColor(_ film: CIImage, monochrome: Bool) -> CIImage {
            guard !monochrome, let colorMask else { return film }
            // Borrow a fraction of the original chroma, retaining the
            // graded luminance, local texture and grain. No skin-tone target.
            let color = image.applyingFilter("CIColorBlendMode", parameters: [kCIInputBackgroundImageKey: film])
            let blend = CIFilter.blendWithAlphaMask()
            blend.inputImage = color
            blend.backgroundImage = film
            blend.maskImage = colorMask
            return (blend.outputImage ?? film).cropped(to: film.extent)
        }
    }

    func preparePortrait(_ image: CIImage, photographerId: String, manualEV: Double,
                         autoRetouch: Bool, portraitMetering: Bool) -> MeteredPortrait {
        let plain = MeteredPortrait(image: image)
        guard portraitMetering, autoRetouch, photographerId == "romy" else { return plain }
        let bounds = image.extent
        guard !bounds.isEmpty, !bounds.isInfinite, abs(manualEV) < 0.6 else { return plain }
        let scale = min(1, 512 / max(bounds.width, bounds.height))
        let sample = image
            .transformed(by: CGAffineTransform(translationX: -bounds.minX, y: -bounds.minY))
            .transformed(by: CGAffineTransform(scaleX: scale, y: scale), highQualityDownsample: true)
        let sampleRect = CGRect(x: 0, y: 0, width: floor(bounds.width * scale), height: floor(bounds.height * scale))
        guard min(sampleRect.width, sampleRect.height) >= 16,
              let thumbnail = context.createCGImage(sample, from: sampleRect, format: .RGBA8,
                                                    colorSpace: CGColorSpace(name: CGColorSpace.sRGB)) else { return plain }
        let request = VNDetectFaceRectanglesRequest()
        #if targetEnvironment(simulator)
        configureSimulatorVision(request)
        #endif
        do {
            try VNImageRequestHandler(cgImage: thumbnail, options: [:]).perform([request])
        } catch {
            return plain
        }
        let faces = (request.results ?? []).filter { $0.confidence >= 0.5 }.map(\.boundingBox)
        return portraitTreatment(image, sample: CIImage(cgImage: thumbnail), faces: faces, manualEV: manualEV)
    }

    /// Normalized Vision rectangles and CIImage extents both start at bottom left.
    /// Apply the correction before the film so grain and colour are still rendered once.
    func adjustPortrait(_ image: CIImage, sample: CIImage, faces: [CGRect], manualEV: Double) -> CIImage {
        portraitTreatment(image, sample: sample, faces: faces, manualEV: manualEV).image
    }

    func portraitTreatment(_ image: CIImage, sample: CIImage, faces: [CGRect], manualEV: Double) -> MeteredPortrait {
        func luminance(_ source: CIImage) -> Double? {
            guard let rgb = averageColor(in: source) else { return nil }
            return 0.299 * rgb.r + 0.587 * rgb.g + 0.114 * rgb.b
        }
        func denormalize(_ box: CGRect, in extent: CGRect) -> CGRect {
            CGRect(x: extent.minX + box.minX * extent.width, y: extent.minY + box.minY * extent.height,
                   width: box.width * extent.width, height: box.height * extent.height)
        }
        let unit = CGRect(x: 0, y: 0, width: 1, height: 1)
        func area(_ box: CGRect) -> CGFloat { box.width * box.height }
        var boxes: [CGRect] = []
        for face in faces {
            let box = face.intersection(unit)
            guard !box.isEmpty, area(box) >= 0.002, !boxes.contains(box) else { continue }
            boxes.append(box)
        }
        boxes.sort { area($0) > area($1) }
        guard !boxes.isEmpty, abs(manualEV) < 0.6, let scene = luminance(sample) else {
            return MeteredPortrait(image: image)
        }
        var result = image
        var colorMask: CIImage?
        for box in boxes.prefix(4) {
            let region = denormalize(box, in: sample.extent)
            let center = region.insetBy(dx: region.width * 0.18, dy: region.height * 0.15)
            guard min(center.width, center.height) >= 6,
                  let color = averageColor(in: sample.cropped(to: center.integral)) else { continue }
            let face = 0.299 * color.r + 0.587 * color.g + 0.114 * color.b
            let ev = PortraitLight.correctionEV(face: face, scene: scene, manualEV: manualEV)
            let frame = denormalize(box, in: image.extent)
            let spread = max(color.r, color.g, color.b) - min(color.r, color.g, color.b)
            let amount = CGFloat(PortraitLight.colorWeight(saturation: spread, warmth: color.r-color.b,
                                                          light: face, manualEV: manualEV))
            // Encode the weight in alpha. A gray sRGB colour would be
            // linearised in the working space, attenuating cheek protection.
            // Stretch the falloff to the detected face, including the chin.
            let local = CIFilter.radialGradient()
            local.center = .zero
            local.radius0 = Float(frame.width * 0.32)
            local.radius1 = Float(frame.width * 0.61)
            local.color0 = CIColor(red: 1, green: 1, blue: 1, alpha: amount)
            local.color1 = CIColor(red: 1, green: 1, blue: 1, alpha: 0)
            let oval = CGAffineTransform(translationX: frame.midX, y: frame.midY)
                .scaledBy(x: 1, y: frame.height / frame.width)
            if let patch = local.outputImage?.transformed(by: oval).cropped(to: image.extent) {
                colorMask = colorMask.map { existing in
                    patch.applyingFilter("CIMaximumCompositing", parameters: [kCIInputBackgroundImageKey: existing])
                } ?? patch
            }
            let halves = center.divided(atDistance: center.width / 2, from: .minXEdge)
            let left = luminance(sample.cropped(to: halves.slice.integral)) ?? face
            let right = luminance(sample.cropped(to: halves.remainder.integral)) ?? face
            let fill = min(max(0, 0.50 - max(0, ev)),
                           PortraitLight.sideFill(left: left, right: right, manualEV: manualEV))
            guard abs(ev) > 0.005 || fill > 0.005 else { continue }
            let mask = CIFilter.radialGradient()
            mask.center = CGPoint(x: frame.midX, y: frame.midY)
            mask.radius0 = Float(min(frame.width, frame.height) * 0.30)
            mask.radius1 = Float(max(frame.width, frame.height) * 0.92)
            mask.color0 = .white
            mask.color1 = .black

            var adjusted: CIImage?
            if ev > 0 {
                // In linear light x + k*x*(1-x) lifts shadows and pins white.
                let multiplier: Double = exp2(ev)
                let linear: CGFloat = CGFloat(multiplier)
                let quadratic: CGFloat = CGFloat(1.0 - multiplier)
                let curve = CIFilter.colorPolynomial()
                curve.inputImage = image
                let coefficients = CIVector(x: 0, y: linear, z: quadratic, w: 0)
                curve.redCoefficients = coefficients
                curve.greenCoefficients = coefficients
                curve.blueCoefficients = coefficients
                adjusted = curve.outputImage
            } else {
                let exposure = CIFilter.exposureAdjust()
                exposure.inputImage = image
                exposure.ev = Float(ev)
                adjusted = exposure.outputImage
            }
            guard var corrected = adjusted, let gradient = mask.outputImage else { continue }
            if fill > 0.005 {
                let side = CIFilter.radialGradient()
                side.center = CGPoint(x: frame.midX + frame.width * (left < right ? -0.22 : 0.22), y: frame.midY)
                side.radius0 = Float(frame.width * 0.08)
                side.radius1 = Float(frame.width * 0.52)
                side.color0 = .white
                side.color1 = .black
                let lift = CIFilter.colorPolynomial()
                lift.inputImage = corrected
                let k = CGFloat(exp2(fill))
                let c = CIVector(x: 0, y: k, z: 1-k, w: 0)
                lift.redCoefficients = c
                lift.greenCoefficients = c
                lift.blueCoefficients = c
                let mix = CIFilter.blendWithMask()
                mix.maskImage = side.outputImage?.cropped(to: image.extent)
                mix.inputImage = lift.outputImage
                mix.backgroundImage = corrected
                corrected = mix.outputImage ?? corrected
            }
            let blend = CIFilter.blendWithMask()
            blend.inputImage = corrected
            blend.backgroundImage = result
            blend.maskImage = gradient.cropped(to: image.extent)
            // All faces use the same original so overlapping masks cannot stack exposure.
            if let output = blend.outputImage { result = output.cropped(to: image.extent) }
        }
        return MeteredPortrait(image: result, colorMask: colorMask)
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
               exposureEV: Double, autoRetouch: Bool, portraitMetering: Bool = false,
               finish: PortraitFinish = .classic) -> UIImage? {
        if filterId == "natural" { return original }
        guard let cgImage = original.cgImage,
              let preset = FilmPreset.all.first(where: { $0.id == filterId }) else { return nil }
        let source = CIImage(cgImage: cgImage)
        let retouch = autoRetouch ? computeAutoRetouch(for: source, photographerId: photographerId) : nil
        let params = CompositionSolver.merge(base: preset.params, extraEV: exposureEV, retouch: retouch)
        let input = preparePortrait(source, photographerId: photographerId, manualEV: exposureEV,
                                 autoRetouch: autoRetouch, portraitMetering: portraitMetering)
        let film = apply(to: input.image, params: params)
        let effect = finish.applicable(to: filterId)
        let mask = effect.amount > 0 ? personMatte(source) : nil
        let finished = applyFinish(effect, to: film, matte: mask)
        return renderUIImage(input.protectColor(finished, monochrome: params.mono), scale: original.scale)
    }
}
