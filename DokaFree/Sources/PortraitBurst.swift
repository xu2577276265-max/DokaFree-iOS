import CoreImage
import ImageIO
import UIKit
import Vision

/// Only compressed captures plus small contact prints survive selection.
/// Full-size alternatives are decoded on demand. There is no disk cache.
struct PortraitBurst {
    struct Frame {
        let encoded: Data
        let preview: UIImage
        let measurement: PortraitTake
    }
    let ratio: AspectRatioMode
    let frames: [Frame]
    let recommended: Int
    var selected: Int

    var estimatedBytes: Int {
        frames.reduce(0) { sum, frame in
            let cg = frame.preview.cgImage
            return sum + frame.encoded.count + (cg?.bytesPerRow ?? 0) * (cg?.height ?? 0)
        }
    }

    var title: String {
        if !frames[recommended].measurement.subject { return "未确认主角，保留首张" }
        return "AI 推荐第 \(recommended + 1) 张"
    }
}

extension FilmPipeline {
    func capturedSource(_ data: Data, ratio: AspectRatioMode) -> UIImage? {
        guard let ci = CIImage(data: data, options: [.applyOrientationProperty: true]) else { return nil }
        return renderUIImage(cropToAspect(ci, ratio: ratio))
    }

    private func takePreview(_ data: Data, ratio: AspectRatioMode) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let settings: [CFString: Any] = [
            kCGImageSourceThumbnailMaxPixelSize: 720,
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, settings as CFDictionary) else { return nil }
        let cropped = cropToAspect(CIImage(cgImage: image), ratio: ratio)
        return context.createCGImage(cropped, from: cropped.extent, format: .RGBA8,
                                     colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
    }

    func compareBurst(_ payloads: [Data], ratio: AspectRatioMode, anchor: CGRect?) -> PortraitBurst? {
        var frames = [PortraitBurst.Frame]()
        // Never transfer a quality score between unrelated faces. Anchor the
        // comparison to the selected face or the first usable photograph.
        var subject = anchor
        for bytes in payloads.prefix(3) {
            autoreleasepool {
                guard let bitmap = takePreview(bytes, ratio: ratio) else { return }
                let take = Self.evaluateTake(bitmap, anchor: &subject)
                frames.append(.init(encoded: bytes, preview: UIImage(cgImage: bitmap), measurement: take))
            }
        }
        guard let index = PortraitTake.winner(frames.map(\.measurement)) else { return nil }
        return PortraitBurst(ratio: ratio, frames: frames, recommended: index, selected: index)
    }

    static func evaluateTake(_ bitmap: CGImage, anchor: inout CGRect?) -> PortraitTake {
        let handler = makeVisionHandler(bitmap)
        func perform(_ request: VNRequest) -> Bool {
            #if targetEnvironment(simulator)
            configureSimulatorVision(request)
            if request is VNDetectFaceLandmarksRequest {
                do { try makeVisionHandler(bitmap).perform([request]); return true } catch { return false }
            }
            #endif
            do { try handler.perform([request]); return true } catch { return false }
        }
        let detector = VNDetectFaceRectanglesRequest()
        guard perform(detector) else { return .init() }
        let faces: [(face: VNFaceObservation, box: CGRect)] = (detector.results ?? []).compactMap { item in
            guard let box = PortraitVision.viewfinderBox(item) else { return nil }
            return (item, box)
        }
        guard !faces.isEmpty else { return .init() }
        let index: Int
        if let expected = anchor {
            var pin = PortraitPin(box: expected)
            guard let match = pin.match(faces.map { $0.box }) else { return .init() }
            index = match
        } else {
            index = faces.indices.max { faces[$0].box.height < faces[$1].box.height } ?? 0
            anchor = faces[index].box
        }
        let chosen = faces[index]
        let area = chosen.box
        let quality = VNDetectFaceCaptureQualityRequest()
        quality.inputFaceObservations = [chosen.face]
        var value: Double?
        if perform(quality), let q = quality.results?.first?.faceCaptureQuality, q.isFinite {
            value = Double(q)
        }
        let landmark = PortraitVision.measure(faces: [chosen.face], framing: .half,
                                              imageSize: CGSize(width: bitmap.width, height: bitmap.height),
                                              perform: perform)
        let metrics = PortraitReadings.measure(bitmap, face: area)
        let deviation = anchor.map { Double(hypot(area.midX - $0.midX, area.midY - $0.midY)) / 0.25 } ?? 0
        return PortraitTake(subject: true, eyes: landmark.faces.first?.lids ?? .unknown,
                            clarity: metrics.clarity, light: metrics.light, quality: value,
                            clipped: metrics.clipped, deviation: deviation)
    }
}
