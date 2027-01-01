import CoreImage
import Foundation
import ImageIO
#if canImport(UIKit)
import UIKit
#endif
import Vision
#if targetEnvironment(simulator)
import CoreML
#endif

/// Analyze the unfiltered still. Cancelling the calling task also cancels the
/// current Vision request and prevents the remaining requests from starting.
enum OnDevicePhotoAnalyzer {
    enum Failure: LocalizedError {
        case unreadableImage
        case visionUnavailable

        var errorDescription: String? {
            switch self {
            case .unreadableImage: return "无法读取这张照片，请换一张照片再试。"
            case .visionUnavailable: return "本机暂时无法分析照片，请稍后重试。"
            }
        }
    }

    #if canImport(UIKit)
    static func analyze(_ image: UIImage,
                        portraitDetected: (@MainActor @Sendable () -> Void)? = nil) async throws -> PhotoInsights {
        try Task.checkCancellation()
        guard let pixels = image.cgImage.map({ CIImage(cgImage: $0) }) ?? image.ciImage else {
            throw Failure.unreadableImage
        }
        return try await analyze(Source(pixels: pixels, orientation: exif(image.imageOrientation)),
                                 portraitDetected: portraitDetected)
    }
    #endif

    static func analyze(_ image: CGImage,
                        orientation: CGImagePropertyOrientation = .up) async throws -> PhotoInsights {
        try await analyze(Source(pixels: CIImage(cgImage: image), orientation: orientation))
    }

    // CIImage is an immutable recipe. No mutable UIKit objects cross the actor boundary.
    private struct Source: @unchecked Sendable {
        let pixels: CIImage
        let orientation: CGImagePropertyOrientation
    }

    #if canImport(UIKit)
    private static func exif(_ orientation: UIImage.Orientation) -> CGImagePropertyOrientation {
        // UIImage.Orientation and the EXIF enum use different raw values.
        switch orientation {
        case .up: return .up
        case .down: return .down
        case .left: return .left
        case .right: return .right
        case .upMirrored: return .upMirrored
        case .downMirrored: return .downMirrored
        case .leftMirrored: return .leftMirrored
        case .rightMirrored: return .rightMirrored
        @unknown default: return .up
        }
    }
    #endif
    private static let worker = Worker()

    private static func analyze(_ source: Source,
                                portraitDetected: (@MainActor @Sendable () -> Void)? = nil) async throws -> PhotoInsights {
        let runner = RequestRunner()
        return try await withTaskCancellationHandler {
            let insights = try await worker.run(source, using: runner, portraitDetected: portraitDetected)
            try Task.checkCancellation()
            return insights
        } onCancel: {
            runner.cancel()
        }
    }

    /// Serialize stills off the main actor so quick changes to the selected
    /// photo do not run several large image pipelines at the same time.
    private actor Worker {
        #if targetEnvironment(simulator)
        private lazy var context = CIContext(options: [.cacheIntermediates: false, .useSoftwareRenderer: true])
        #else
        private lazy var context = CIContext(options: [.cacheIntermediates: false])
        #endif
        private var controls: [([PhotoLabel], PhotoInsights.Aesthetics)] = []

        func run(_ source: Source, using runner: RequestRunner,
                 portraitDetected: (@MainActor @Sendable () -> Void)?) async throws -> PhotoInsights {
            try Task.checkCancellation()
            let image = try autoreleasepool { try render(source) }
            let handler = makeVisionHandler(image)

            let faceArea = try runner.perform(VNDetectFaceRectanglesRequest(), on: handler) { request in
                (request.results ?? []).reduce(0.0) { largest, face in
                    let box = face.boundingBox
                    return max(largest, Double(box.width * box.height))
                }
            }
            // The classifier gives an unequivocal face priority over every label.
            // Let that user start editing while the slower independent models load.
            if let portraitDetected, let faceArea,
               PhotoSceneClassifier.classify([], largestFaceArea: faceArea, brightness: nil) == .portrait {
                try Task.checkCancellation()
                await portraitDetected()
                try Task.checkCancellation()
            }
            let labels = try classify(handler, using: runner)
            let light = brightness(of: image)
            let scene = PhotoSceneClassifier.classify(
                labels ?? [], largestFaceArea: faceArea ?? 0, brightness: light
            )
            let aesthetics = try score(handler, using: runner)
            #if DEBUG && targetEnvironment(simulator)
            print("Vision still", image.width, image.height, light as Any, aesthetics, (labels ?? []).prefix(5))
            #endif
            let text = try recognizeText(handler, using: runner)
            try Task.checkCancellation()
            if let labels, VisionSelfCheck.needsControl(labels),
               try matchesControl(labels, aesthetics, using: runner) {
                guard let estimate = ImageFeatures.estimate(image: image, faceArea: faceArea ?? 0,
                                                            text: text) else { throw Failure.visionUnavailable }
                #if DEBUG
                print("Vision self-check failed. Using local image features:", estimate.scene.rawValue)
                #endif
                return estimate
            }
            if labels == nil, text == nil, scene == .unknown {
                guard case .score = aesthetics else { throw Failure.visionUnavailable }
            }
            return PhotoInsights(aesthetics: aesthetics, scene: scene,
                                 tags: labels.map { PhotoSceneClassifier.tags(for: $0) }, text: text)
        }

        private func classify(_ handler: VNImageRequestHandler,
                              using runner: RequestRunner) throws -> [PhotoLabel]? {
            try runner.perform(VNClassifyImageRequest(), on: handler) { request in
                (request.results ?? []).map { PhotoLabel($0.identifier, confidence: $0.confidence) }
            }
        }

        /// Some runtimes report success while returning an input-independent
        /// output. Check ambiguous distributions against a synthetic chart.
        /// Only the chart's results are cached. No user pixels are retained.
        private func matchesControl(_ labels: [PhotoLabel], _ aesthetics: PhotoInsights.Aesthetics,
                                    using runner: RequestRunner) throws -> Bool {
            guard case .score = aesthetics else { return false }
            while controls.count < 2 {
                guard let chart = CGContext(data: nil, width: 400, height: 400, bitsPerComponent: 8,
                                            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
                else { return false }
                if controls.isEmpty {
                    chart.setFillColor(red: 0.04, green: 0.15, blue: 0.75, alpha: 1)
                    chart.fill(CGRect(x: 0, y: 0, width: 400, height: 400))
                    chart.setFillColor(red: 0.94, green: 0.8, blue: 0.2, alpha: 1)
                    for i in 0..<4 {
                        chart.fillEllipse(in: CGRect(x: 100 * i, y: 100 * i, width: 96, height: 96))
                    }
                } else {
                    for i in 0..<16 {
                        chart.setFillColor(gray: CGFloat(i) / 15, alpha: 1)
                        chart.fill(CGRect(x: 25 * i, y: 0, width: 25, height: 400))
                    }
                }
                guard let bitmap = chart.makeImage() else { return false }
                let handler = makeVisionHandler(bitmap)
                guard let values = try classify(handler, using: runner) else { return false }
                let baseline = try score(handler, using: runner)
                guard case .score = baseline else { return false }
                controls.append((Array(values.prefix(5)), baseline))
            }
            let a = controls[0], b = controls[1]
            // A JPEG sometimes perturbs the output more than the two
            // unrelated controls do. Compare those independently as well.
            return VisionSelfCheck.repeatsControl(a.0, a.1, control: b.0, controlScore: b.1)
                || VisionSelfCheck.repeatsControl(labels, aesthetics, control: a.0, controlScore: a.1)
                || VisionSelfCheck.repeatsControl(labels, aesthetics, control: b.0, controlScore: b.1)
        }

        private func score(_ handler: VNImageRequestHandler,
                           using runner: RequestRunner) throws -> PhotoInsights.Aesthetics {
            guard #available(iOS 18.0, macOS 15.0, *) else { return .needsIOS18 }
            #if compiler(>=6.0)
            return try runner.perform(VNCalculateImageAestheticsScoresRequest(), on: handler) {
                PhotoInsights.Aesthetics.fromVision($0.results?.first?.overallScore)
            } ?? .unavailable
            #else
            // Xcode 15's SDK predates the aesthetics request.
            return .unavailable
            #endif
        }

        private func recognizeText(_ handler: VNImageRequestHandler,
                                   using runner: RequestRunner) throws -> String? {
            try Task.checkCancellation()
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = true
            let supported = (try? request.supportedRecognitionLanguages()) ?? []
            let languages = ["zh-Hans", "en-US", "zh-Hant"].filter { supported.contains($0) }
            if languages.isEmpty {
                request.automaticallyDetectsLanguage = true
            } else {
                request.recognitionLanguages = languages
            }
            return try runner.perform(request, on: handler) { completed in
                (completed.results ?? []).compactMap {
                    $0.topCandidates(1).first?.string.trimmingCharacters(in: .whitespacesAndNewlines)
                }.filter { !$0.isEmpty }.joined(separator: "\n")
            }
        }

        /// Compose EXIF rotation, translation and scaling before rasterizing.
        /// The single upright RGBA8 analysis bitmap is at most 16 MiB.
        private func render(_ source: Source) throws -> CGImage {
            let bounds = source.pixels.extent
            guard !bounds.isEmpty, !bounds.isInfinite, !bounds.isNull else {
                throw Failure.unreadableImage
            }
            let upright = source.pixels.oriented(source.orientation)
            let rect = upright.extent
            let scale = min(1, 2048 / max(rect.width, rect.height))
            let resized = upright
                .transformed(by: CGAffineTransform(translationX: -rect.minX, y: -rect.minY))
                .transformed(by: CGAffineTransform(scaleX: scale, y: scale), highQualityDownsample: true)
            let target = CGRect(x: 0, y: 0, width: max(1, (rect.width * scale).rounded()),
                                height: max(1, (rect.height * scale).rounded()))
            guard let image = context.createCGImage(resized, from: target, format: .RGBA8,
                                                    colorSpace: CGColorSpace(name: CGColorSpace.sRGB)) else {
                throw Failure.unreadableImage
            }
            return image
        }

        private func brightness(of image: CGImage) -> Double? {
            let side = 32
            guard let sample = CGContext(data: nil, width: side, height: side,
                                         bitsPerComponent: 8, bytesPerRow: side,
                                         space: CGColorSpaceCreateDeviceGray(),
                                         bitmapInfo: CGImageAlphaInfo.none.rawValue),
                  let data = sample.data else { return nil }
            sample.interpolationQuality = .medium
            sample.draw(image, in: CGRect(x: 0, y: 0, width: CGFloat(side), height: CGFloat(side)))
            return withExtendedLifetime(sample) {
                let values = UnsafeRawBufferPointer(start: data, count: side * side)
                return Double(values.reduce(0) { $0 + Int($1) }) / Double(values.count * 255)
            }
        }
    }

    /// Owned by a single task. Only the cancellation handler can race with
    /// the worker, and the reference it reads is always protected by the lock.
    private final class RequestRunner: @unchecked Sendable {
        private let lock = NSLock()
        private var active: VNRequest?

        func cancel() {
            let request = lock.withLock { active }
            request?.cancel()
        }

        /// A failed request yields nil. A successful request always invokes
        /// its extractor, including when no labels or text were detected.
        func perform<R: VNRequest, Value>(_ request: R, on handler: VNImageRequestHandler,
                                          extract: (R) -> Value) throws -> Value? {
            try Task.checkCancellation()
            #if targetEnvironment(simulator)
            configureSimulatorVision(request)
            #endif
            lock.withLock { active = request }
            defer { lock.withLock { active = nil } }
            try Task.checkCancellation()
            do {
                try autoreleasepool { try handler.perform([request]) }
            } catch {
                try Task.checkCancellation()
                return nil
            }
            try Task.checkCancellation()
            return extract(request)
        }
    }
}

// Give Vision an upright, fully populated sRGB image. In particular, do not
// depend on a GPU-backed lazy CGImage when the simulator runs headless.
func makeVisionHandler(_ image: CGImage) -> VNImageRequestHandler {
    #if targetEnvironment(simulator)
    var buffer: CVPixelBuffer?
    let result = CVPixelBufferCreate(nil, image.width, image.height, kCVPixelFormatType_32BGRA,
                                     nil, &buffer)
    if result == kCVReturnSuccess, let buffer,
       CVPixelBufferLockBaseAddress(buffer, []) == kCVReturnSuccess {
        let bitmap = CGContext(data: CVPixelBufferGetBaseAddress(buffer),
                               width: image.width, height: image.height,
                               bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
                               space: CGColorSpace(name: CGColorSpace.sRGB)!,
                               bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue |
                                   CGImageAlphaInfo.premultipliedFirst.rawValue)
        bitmap?.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        bitmap?.flush()
        CVPixelBufferUnlockBaseAddress(buffer, [])
        if bitmap != nil { return VNImageRequestHandler(cvPixelBuffer: buffer, options: [:]) }
    }
    #endif
    return VNImageRequestHandler(cgImage: image, options: [:])
}

#if targetEnvironment(simulator)
// A simulator may not expose the hardware accelerators available on
// an iPhone. Only select a CPU where Vision reports support for it.
func configureSimulatorVision(_ request: VNRequest) {
    request.usesCPUOnly = true
    if #available(iOS 17.0, *) {
        guard let stages = try? request.supportedComputeStageDevices else { return }
        for (stage, devices) in stages {
            for device in devices {
                guard case .cpu = device else { continue }
                request.setComputeDevice(device, for: stage)
                break
            }
        }
    } else {
        request.usesCPUOnly = true
    }
}
#endif
