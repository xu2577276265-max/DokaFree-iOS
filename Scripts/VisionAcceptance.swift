// Builds the shipping analyzer / portrait measurements against native Vision.
// No simulator workaround, precomputed observations, or results enter this run.
import CoreText
import CoreImage
import Foundation
import ImageIO
import Vision

@main
enum VisionAcceptance {
    struct CheckFailure: LocalizedError {
        let reason: String
        var errorDescription: String? { reason }
    }

    static func require(_ ok: Bool, _ message: String) throws {
        guard ok else { throw CheckFailure(reason: message) }
    }

    static func image(_ name: String) throws -> CGImage {
        let file = URL(fileURLWithPath: "UITests").appendingPathComponent(name)
        guard let source = CGImageSourceCreateWithURL(file as CFURL, nil),
              let pixels = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else { throw CheckFailure(reason: "Unreadable \(name)") }
        return pixels
    }

    static func checkPortrait(_ name: String, standing: Bool, preview: Bool = false) throws {
        let pixels = try image(name)
        let handler: VNImageRequestHandler
        if preview {
            let input = CIImage(cgImage: pixels)
            let size = input.extent
            let width = min(size.width, size.height * 0.75)
            let height = min(size.height, size.width / 0.75)
            let crop = CGRect(x: size.midX - width / 2, y: size.midY - height / 2,
                              width: width, height: height)
            let scale = min(1, 640 / height)
            let small = input.cropped(to: crop)
                .transformed(by: CGAffineTransform(translationX: -crop.minX, y: -crop.minY))
                .transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            handler = VNImageRequestHandler(ciImage: small, options: [:])
            print("Portrait preview", name, small.extent)
        } else {
            handler = makeVisionHandler(pixels)
        }
        let faces = VNDetectFaceRectanglesRequest()
        try handler.perform([faces])
        let found = faces.results ?? []
        try require(!found.isEmpty, "No face in \(name)")
        func perform(_ request: VNRequest) -> Bool {
            do { try handler.perform([request]); return true }
            catch { print("Vision request failed", error.localizedDescription); return false }
        }
        let measurement = PortraitVision.measure(faces: found, framing: .full, perform: perform)
        let state = PortraitGuide.evaluate(faces: measurement.faces, body: measurement.body,
                                           framing: .full, tiltDeg: 0)
        print("Full body", name, "faces", state.portraitFaceCount, "ankles",
              state.portraitFeetVisible, "guidance", state.cue)
        try require(state.hasSubject && state.portraitFaceCount == 1, "Subject lost in \(name)")
        try require(state.portraitFeetVisible == standing, "Wrong ankle evidence for \(name)")
        if standing {
            try require(measurement.body?.hasBothAnkles == true && !state.portraitSilhouette,
                        "Standing portrait requires two skeletal ankle observations")
        } else {
            try require(!state.locked && !state.portraitSilhouette, "Cropped body marked complete")
            let half = PortraitVision.measure(faces: found, framing: .half, perform: perform)
            try require(half.faces.first?.eyes != nil, "Eye landmarks missing from \(name)")
            print("Eye landmarks confirmed", name)
        }
    }

    static func checkText() async throws {
        guard let ctx = CGContext(data: nil, width: 1080, height: 460, bitsPerComponent: 8,
                                  bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { throw CheckFailure(reason: "OCR card context unavailable") }
        ctx.setFillColor(gray: 1, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: 1080, height: 460))
        ctx.setFillColor(gray: 0, alpha: 1)
        let font = CTFontCreateWithName("PingFangSC-Semibold" as CFString, 98, nil)
        for (i, text) in ["DOKA 2026", "胶片相机"].enumerated() {
            let string = NSAttributedString(string: text,
                                           attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font])
            ctx.textPosition = CGPoint(x: 80, y: 282 - 170 * i)
            CTLineDraw(CTLineCreateWithAttributedString(string), ctx)
        }
        guard let card = ctx.makeImage() else { throw CheckFailure(reason: "OCR card missing") }
        let report = try await OnDevicePhotoAnalyzer.analyze(card)
        let text = (report.text ?? "").filter { !$0.isWhitespace }
        print("OCR", text)
        try require(text.contains("DOKA2026") && text.contains("胶片相机"), "Bilingual OCR failed")
    }

    static func checkCompression(_ name: String, _ scene: PhotoScene) async throws {
        let url = URL(fileURLWithPath: "UITests").appendingPathComponent(name)
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                        kCGImageSourceThumbnailMaxPixelSize: 480]
        let bytes = NSMutableData()
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let small = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              let writer = CGImageDestinationCreateWithData(bytes, "public.jpeg" as CFString, 1, nil)
        else { throw CheckFailure(reason: "Could not prepare JPEG") }
        CGImageDestinationAddImage(writer, small, [kCGImageDestinationLossyCompressionQuality: 0.76] as CFDictionary)
        guard CGImageDestinationFinalize(writer), let jpeg = CGImageSourceCreateWithData(bytes, nil),
              let compressed = CGImageSourceCreateImageAtIndex(jpeg, 0, nil)
        else { throw CheckFailure(reason: "Could not load compressed image") }
        let results = try await OnDevicePhotoAnalyzer.analyze(compressed)
        print("JPEG model", name, results.scene.rawValue, results.aesthetics)
        try require(!results.usesImageFeatures && results.scene == scene, "Native JPEG analysis failed for \(name)")
        if scene != .portrait {
            for pixels in [try image(name), compressed] {
                let estimate = ImageFeatures.estimate(image: pixels, faceArea: 0, text: nil)
                print("Feature estimate", name, pixels.width, estimate?.scene.rawValue ?? "nil")
                try require(estimate?.scene == scene, "Feature estimate failed for \(name)")
            }
        }
    }

    static func run() async throws {
        let examples: [(String, PhotoScene, String)] = [
            ("portrait.png", .portrait, "doka_portrait"), ("coffee.png", .food, "kodak_gold"),
            ("landscape.jpg", .landscape, "fuji_chrome"), ("night.jpg", .night, "cinestill_800t")
        ]
        var scores = Set<Int>(), tags = Set<[String]>()
        for (name, expected, film) in examples {
            let report = try await OnDevicePhotoAnalyzer.analyze(image(name))
            try require(!report.usesImageFeatures, "Native model was replaced by an estimate for \(name)")
            let ranked = report.tags ?? []
            let films = report.scene.suggestedFilms.map(\.id)
            print("Vision", name, report.scene.rawValue, report.aesthetics,
                  ranked.joined(separator: ","), films.joined(separator: ","))
            guard case let .score(value) = report.aesthetics else {
                throw CheckFailure(reason: "Native Vision score missing for \(name)")
            }
            try require((0...100).contains(value), "Invalid score")
            try require(!ranked.isEmpty, "No object labels in \(name)")
            try require(report.scene == expected, "Expected \(expected.rawValue) from \(name)")
            try require(films.first == film && films.count == 2, "Wrong film choices for \(name)")
            scores.insert(value)
            tags.insert(ranked)
            try await checkCompression(name, expected)
        }
        try require(scores.count >= 3 && tags.count == 4, "Indistinguishable model outputs")
        try checkPortrait("standing.jpg", standing: true)
        try checkPortrait("portrait.png", standing: false)
        try checkPortrait("standing.jpg", standing: true, preview: true)
        try checkPortrait("portrait.png", standing: false, preview: true)
        try await checkText()
        print("Native Vision acceptance passed")
    }

    static func main() async {
        do { try await run() }
        catch {
            print("::error::\(error.localizedDescription)")
            exit(1)
        }
    }
}
