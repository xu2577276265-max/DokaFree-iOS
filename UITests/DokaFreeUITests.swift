import UIKit
import XCTest

/// These captures are actual simulator windows, using the production import,
/// Vision and rendering pipeline. The only injected value is a local test image.
final class DokaFreeUITests: XCTestCase {
    private func snapshot(_ name: String) {
        let attachment = XCTAttachment(data: XCUIScreen.main.screenshot().pngRepresentation,
                                       uniformTypeIdentifier: "public.png")
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func makeCard() -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: CGSize(width: 900, height: 600), format: format).image { context in
            UIColor(red: 0.94, green: 0.91, blue: 0.83, alpha: 1).setFill()
            context.fill(CGRect(x: 0, y: 0, width: 900, height: 600))
            UIColor(red: 0.13, green: 0.27, blue: 0.25, alpha: 1).setFill()
            context.fill(CGRect(x: 0, y: 0, width: 900, height: 140))
            let dark = UIColor(red: 0.12, green: 0.16, blue: 0.15, alpha: 1)
            ("PHOTO LAB" as NSString).draw(at: CGPoint(x: 50, y: 34), withAttributes: [
                .font: UIFont.monospacedSystemFont(ofSize: 58, weight: .medium),
                .foregroundColor: UIColor.white
            ])
            ("DOKA 2026" as NSString).draw(at: CGPoint(x: 42, y: 184), withAttributes: [
                .font: UIFont.systemFont(ofSize: 128, weight: .bold),
                .foregroundColor: dark
            ])
            ("胶片相机" as NSString).draw(at: CGPoint(x: 50, y: 350), withAttributes: [
                .font: UIFont.systemFont(ofSize: 72, weight: .semibold),
                .foregroundColor: dark
            ])
            let colors: [UIColor] = [.systemRed, .systemOrange, .systemYellow, .systemGreen,
                                     .systemTeal, .systemBlue, .systemIndigo, .systemPurple]
            for (index, color) in colors.enumerated() {
                color.setFill()
                context.fill(CGRect(x: CGFloat(50 + index * 100), y: 490, width: 100, height: 58))
            }
        }
    }

    @MainActor
    private func launch(with image: UIImage, portraitGuide: String? = nil) throws -> XCUIApplication {
        let app = XCUIApplication()
        // Keep launch arguments comfortably below the simulator's process limit.
        var encoded = try XCTUnwrap(image.jpegData(compressionQuality: 0.87)).base64EncodedString()
        for side: CGFloat in [720, 560, 440] where encoded.count > 100_000 {
            let scaled = try XCTUnwrap(image.preparingThumbnail(of: CGSize(width: side, height: side)))
            encoded = try XCTUnwrap(scaled.jpegData(compressionQuality: 0.8)).base64EncodedString()
        }
        XCTAssertLessThan(encoded.count, 125_000)
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launchEnvironment["DOKA_UI_TEST_PHOTO"] = encoded
        if let portraitGuide { app.launchEnvironment["DOKA_GUIDE_SAMPLE"] = portraitGuide }
        app.launch()
        return app
    }

    @MainActor
    private func checkScene(_ file: String, ext: String, screenshot: String,
                            scene: String, expectedFilms: Set<String>) throws {
        #if targetEnvironment(simulator)
        let source = try XCTUnwrap(Bundle(for: Self.self).url(forResource: file, withExtension: ext))
        let app = try launch(with: XCTUnwrap(UIImage(contentsOfFile: source.path)))
        let choices = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "ai.film."))
        guard choices.firstMatch.waitForExistence(timeout: 65) else {
            snapshot("error-" + file)
            XCTFail("Missing recommendations. \(app.debugDescription)")
            return
        }
        // Portrait films can be ready before OCR and aesthetics finish.
        XCTAssertTrue(app.staticTexts["ai.tags"].waitForExistence(timeout: 80))
        snapshot(screenshot)
        let identifiers = Set(choices.allElementsBoundByIndex.map { $0.identifier })
        let expected = Set(expectedFilms.map { "ai.film." + $0 })
        XCTAssertTrue(app.staticTexts["ai.scene"].label.contains(scene))
        let isEstimate = app.staticTexts["ai.estimate"].exists
        let score = app.descendants(matching: .any).matching(identifier: "ai.score").firstMatch
        XCTAssertTrue(score.label.contains(isEstimate ? "画面参考分" : "美学评分"))
        XCTAssertFalse(app.staticTexts["ai.tags"].label.isEmpty)
        XCTAssertEqual(identifiers, expected, "Expected \(scene). \(app.debugDescription)")
        #else
        throw XCTSkip("The injected input fixture is simulator-only.")
        #endif
    }

    @MainActor
    func testPortrait() throws {
        try checkScene("portrait", ext: "png", screenshot: "09-portrait", scene: "人像",
                       expectedFilms: ["doka_portrait", "kodak_portra"])
    }

    @MainActor
    func testLandscape() throws {
        try checkScene("landscape", ext: "jpg", screenshot: "10-landscape", scene: "风景",
                       expectedFilms: ["fuji_chrome", "agfa_vista"])
    }

    @MainActor
    func testNightSkyline() throws {
        try checkScene("night", ext: "jpg", screenshot: "11-night", scene: "夜景",
                       expectedFilms: ["cinestill_800t", "ilford_hp5"])
    }

    @MainActor
    func testRomyPortraitGuidance() throws {
        #if targetEnvironment(simulator)
        let source = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "portrait", withExtension: "png"))
        let app = try launch(with: XCTUnwrap(UIImage(contentsOfFile: source.path)), portraitGuide: "half")
        let result = app.staticTexts["camera.guidance.result"]
        guard result.waitForExistence(timeout: 45) else {
            snapshot("error-portrait-guide")
            XCTFail("The real portrait was not located. \(app.debugDescription)")
            return
        }
        let button = app.buttons["camera.portraitMode"]
        XCTAssertTrue(button.label.contains("半身"))
        XCTAssertFalse(app.buttons["camera.shutter"].isEnabled)
        let initialHalf = result.label
        let cue = app.staticTexts["camera.guidance.cue"]
        let initialCue = cue.label
        snapshot("12-portrait-guide")
        button.tap()
        let close = app.buttons["特写"]
        XCTAssertTrue(close.waitForExistence(timeout: 8))
        snapshot("13-portrait-framing")
        close.tap()
        XCTAssertTrue(result.waitForExistence(timeout: 30))
        XCTAssertTrue(button.label.contains("特写"))
        snapshot("14-portrait-close")
        button.tap()
        let full = app.buttons["全身"]
        XCTAssertTrue(full.waitForExistence(timeout: 8))
        full.tap()
        XCTAssertTrue(result.waitForExistence(timeout: 40))
        XCTAssertTrue(button.label.contains("全身"))
        XCTAssertTrue(cue.label.contains("脚"), "Avoid a false lock on a cropped upper-body portrait")
        XCTAssertEqual(result.value as? String, "尚未确认双踝")
        snapshot("15-portrait-full")
        // A→B→C→A must re-detect the same person, without retaining the
        // missing-ankle warning or losing the original half-length guide.
        button.tap()
        let half = app.buttons["半身"]
        XCTAssertTrue(half.waitForExistence(timeout: 8))
        half.tap()
        XCTAssertTrue(result.waitForExistence(timeout: 35))
        XCTAssertTrue(button.label.contains("半身"))
        // Vision can put the eye midpoint a few pixels away on a new frame.
        // Require the same tracking method and instruction. At 180 score
        // points per frame width, a 2-point shift is about 1% of the frame.
        func reading(_ label: String) throws -> (String, Int) {
            let parts = label.components(separatedBy: " · 构图 ")
            XCTAssertEqual(parts.count, 2)
            let score = try XCTUnwrap(Int(parts.last ?? ""))
            XCTAssertTrue((1...100).contains(score))
            return (parts[0], score)
        }
        let first = try reading(initialHalf)
        let final = try reading(result.label)
        XCTAssertEqual(final.0, first.0)
        XCTAssertEqual(cue.label, initialCue)
        XCTAssertLessThanOrEqual(abs(final.1 - first.1), 2)
        XCTAssertFalse(cue.label.contains("脚"))
        print("Romy framing passed: half, close, full, half", first.0, first.1, final.1, initialCue)
        #else
        throw XCTSkip("Use a camera on the real iPhone.")
        #endif
    }

    @MainActor
    func testPinChangePlacementAndRelease() throws {
        let source = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "portrait", withExtension: "png"))
        let app = try launch(with: XCTUnwrap(UIImage(contentsOfFile: source.path)), portraitGuide: "half")
        let result = app.staticTexts["camera.guidance.result"]
        XCTAssertTrue(result.waitForExistence(timeout: 60))
        let finder = app.descendants(matching: .any).matching(identifier: "camera.viewfinder").firstMatch
        XCTAssertTrue(finder.waitForExistence(timeout: 10))
        // Public sample's nose, accounting for the 3:4 center crop.
        finder.coordinate(withNormalizedOffset: CGVector(dx: 0.42, dy: 0.24)).press(forDuration: 0.7)
        let release = app.buttons["camera.unpin"]
        XCTAssertTrue(release.waitForExistence(timeout: 10))
        XCTAssertTrue(result.waitForExistence(timeout: 45))
        let mode = app.buttons["camera.portraitMode"]
        mode.tap()
        let right = app.buttons["人物靠右"]
        XCTAssertTrue(right.waitForExistence(timeout: 10))
        right.tap()
        XCTAssertTrue(result.waitForExistence(timeout: 45))
        XCTAssertTrue(mode.label.contains("人物靠右"))
        XCTAssertTrue(release.exists)
        XCTAssertTrue(app.staticTexts["camera.guidance.cue"].label.contains("右"))
        snapshot("29-subject-pin")
        release.tap()
        XCTAssertTrue(result.waitForExistence(timeout: 45))
        XCTAssertFalse(release.exists)
        XCTAssertFalse(app.buttons["camera.shutter"].isEnabled)
    }

    @MainActor
    func testFullLengthPortraitWithFeetVisible() throws {
        #if targetEnvironment(simulator)
        let source = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "standing", withExtension: "jpg"))
        let app = try launch(with: XCTUnwrap(UIImage(contentsOfFile: source.path)), portraitGuide: "full")
        guard app.staticTexts["camera.guidance.result"].waitForExistence(timeout: 75) else {
            snapshot("error-standing")
            XCTFail("Vision could not find a person in the full length portrait")
            return
        }
        XCTAssertTrue(app.buttons["camera.portraitMode"].label.contains("全身"))
        XCTAssertFalse(app.buttons["camera.shutter"].isEnabled)
        snapshot("17-portrait-standing")
        let evidence = try XCTUnwrap(app.staticTexts["camera.guidance.result"].value as? String)
        XCTAssertTrue(["双踝可见", "全身轮廓，需检查鞋尖"].contains(evidence), evidence)
        if evidence.contains("轮廓") {
            XCTAssertFalse(app.staticTexts["camera.guidance.cue"].label.contains("按下快门"))
        }
        let cue = app.staticTexts["camera.guidance.cue"]
        XCTAssertTrue(cue.exists)
        XCTAssertFalse(cue.label.contains("让双脚入镜"), "Check the ankle detection on a full length sample")
        #else
        throw XCTSkip("Test images can only enter the simulator.")
        #endif
    }

    @MainActor
    func testCameraStylesAndSeparateFlash() throws {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "portrait", withExtension: "png"))
        let app = try launch(with: XCTUnwrap(UIImage(contentsOfFile: url.path)), portraitGuide: "half")
        XCTAssertTrue(app.staticTexts["camera.guidance.result"].waitForExistence(timeout: 60))
        let styles = app.buttons["camera.styles"]
        XCTAssertTrue(styles.waitForExistence(timeout: 15))
        XCTAssertTrue(styles.label.contains("原胶片"))
        let flash = app.buttons["camera.flash"]
        XCTAssertFalse(flash.isEnabled)
        styles.tap()
        let ccd = app.buttons["CCD 闪感"]
        XCTAssertTrue(ccd.waitForExistence(timeout: 10))
        ccd.tap()
        XCTAssertTrue(styles.label.contains("CCD 闪感"))
        XCTAssertFalse(flash.isEnabled)
        XCTAssertTrue(app.buttons["camera.film.doka_portrait"].isSelected)
        snapshot("31-live-style")
    }

    @MainActor
    func testRomySmartPlanAndOneShotGuard() throws {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "portrait", withExtension: "png"))
        let app = try launch(with: XCTUnwrap(UIImage(contentsOfFile: url.path)), portraitGuide: "half")
        XCTAssertTrue(app.staticTexts["camera.guidance.result"].waitForExistence(timeout: 75))
        let auto = app.buttons["camera.autoOnce"]
        XCTAssertTrue(auto.waitForExistence(timeout: 10))
        XCTAssertFalse(auto.isEnabled, "A simulator sample must never arm the shutter")
        let plans = app.buttons["camera.plan"]
        XCTAssertTrue(plans.isHittable)
        let burst = app.buttons["camera.burst"]
        XCTAssertTrue(burst.waitForExistence(timeout: 8))
        let wasOn = burst.label.contains("已开启")
        // XCUITest can return from tap before SwiftUI publishes the new
        // accessibility snapshot. Observe both transitions on every pass.
        func switchBurst(to enabled: Bool) {
            let label = enabled ? "三连拍择优，已开启" : "三连拍择优，已关闭"
            XCTAssertTrue(burst.isHittable && burst.isEnabled)
            burst.tap()
            let changed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", label),
                                                    object: burst)
            XCTAssertEqual(XCTWaiter.wait(for: [changed], timeout: 15), .completed, burst.label)
            XCTAssertEqual(burst.label, label)
        }
        if wasOn { switchBurst(to: false) }
        switchBurst(to: true)
        snapshot("36-portrait-coach")
        plans.tap()
        let title = app.staticTexts["plan.title"]
        XCTAssertTrue(title.waitForExistence(timeout: 15))
        XCTAssertTrue(["居中", "左侧留白", "右侧留白"].contains(title.label), title.label)
        XCTAssertTrue(app.buttons["plan.automatic"].exists)
        snapshot("37-portrait-plan")
        app.buttons["plan.人物靠右"].tap()
        let mode = app.buttons["camera.portraitMode"]
        XCTAssertTrue(mode.waitForExistence(timeout: 10))
        XCTAssertTrue(mode.label.contains("人物靠右"))
        XCTAssertTrue(app.staticTexts["camera.guidance.result"].waitForExistence(timeout: 60))
        XCTAssertTrue(app.staticTexts["camera.guidance.cue"].label.contains("右"))
        if !wasOn { switchBurst(to: false) }
        XCTAssertEqual(burst.label.contains("已开启"), wasOn)
        XCTAssertFalse(auto.isEnabled)
    }

    @MainActor
    func testRomyBurstAlternatives() throws {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "portrait", withExtension: "png"))
        let app = try launch(with: XCTUnwrap(UIImage(contentsOfFile: url.path)), portraitGuide: "burst")
        let best = app.staticTexts["burst.recommendation"]
        guard best.waitForExistence(timeout: 75) else {
            snapshot("error-burst")
            return XCTFail("No alternatives in the studio. \(app.debugDescription)")
        }
        let selected = app.staticTexts["burst.selected"]
        XCTAssertTrue(best.label.contains("第 2 张"), best.label)
        XCTAssertTrue(selected.label.contains("第 2 张"))
        XCTAssertTrue(app.buttons["burst.frame.1"].isSelected)
        snapshot("38-burst-choice")
        for number in [3, 1, 2] {
            let button = app.buttons["burst.frame.\(number-1)"]
            XCTAssertTrue(button.isHittable)
            button.tap()
            let predicate = NSPredicate(format: "label CONTAINS %@", "第 \(number) 张")
            let switched = XCTNSPredicateExpectation(predicate: predicate, object: selected)
            XCTAssertEqual(XCTWaiter.wait(for: [switched], timeout: 25), .completed)
            XCTAssertTrue(button.isSelected)
            XCTAssertTrue(best.label.contains("第 2 张"))
            if number == 3 { snapshot("39-burst-alternate") }
        }
    }

    @MainActor
    func testOfferPortraitCropThenRestoreOriginal() throws {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "portrait", withExtension: "png"))
        let app = try launch(with: XCTUnwrap(UIImage(contentsOfFile: url.path)))
        let open = app.buttons["studio.crop"]
        XCTAssertTrue(open.waitForExistence(timeout: 45))
        open.tap()
        let vertical = app.buttons["crop.vertical"]
        XCTAssertTrue(vertical.waitForExistence(timeout: 75))
        vertical.tap()
        XCTAssertTrue(vertical.isSelected)
        snapshot("34-portrait-reframe")
        let apply = app.buttons["crop.apply"]
        apply.tap()
        let changed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS %@", "竖幅人像"),
                                                object: open)
        XCTAssertEqual(XCTWaiter.wait(for: [changed], timeout: 35), .completed)
        XCTAssertTrue(app.buttons["studio.films"].label.contains("原图直出"))
        snapshot("35-portrait-crop")
        open.tap()
        let original = app.buttons["crop.original"]
        XCTAssertTrue(original.waitForExistence(timeout: 25))
        original.tap()
        XCTAssertTrue(original.isSelected)
        XCTAssertTrue(app.buttons["crop.apply"].isEnabled)
        apply.tap()
        let restored = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS %@", "AI 构图"),
                                                 object: open)
        XCTAssertEqual(XCTWaiter.wait(for: [restored], timeout: 60), .completed)
        XCTAssertTrue(app.buttons["studio.films"].label.contains("原图直出"))
        XCTAssertTrue(app.buttons["studio.save"].isEnabled)
    }

    @MainActor
    func testStudioCompareApplyAndRestore() throws {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "portrait", withExtension: "png"))
        let app = try launch(with: XCTUnwrap(UIImage(contentsOfFile: url.path)))
        let open = app.buttons["studio.palette"]
        XCTAssertTrue(open.waitForExistence(timeout: 50))
        open.tap()
        let apply = app.buttons["palette.apply"]
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: apply)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 90), .completed)
        for style in ["classic", "cream", "flash", "sunset", "cinema", "night"] {
            let tile = app.buttons["palette.style." + style]
            XCTAssertTrue(tile.exists, style)
            XCTAssertTrue(tile.isEnabled)
        }
        let tile = app.buttons["palette.style.cinema"]
        tile.tap()
        XCTAssertTrue(tile.isSelected)
        snapshot("32-style-palette")
        apply.tap()
        let restored = app.buttons["studio.films"]
        let readyForSave = app.buttons["studio.save"]
        let grade = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS %@", "Doka 人像"),
                                              object: restored)
        XCTAssertEqual(XCTWaiter.wait(for: [grade], timeout: 80), .completed)
        XCTAssertTrue(readyForSave.isEnabled)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "青橙电影")).firstMatch.exists)
        snapshot("33-style-graded")
        restored.tap()
        let natural = app.buttons.matching(NSPredicate(
            format: "label == %@ AND identifier != %@", "原图直出", "camera.film.natural")).firstMatch
        XCTAssertTrue(natural.waitForExistence(timeout: 10))
        natural.tap()
        let original = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS %@", "原图直出"),
                                                 object: restored)
        XCTAssertEqual(XCTWaiter.wait(for: [original], timeout: 25), .completed)
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "青橙电影")).firstMatch.exists)
    }

    @MainActor
    func testCameraControlsWithoutALens() throws {
        #if targetEnvironment(simulator)
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()
        let guidance = app.buttons["camera.ar"]
        XCTAssertTrue(guidance.waitForExistence(timeout: 15))
        XCTAssertTrue(app.buttons["camera.import"].exists)
        XCTAssertTrue(app.buttons["camera.person.romy"].isSelected)
        XCTAssertTrue(app.buttons["camera.film.doka_portrait"].isSelected)
        snapshot("08-camera-controls")
        app.buttons["相机设置"].tap()
        let autoZoom = app.switches.matching(identifier: "portrait.autoZoom").firstMatch
        let voice = app.switches.matching(identifier: "portrait.voice").firstMatch
        XCTAssertTrue(autoZoom.waitForExistence(timeout: 8))
        XCTAssertTrue(voice.exists)
        snapshot("18-portrait-settings")
        app.buttons.matching(identifier: "完成").firstMatch.tap()
        XCTAssertTrue(guidance.waitForExistence(timeout: 8))
        guidance.tap()
        XCTAssertEqual(guidance.value as? String, "关闭")
        guidance.tap()
        XCTAssertEqual(guidance.value as? String, "开启")
        for (name, film) in [("nick", "fuji_chrome"), ("mina", "kodak_gold"),
                             ("koji", "fuji_neg"), ("romy", "doka_portrait")] {
            let person = app.buttons["camera.person.\(name)"]
            person.tap()
            XCTAssertTrue(person.isSelected)
            XCTAssertTrue(app.buttons["camera.film.\(film)"].isSelected)
        }
        #else
        throw XCTSkip("This case checks the camera controls on a simulator without hardware.")
        #endif
    }

    @MainActor
    func testOfflineAnalysisAndRecommendation() throws {
        #if targetEnvironment(simulator)
        let source = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "coffee", withExtension: "png"))
        let image = try XCTUnwrap(UIImage(contentsOfFile: source.path))
        let app = try launch(with: image)
        let choices = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "ai.film."))
        let choice = choices.firstMatch
        guard choice.waitForExistence(timeout: 65) else {
            snapshot("error-no-analysis")
            XCTFail("No recommendations. \(app.debugDescription)")
            return
        }
        XCTAssertTrue((1...2).contains(choices.count))
        snapshot("01-analysis")
        XCTAssertTrue(app.staticTexts["ai.scene"].label.contains("美食"))
        XCTAssertTrue(app.staticTexts["美食"].exists || choice.identifier == "ai.film.kodak_gold",
                      "A coffee cup should select the food presets. Got \(choice.identifier).")
        let identifier = choice.identifier
        XCTAssertTrue(identifier.hasPrefix("ai.film."))
        choice.tap()
        let applied = app.buttons[identifier]
        let selected = XCTNSPredicateExpectation(predicate: NSPredicate(format: "selected == true"), object: applied)
        XCTAssertEqual(XCTWaiter.wait(for: [selected], timeout: 45), .completed)
        XCTAssertTrue(applied.isSelected)
        snapshot("02-recommended-film")
        let picker = app.buttons["studio.films"]
        if picker.waitForExistence(timeout: 15) {
            XCTAssertFalse(picker.label.contains("原图直出"))
            picker.tap()
            let natural = app.buttons.matching(NSPredicate(
                format: "label == %@ AND identifier != %@", "原图直出", "camera.film.natural"
            )).firstMatch
            XCTAssertTrue(natural.waitForExistence(timeout: 5))
            snapshot("04-film-menu")
            if natural.exists {
                natural.tap()
                let restored = XCTNSPredicateExpectation(
                    predicate: NSPredicate(format: "label CONTAINS %@", "原图直出"), object: picker)
                XCTAssertEqual(XCTWaiter.wait(for: [restored], timeout: 25), .completed)
            }
        } else {
            XCTFail("Cannot reach the film menu")
        }
        #else
        throw XCTSkip("The injected input fixture is simulator-only.")
        #endif
    }

    @MainActor
    func testReadPrintedCard() throws {
        #if targetEnvironment(simulator)
        let app = try launch(with: makeCard())
        let recognized = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "2026")).firstMatch
        guard recognized.waitForExistence(timeout: 65) else {
            snapshot("error-ocr")
            XCTFail("OCR did not find the printed date. \(app.debugDescription)")
            return
        }
        XCTAssertTrue(recognized.label.contains("胶片相机"))
        XCTAssertTrue(recognized.label.contains("DOKA"))
        let analysis = app.scrollViews["studio.analysis"]
        if recognized.frame.maxY > analysis.frame.maxY || !recognized.isHittable {
            analysis.swipeUp()
        }
        snapshot("03-ocr")
        #else
        throw XCTSkip("The injected input fixture is simulator-only.")
        #endif
    }
}
