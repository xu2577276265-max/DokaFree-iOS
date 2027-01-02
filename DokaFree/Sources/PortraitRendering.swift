import CoreImage
import CoreImage.CIFilterBuiltins
import UIKit
import Vision

extension FilmPipeline {
    /// Resolve eyes and ankle positions on demand from the upright original.
    /// Failed or ambiguous detections do not cause a speculative center crop.
    func portraitFrames(_ original: UIImage) -> [PortraitCrop] {
        guard let cg = original.cgImage else { return [] }
        let source = CIImage(cgImage: cg)
        let ratio = min(1, 768 / CGFloat(max(cg.width, cg.height)))
        let small = source.transformed(by: CGAffineTransform(scaleX: ratio, y: ratio), highQualityDownsample: true)
        guard let frame = context.createCGImage(small, from: small.extent.integral, format: .RGBA8,
                                                colorSpace: CGColorSpace(name: CGColorSpace.sRGB)) else { return [] }
        let handler = makeVisionHandler(frame)
        func perform(_ request: VNRequest) -> Bool {
            #if targetEnvironment(simulator)
            configureSimulatorVision(request)
            if request is VNDetectFaceLandmarksRequest {
                do { try makeVisionHandler(frame).perform([request]); return true } catch { return false }
            }
            #endif
            do { try handler.perform([request]); return true } catch { return false }
        }
        let detector = VNDetectFaceRectanglesRequest()
        guard perform(detector), let faces = detector.results, !faces.isEmpty else { return [] }
        let portrait = PortraitVision.measure(faces: faces, framing: .half, perform: perform)
        let body = portrait.faces.count == 1 ?
            PortraitVision.measure(faces: faces, framing: .full, perform: perform).body : nil
        return PortraitCrop.proposals(size: source.extent.size, faces: portrait.faces, body: body)
    }

    /// A matte comes from the oriented, ungraded original, never from a
    /// preview frame. No masks are written to the camera roll or disk.
    func personMatte(_ original: CIImage) -> CIImage? {
        let rect = original.extent
        guard !rect.isEmpty, !rect.isInfinite else { return nil }
        let scale = min(1, 640 / max(rect.width, rect.height))
        let sample = original.transformed(by: CGAffineTransform(translationX: -rect.minX, y: -rect.minY))
            .transformed(by: CGAffineTransform(scaleX: scale, y: scale), highQualityDownsample: true)
        guard let bitmap = context.createCGImage(sample, from: sample.extent.integral,
                                                  format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        else { return nil }
        let request = VNGeneratePersonSegmentationRequest()
        request.qualityLevel = .balanced
        request.outputPixelFormat = kCVPixelFormatType_OneComponent8
        #if targetEnvironment(simulator)
        configureSimulatorVision(request)
        #endif
        let handler = makeVisionHandler(bitmap)
        guard (try? handler.perform([request])) != nil,
              let buffer = request.results?.first?.pixelBuffer,
              Self.hasPersonBoundary(buffer) else { return nil }
        let mask = CIImage(cvPixelBuffer: buffer, options: [.colorSpace: NSNull()])
        let scaled = mask.transformed(by: CGAffineTransform(scaleX: rect.width / mask.extent.width,
                                                            y: rect.height / mask.extent.height))
            .transformed(by: CGAffineTransform(translationX: rect.minX, y: rect.minY))
        return scaled.clampedToExtent()
            .applyingGaussianBlur(sigma: max(0.8, min(rect.width, rect.height) * 0.003))
            .cropped(to: rect)
    }

    /// Reject empty, uniform and nearly full-frame segmentation results.
    static func hasPersonBoundary(_ buffer: CVPixelBuffer) -> Bool {
        guard CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_OneComponent8,
              CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else { return false }
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let p = CVPixelBufferGetBaseAddress(buffer)?.assumingMemoryBound(to: UInt8.self) else { return false }
        let w = CVPixelBufferGetWidth(buffer), h = CVPixelBufferGetHeight(buffer)
        let row = CVPixelBufferGetBytesPerRow(buffer)
        var dark = 0, light = 0, total = 0
        for y in stride(from: 0, to: h, by: max(1, h / 48)) {
            for x in stride(from: 0, to: w, by: max(1, w / 48)) {
                let v = p[y * row + x]
                if v < 70 { dark += 1 }
                if v > 185 { light += 1 }
                total += 1
            }
        }
        return min(dark, light) > max(2, total / 100)
    }

    /// Use the same colour transform for the viewfinder and the saved photo.
    /// The still path can additionally separate the subject from the background.
    func applyFinish(_ effect: PortraitFinish, to film: CIImage, matte: CIImage? = nil) -> CIImage {
        guard effect.amount > 0, let cube = effect.style.cube else { return film }
        let bounds = film.extent
        let toned = film.applyingFilter("CILinearToSRGBToneCurve")
            .applyingFilter("CIColorCube", parameters: [
                "inputCubeDimension": PortraitStyle.dimension, "inputCubeData": cube
            ])
            .applyingFilter("CISRGBToneCurveToLinear")
        var output = toned
        if let matte {
            let person: CIImage
            let background: CIImage
            switch effect.style {
            case .classic: return film
            case .flash:
                // Lift mid-tones without raising white or blowing out the face.
                let curve = CIFilter.colorPolynomial()
                curve.inputImage = toned
                let coefficients = CIVector(x: 0, y: 1.58, z: -0.58, w: 0)
                curve.redCoefficients = coefficients
                curve.greenCoefficients = coefficients
                curve.blueCoefficients = coefficients
                person = (curve.outputImage ?? toned).applyingFilter("CISharpenLuminance",
                                                                      parameters: ["inputSharpness": 0.24])
                background = toned.applyingFilter("CIExposureAdjust", parameters: ["inputEV": -0.46])
            case .cream:
                person = toned.applyingFilter("CINoiseReduction",
                                               parameters: ["inputNoiseLevel": 0.018, "inputSharpness": 0.45])
                background = toned
            case .cinema, .night, .sunset:
                let weight = effect.style == .night ? 0.48 : 0.69
                person = blend(film, toned, amount: weight)
                background = toned
            }
            let mixed = CIFilter.blendWithMask()
            mixed.inputImage = person
            mixed.backgroundImage = background
            mixed.maskImage = matte
            output = mixed.outputImage ?? toned
        }
        return blend(film, output, amount: effect.amount).cropped(to: bounds)
    }

    private func blend(_ input: CIImage, _ output: CIImage, amount: Double) -> CIImage {
        guard amount > 0 else { return input }
        if amount >= 1 { return output }
        return input.applyingFilter("CIDissolveTransition", parameters: [
            kCIInputTargetImageKey: output, kCIInputTimeKey: amount
        ])
    }

    /// A contact sheet always starts with one shared base print. Changing the
    /// chosen look never compounds the previous effect or decodes six originals.
    func styleThumbnails(for photo: CapturedPhoto, filterId: String, strength: Double,
                         side: CGFloat = 384) -> [PortraitStyle: UIImage] {
        guard let cg = photo.source(for: photo.crop)?.cgImage else { return [:] }
        let scale = min(1, side / CGFloat(max(cg.width, cg.height)))
        let raw = CIImage(cgImage: cg).transformed(by: CGAffineTransform(scaleX: scale, y: scale),
                                                  highQualityDownsample: true)
        let adjustments = photo.autoRetouch ? computeAutoRetouch(for: raw, photographerId: photo.photographerId) : nil
        let params = CompositionSolver.merge(base: FilmPreset.byId(filterId).params,
                                             extraEV: photo.exposureEV, retouch: adjustments)
        let metered = preparePortrait(raw, photographerId: photo.photographerId, manualEV: photo.exposureEV,
                                   autoRetouch: photo.autoRetouch,
                                   portraitMetering: photo.photographerId == "romy")
        let base = apply(to: metered.image, params: params, includeGrain: false)
        let mask = personMatte(raw)
        var prints = [PortraitStyle: UIImage]()
        for style in PortraitStyle.allCases {
            let effect = PortraitFinish(style: style, strength: strength)
            let print = applyFinish(effect, to: base, matte: mask)
            prints[style] = renderUIImage(metered.protectColor(print, monochrome: params.mono))
        }
        return prints
    }
}
