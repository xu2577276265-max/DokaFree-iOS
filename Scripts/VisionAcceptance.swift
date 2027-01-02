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

    // Use a detected face as an independent geometric reference for the matte.
    // A spatially inverted or constant mask cannot pass the local checks.
    static func checkSeparation(_ name: String) throws {
        let frame = try image(name)
        let input = CIImage(cgImage: frame)
        let detector = VNDetectFaceRectanglesRequest()
        try makeVisionHandler(frame).perform([detector])
        let pipeline = FilmPipeline()
        guard let face = detector.results?.max(by: { $0.boundingBox.height < $1.boundingBox.height }),
              let mask = pipeline.personMatte(input) else {
            throw CheckFailure(reason: "No native person boundary for \(name)")
        }
        let box = VNImageRectForNormalizedRect(face.boundingBox, frame.width, frame.height)
        let center = box.insetBy(dx: box.width * 0.21, dy: box.height * 0.21).integral
        func sample(_ image: CIImage, _ bounds: CGRect, side: Int) -> [UInt8] {
            let square = image.cropped(to: bounds)
                .transformed(by: CGAffineTransform(translationX: -bounds.minX, y: -bounds.minY))
                .transformed(by: CGAffineTransform(scaleX: CGFloat(side) / bounds.width,
                                                   y: CGFloat(side) / bounds.height))
            var bytes = [UInt8](repeating: 0, count: side * side * 4)
            bytes.withUnsafeMutableBytes { p in
                pipeline.context.render(square, toBitmap: p.baseAddress!, rowBytes: 4 * side,
                    bounds: CGRect(x: 0, y: 0, width: side, height: side),
                    format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
            }
            return bytes
        }
        func mean(_ samples: [UInt8]) -> Double {
            let sum = stride(from: 0, to: samples.count, by: 4).reduce(0) { $0 + Int(samples[$1]) }
            return Double(sum) / Double(samples.count / 4) / 255
        }
        let confidence = mean(sample(mask, center, side: 24))
        try require(confidence > 0.6, "Matte missed face in \(name) \(confidence)")
        let effect = PortraitFinish(style: .flash, strength: 0.8)
        let global = pipeline.applyFinish(effect, to: input)
        let separated = pipeline.applyFinish(effect, to: input, matte: mask)
        let a = sample(global, input.extent, side: 128)
        let b = sample(separated, input.extent, side: 128)
        let m = sample(mask, input.extent, side: 128)
        var dark = 0, light = 0, foreground = 0, background = 0
        for i in stride(from: 0, to: m.count, by: 4) {
            let delta = (0..<3).reduce(0) { $0 + Int(b[i + $1]) - Int(a[i + $1]) }
            if m[i] < 20 { dark += 1; background += delta }
            if m[i] > 235 { light += 1; foreground += delta }
        }
        try require(min(dark, light) > 100, "Insufficient separated pixels in \(name)")
        let fg = Double(foreground) / Double(3 * light)
        let bg = Double(background) / Double(3 * dark)
        print("Subject separation", name, confidence, light, dark, fg, bg)
        try require(fg > 1 && bg < -1, "No measured CCD foreground and background contrast in \(name)")
    }

    static func checkPortrait(_ name: String, standing: Bool, preview: Bool = false) throws {
        let pixels = try image(name)
        let handler: VNImageRequestHandler
        let retryHandler: VNImageRequestHandler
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
            retryHandler = VNImageRequestHandler(ciImage: small, options: [:])
            print("Portrait preview", name, small.extent)
        } else {
            handler = makeVisionHandler(pixels)
            retryHandler = makeVisionHandler(pixels)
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
            let size = preview ? CGSize(width: 480, height: 640) : CGSize(width: pixels.width, height: pixels.height)
            let half = PortraitVision.measure(faces: found, framing: .half, imageSize: size,
                                               includePose: true, perform: perform)
            try require(half.faces.first?.eyes != nil, "Eye landmarks missing from \(name)")
            if let face = half.faces.first {
                let boxOnly = PortraitFace(box: face.box, eyes: nil)
                let recovered = PortraitVision.checkedEyes {
                    PortraitVision.recoverEyes(for: boxOnly, imageSize: size) { request in
                        do { try retryHandler.perform([request]); return true }
                        catch { return false }
                    }
                }
                try require(recovered?.eyes != nil && recovered?.lids == .open,
                            "Independent same-frame landmark recovery failed")
                print("Rechecked eyes on current portrait", preview)
                let quality = VNDetectFaceCaptureQualityRequest()
                quality.inputFaceObservations = found
                try handler.perform([quality])
                let score = Double(quality.results?.first?.faceCaptureQuality ?? -1)
                print("Moment check", preview, "eyes", face.lids, "quality", score, "direction", face.facing)
                try require((0...1).contains(score) && score > 0, "No native face capture quality")
                try require(face.lids == .open, "Failed to confirm open eyes on the reference portrait")
                if !preview {
                    let detail = PortraitReadings.measure(pixels, face: face.box)
                    print("Face check", detail)
                    try require((detail.clarity ?? 0) >= 0.20, "Missed detail in the test portrait")
                    if let eyes = face.eyes { try exerciseShutter(pixels, eyes: eyes) }
                }
            }
            print("Eye landmarks confirmed", name)
        }
    }

    // Re-render a chart at small offsets. Re-detect the face, lids and detail
    // from every image, never supplying an eye state to the decision code.
    // Only the camera motion, timestamps and focus state are controlled.
    static func exerciseShutter(_ portrait: CGImage, eyes: NormalizedPoint) throws {
        let extent = CGRect(x: 0, y: 0, width: 384, height: 512)
        let source = CIImage(cgImage: portrait)
        let context = CIContext(options: [.cacheIntermediates: false])
        let background = CIImage(color: CIColor(red: 0.35, green: 0.35, blue: 0.35)).cropped(to: extent)
        let dx = extent.midX - CGFloat(eyes.x) * source.extent.width
        let dy = extent.height * 0.72 - (1 - CGFloat(eyes.y)) * source.extent.height
        var trigger = PortraitTrigger()
        var stability = PortraitStability()
        var readiness = PortraitReadiness()
        var eyeTrack = PortraitEyeTrack()
        var planner = PortraitPlanner()
        var open = 0, fires = 0, countdown = Set<Int>()
        trigger.arm(at: 0)
        for i in 0..<20 {
            let now = Double(i) * 0.20
            let offset = CGFloat([0, 1, 0, -1][i % 4])
            let chart = source.transformed(by: CGAffineTransform(translationX: dx.rounded() + offset,
                                                                   y: dy.rounded()))
                .composited(over: background).cropped(to: extent)
            guard let bitmap = context.createCGImage(chart, from: extent) else {
                throw CheckFailure(reason: "Cannot render the native portrait sequence")
            }
            let handler = makeVisionHandler(bitmap)
            let detector = VNDetectFaceRectanglesRequest()
            try handler.perform([detector])
            let measured = PortraitVision.measure(faces: detector.results ?? [], framing: .half,
                                                  imageSize: extent.size) { request in
                do { try handler.perform([request]); return true }
                catch { return false }
            }
            guard let current = measured.faces.first, measured.faces.count == 1 else {
                throw CheckFailure(reason: "Expected one subject in native shutter test at frame \(i)")
            }
            let face = eyeTrack.update(current)
            let field = PortraitReadings.measure(bitmap, face: face.box)
            let plan = planner.plan(face: face.box, hints: PoseHints(facing: face.facing),
                                    field: field, others: [], preference: .automatic)
            var state = PortraitGuide.evaluate(faces: [face], body: measured.body,
                                                framing: .half, tiltDeg: 0, placement: plan.placement)
            state.detectedFaces = measured.faces.map(\.box)
            readiness.apply(&state, eyes: face.lids, reading: field, rotation: 0,
                            validLevel: true, obstructed: !plan.obstacle.isEmpty)
            let result = stability.update(state, at: now)
            if result.portraitEyesOpen { open += 1 }
            let step = trigger.update(result, at: now, fresh: true, focusing: false)
            if case .countdown(let n) = step { countdown.insert(n) }
            if step == .fire {
                try require(result.locked && result.portraitEyesOpen && now >= 1.88, "Premature shutter")
                fires += 1
            }
            print("Native shutter", i, face.lids, result.cue, step, field.clarity ?? -1)
        }
        print("Shutter sequence measured", open, "of 20 open, decisions", fires)
        try require(countdown == Set([1, 2]) && fires == 1 && !trigger.armed,
                    "Apple Vision did not reach a single stable shutter decision")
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
        try checkSeparation("portrait.png")
        try checkSeparation("standing.jpg")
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
