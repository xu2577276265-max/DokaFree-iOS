// A camera chart on a neutral background simulates field of view and reframing.
// Only the input pixels and the frame timestamps are controlled by this test.
// Every observation, turn of the ring and print uses the camera implementation.
import CoreImage
import SwiftUI
import UIKit
import XCTest
@testable import DokaFree

@MainActor
final class PortraitSequenceTests: XCTestCase {
    private let size = CGSize(width: 768, height: 1024)
    private let steps: [Double] = [0.5, 1, 1.5, 2, 2.5, 3]

    private func frame(_ chart: UIImage?, zoom: Double = 1, pan: CGPoint = .zero) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor(white: 0.22, alpha: 1).setFill()
            context.fill(CGRect(origin: .zero, size: size))
            let factor = CGFloat(zoom)
            let origin = CGPoint(x: size.width * (0.5 + pan.x), y: size.height * (0.5 + pan.y))
            chart?.draw(in: CGRect(x: origin.x - 260 * factor, y: origin.y - 157 * factor,
                                   width: 592 * factor, height: 592 * factor))
        }
    }

    private func measure(_ image: UIImage, with analyzer: VisionAnalyzer) async throws -> CompositionState {
        let pixels = CIImage(cgImage: try XCTUnwrap(image.cgImage))
        let done = expectation(description: "Romy delivered the next frame")
        var result: CompositionState?
        analyzer.analyzeIfReady(ciImage: pixels, photographerId: "romy", framing: .half) { state in
            result = state
            done.fulfill()
        }
        await fulfillment(of: [done], timeout: 45)
        let observation = try XCTUnwrap(result)
        print("Romy frame", observation.portraitFaceCount, observation.subject.x,
              observation.subject.y, observation.portraitBox as Any, observation.cue)
        print("Romy check", "eyes", observation.portraitEyesOpen, "sharpness",
              observation.portraitClarity ?? -1, "hold", observation.holdPortraitAlignment,
              "warning", observation.captureWarning, "advice", observation.poseAdvice)
        return observation
    }

    // Use the same encoded input as the UI test in the app process as well.
    // Every mode starts a fresh tracker. Check the return independently from
    // the accessibility layer and log all 12 observations, including misses.
    func testFramingReturnOnSameInput() async throws {
        #if DEBUG && targetEnvironment(simulator)
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "portrait", withExtension: "png"))
        let image = try XCTUnwrap(UIImage(contentsOfFile: url.path))
        var data = try XCTUnwrap(image.jpegData(compressionQuality: 0.87))
        for side: CGFloat in [720, 560, 440] where data.base64EncodedString().count > 100_000 {
            let small = try XCTUnwrap(image.preparingThumbnail(of: CGSize(width: side, height: side)))
            data = try XCTUnwrap(small.jpegData(compressionQuality: 0.8))
        }
        let camera = CameraManager()
        camera.showPortraitSample(try XCTUnwrap(UIImage(data: data)), framing: .half)
        var reads: [CompositionState] = []
        for (index, framing) in [PortraitFraming.half, .closeUp, .full, .half].enumerated() {
            if index > 0 { camera.portraitFraming = framing }
            let deadline = ProcessInfo.processInfo.systemUptime + 40
            while !camera.composition.hasSubject && ProcessInfo.processInfo.systemUptime < deadline {
                try await Task.sleep(nanoseconds: 100_000_000)
            }
            let result = camera.composition
            XCTAssertTrue(result.hasSubject)
            XCTAssertEqual(result.portraitFaceCount, 1)
            reads.append(result)
        }
        XCTAssertFalse(reads[2].portraitFeetVisible)
        XCTAssertFalse(reads[2].locked)
        XCTAssertTrue(reads[2].cue.contains("脚"))
        XCTAssertEqual(reads[0].portraitTracksEyes, reads[3].portraitTracksEyes)
        XCTAssertEqual(reads[0].cue, reads[3].cue)
        XCTAssertLessThanOrEqual(abs(reads[0].score - reads[3].score), 2)
        XCTAssertLessThan(hypot(reads[0].target.x - reads[3].target.x,
                                reads[0].target.y - reads[3].target.y), 0.012)
        print("Revisit half frame", reads[0].portraitTracksEyes, reads[3].portraitTracksEyes,
              reads[0].score, reads[3].score, reads[3].cue)
        #else
        XCTFail("Requires the debug simulator input")
        #endif
    }

    func testReframeLockPrintAndLoseSubject() async throws {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "portrait", withExtension: "png"))
        let chart = try XCTUnwrap(UIImage(contentsOfFile: url.path))
        let analyzer = VisionAnalyzer()
        analyzer.startMotionUpdates()
        defer { analyzer.stopMotionUpdates() }
        let distant = frame(chart)
        var planner = PortraitZoom()
        var start = CompositionState.initial
        var zoom: Double?
        for i in 0..<3 {
            if i > 0 { try await Task.sleep(nanoseconds: 250_000_000) }
            start = try await measure(distant, with: analyzer)
            XCTAssertEqual(start.portraitFaceCount, 1)
            XCTAssertFalse(start.locked)
            zoom = planner.next(start, framing: .half, current: 1, steps: steps, at: 0.25 * Double(i))
            if i < 2 { XCTAssertNil(zoom) }
        }
        let chosen = try XCTUnwrap(zoom)
        XCTAssertTrue(steps.contains(chosen) && chosen > 1 && chosen <= 2.5)
        let enlarged = frame(chart, zoom: chosen)
        analyzer.resetTracking()
        let guide = try await measure(enlarged, with: analyzer)
        let before = try XCTUnwrap(start.portraitBox)
        let after = try XCTUnwrap(guide.portraitBox)
        XCTAssertEqual(Double(after.height / before.height), chosen, accuracy: 0.28)
        XCTAssertFalse(guide.locked)
        let shift = CGPoint(x: guide.target.x - guide.subject.x, y: guide.target.y - guide.subject.y)
        XCTAssertLessThan(shift.y, -0.06)
        print("Romy zoom", chosen, "pan", shift)
        let aligned = frame(chart, zoom: chosen, pan: shift)
        analyzer.resetTracking()
        var stability = PortraitStability()
        var voice = PortraitVoice()
        var ready = CompositionState.initial
        var alignedFrames = 0
        for i in 0..<7 {
            if i > 0 { try await Task.sleep(nanoseconds: 220_000_000) }
            let detected = try await measure(aligned, with: analyzer)
            let time = 2 + Double(i) * 0.22
            alignedFrames += 1
            XCTAssertEqual(detected.portraitFaceCount, 1)
            XCTAssertLessThan(hypot(detected.target.x - detected.subject.x, detected.target.y - detected.subject.y), 0.061)
            XCTAssertNil(planner.next(detected, framing: .half, current: chosen, steps: steps, at: time))
            ready = stability.update(detected, at: time)
            let prompt = voice.prompt(ready, at: time)
            if !detected.captureWarning.isEmpty {
                XCTAssertFalse(ready.locked, "A warning must stop the shutter even if the position is correct")
                XCTAssertFalse(prompt?.contains("按下快门") == true)
            }
            if ready.locked {
                XCTAssertGreaterThanOrEqual(i, 2)
                XCTAssertTrue(detected.locked && detected.captureWarning.isEmpty)
                XCTAssertEqual(prompt, ready.cue)
                break
            }
            XCTAssertFalse(prompt?.contains("按下快门") == true)
        }
        XCTAssertTrue(ready.locked)
        XCTAssertEqual(ready.cue, "已对齐 · 按下快门")
        print("Romy confirmed position samples", alignedFrames)
        try await exerciseDirector(aligned, ready: ready, analyzer: analyzer)
        let pipeline = FilmPipeline()
        let film = AIPhotographer.byId("romy").defaultFilterId
        let output = try XCTUnwrap(pipeline.grade(aligned, filterId: film, photographerId: "romy",
                                                  exposureEV: 0, autoRetouch: true, portraitMetering: true))
        XCTAssertEqual(output.size, aligned.size)
        XCTAssertNotEqual(try XCTUnwrap(output.pngData()), try XCTUnwrap(aligned.pngData()))
        try await Task.sleep(nanoseconds: 220_000_000)
        let blank = try await measure(frame(nil), with: analyzer)
        let releaseTime = 2 + Double(alignedFrames + 6) * 0.22
        let lost = stability.update(blank, at: releaseTime)
        XCTAssertFalse(lost.hasSubject)
        XCTAssertFalse(lost.locked)
        XCTAssertEqual(lost.score, 0)
        XCTAssertNil(voice.prompt(lost, at: releaseTime))
        XCTAssertNil(planner.next(lost, framing: .half, current: chosen, steps: steps, at: releaseTime))
        try attach([(distant, start, "1× · \(start.cue)"),
                    (enlarged, guide, "\(chosen.formatted())× · \(guide.cue)"),
                    (aligned, ready, ready.cue),
                    (output, nil, "成片 · Doka 人像")])
        print("Romy sequence passed: zoom, reframe, green, voice cue, print, release")
    }

    // Place a vertical obstruction in the sky of the test target. The face
    // pixels and optics do not change. Both measurements go through the
    // real analyzer. The simulator supplies no IMU or physical shutter.
    private func exerciseDirector(_ aligned: UIImage, ready: CompositionState,
                                  analyzer: VisionAnalyzer) async throws {
        let face = try XCTUnwrap(ready.detectedFaces.first)
        let x = face.midX * size.width
        let sky = (face.midY - 0.76 * face.height) * size.height
        XCTAssertGreaterThan(sky, 30)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let blocked = UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            aligned.draw(at: .zero)
            UIColor(white: 0.30, alpha: 1).setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: size.width, height: sky))
            UIColor.white.setFill()
            ctx.fill(CGRect(x: x - 7, y: 0, width: 14, height: sky))
        }
        var obstruction = CompositionState.initial
        for _ in 0..<3 {
            try await Task.sleep(nanoseconds: 220_000_000)
            obstruction = try await measure(blocked, with: analyzer)
        }
        XCTAssertTrue(obstruction.subjectClutter, obstruction.poseAdvice)
        XCTAssertTrue(obstruction.poseAdvice.contains("竖线"), obstruction.poseAdvice)
        XCTAssertFalse(obstruction.locked)
        var cleared = CompositionState.initial
        for _ in 0..<3 {
            try await Task.sleep(nanoseconds: 220_000_000)
            cleared = try await measure(aligned, with: analyzer)
        }
        XCTAssertFalse(cleared.subjectClutter)
        XCTAssertTrue(cleared.locked, cleared.cue)
        var shutter = PortraitTrigger()
        shutter.arm(at: 0)
        for i in 0...10 {
            XCTAssertNotEqual(shutter.update(obstruction, at: Double(i)/5, fresh: true, focusing: false), .fire)
        }
        // Exercise the production state machine even on runtimes that do not
        // support landmarks. Log measured eyes separately from controlled inputs.
        var stable = cleared
        XCTAssertGreaterThan(stable.portraitClarity ?? 0, 0.2)
        stable.portraitStill = true
        stable.portraitEyesOpen = true
        var blink = stable
        var eyeCheck = PortraitReadiness()
        let reading = PortraitReadings(light: stable.portraitLight, clarity: stable.portraitClarity)
        for _ in 0..<2 {
            blink = stable
            eyeCheck.apply(&blink, eyes: .closed, reading: reading, rotation: 0,
                           validLevel: true, obstructed: false)
        }
        XCTAssertFalse(blink.locked)
        XCTAssertTrue(blink.cue.contains("眨眼"))
        var steps = [PortraitTrigger.Step]()
        for i in 11...43 {
            let state = i == 18 ? blink : stable
            let step = shutter.update(state, at: Double(i)/5, fresh: true, focusing: false)
            if i == 19 { XCTAssertEqual(step, .countdown(2)) }
            if i <= 26 { XCTAssertNotEqual(step, .fire) }
            steps.append(step)
        }
        XCTAssertEqual(steps.filter { $0 == .fire }.count, 1)
        XCTAssertEqual(steps.last, .off)
        print("Romy director passed: obstruction, cleared, simulated blink, countdown restart, fire once",
              "observedEyesOpen", cleared.portraitEyesOpen)
        try attach([(blocked, obstruction, obstruction.poseAdvice),
                    (aligned, cleared, "移开障碍 · 重新对齐"),
                    (aligned, blink, "模拟闭眼信号 · \(blink.cue)"),
                    (aligned, ready, "模拟稳住 · 只触发一次")],
                   name: "41-portrait-director", headline: "Romy  /  背景实测与模拟快门逻辑 · 未调用实机快门")
    }

    private func attach(_ stages: [(UIImage, CompositionState?, String)],
                        name: String = "21-romy-sequence",
                        headline: String = "Romy  /  模拟器样片 · 变焦与对齐") throws {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        var panes = [UIImage]()
        for (image, state, _) in stages {
            let panel = Image(uiImage: image).resizable().frame(width: 330, height: 440)
                .overlay {
                    if let state { AROverlayView(state: state, showGrid: true, showAR: true) }
                }
            let renderer = ImageRenderer(content: panel)
            renderer.scale = 2
            panes.append(try XCTUnwrap(renderer.uiImage))
        }
        let sheet = UIGraphicsImageRenderer(size: CGSize(width: 1392, height: 1992), format: format).image { ctx in
            UIColor(white: 0.06, alpha: 1).setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 1392, height: 1992))
            (headline as NSString).draw(at: CGPoint(x: 24, y: 19), withAttributes: [
                .font: UIFont.systemFont(ofSize: 30, weight: .semibold), .foregroundColor: UIColor.white])
            for (index, image) in panes.enumerated() {
                let x = 24 + 684 * (index % 2)
                let y = 78 + 958 * (index / 2)
                image.draw(in: CGRect(x: x, y: y, width: 660, height: 880))
                (stages[index].2 as NSString).draw(at: CGPoint(x: x, y: y + 894), withAttributes: [
                    .font: UIFont.systemFont(ofSize: 29, weight: .medium), .foregroundColor: UIColor.white])
            }
        }
        let attachment = XCTAttachment(data: try XCTUnwrap(sheet.pngData()), uniformTypeIdentifier: "public.png")
        attachment.lifetime = .keepAlways
        attachment.name = name
        add(attachment)
    }
}
