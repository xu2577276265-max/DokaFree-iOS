// Opt-in UI tests copied into the test target ONLY in a disposable CI simulator.
// No testing shortcut or photo-read permission is added to the iPhone app.
import UIKit
import XCTest

@MainActor
final class PhotoAccessTests: XCTestCase {
    override func setUp() {
        super.setUp()
        continueAfterFailure = false
    }

    private func screenshot(_ name: String) {
        let item = XCTAttachment(data: XCUIScreen.main.screenshot().pngRepresentation,
                                 uniformTypeIdentifier: "public.png")
        item.name = name
        item.lifetime = .keepAlways
        add(item)
    }

    private func waitUntil(_ condition: () -> Bool, timeout: TimeInterval) -> Bool {
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        repeat {
            if condition() { return true }
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.3))
        } while ProcessInfo.processInfo.systemUptime < deadline
        return false
    }

    private func startPortrait() throws -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "portrait", withExtension: "png"))
        let image = try XCTUnwrap(UIImage(contentsOfFile: url.path))
        let jpeg = try XCTUnwrap(image.jpegData(compressionQuality: 0.74))
        let data = jpeg.base64EncodedString()
        XCTAssertLessThan(data.count, 120_000)
        app.launchEnvironment["DOKA_UI_TEST_PHOTO"] = data
        app.launch()
        let id = "ai.film.doka_portrait"
        let film = app.buttons[id]
        let menu = app.buttons["studio.films"]
        XCTAssertTrue(film.waitForExistence(timeout: 80))
        XCTAssertTrue(menu.label.contains("原图直出"))
        // A lazy recommendation grid can enter the accessibility hierarchy
        // before the row has reached its final position in the sheet.
        let ready = waitUntil({
            guard film.isEnabled, film.isHittable else { return false }
            let frame = film.frame
            return frame.height >= 44 && frame.maxY < menu.frame.minY &&
                frame == film.frame && !film.isSelected
        }, timeout: 35)
        if !ready { screenshot("error-picker-not-ready") }
        XCTAssertTrue(ready)
        print("Portrait choice ready", film.frame)
        film.tap()
        // Observe a fresh snapshot after the async render. Don't send a
        // second tap or use the Photos action until both controls agree.
        let selected = waitUntil({
            app.buttons[id].isSelected && menu.label.contains("Doka 人像") && app.buttons["studio.save"].isEnabled
        }, timeout: 45)
        if !selected {
            screenshot("error-portrait-selection")
            print("Portrait choice failed", menu.label, app.buttons[id].isSelected)
        }
        XCTAssertTrue(selected, "Selecting the Doka portrait grade failed")
        print("Selected Doka portrait for Photos")
        return app
    }

    private func save(message: String, name: String) throws {
        let app = try startPortrait()
        let button = app.buttons["studio.save"]
        XCTAssertTrue(button.isEnabled)
        let confirmation = app.staticTexts.matching(identifier: message).firstMatch
        // Warm up the exact accessibility query before the transient success
        // toast appears, and never accept an old confirmation.
        XCTAssertFalse(confirmation.exists)
        button.tap()
        let confirmed = waitUntil({ confirmation.exists }, timeout: 25)
        if name == "20-portrait-denied", confirmed {
            // The failed save must outlive the old 2.6-second confirmation.
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 3.2))
            XCTAssertTrue(confirmation.exists)
            let links = app.buttons.matching(identifier: "save.settings")
            let closers = app.buttons.matching(identifier: "save.dismiss")
            let link = links.firstMatch
            let close = closers.firstMatch
            let ready = waitUntil({
                links.count == 1 && closers.count == 1 && link.isHittable && close.isHittable
            }, timeout: 8)
            if !ready {
                screenshot("error-save-buttons")
                print("Save notice hierarchy", app.debugDescription)
            }
            XCTAssertTrue(ready, "Both save actions must be available above the studio")
            XCTAssertEqual(app.staticTexts.matching(identifier: message).count, 1)
            XCTAssertGreaterThanOrEqual(link.frame.height, 44)
            XCTAssertGreaterThanOrEqual(close.frame.height, 44)
            print("Save notice controls", confirmation.frame, link.frame, close.frame,
                  "reachable", link.isHittable, close.isHittable)
        }
        screenshot(name)
        XCTAssertTrue(confirmed, "Missing \(message). \(app.debugDescription)")
        if name == "20-portrait-denied" {
            app.buttons.matching(identifier: "save.dismiss").firstMatch.tap()
            XCTAssertTrue(waitUntil({ !confirmation.exists }, timeout: 10))
            print("Denied notice persisted, offered Settings and closed on request")
        }
        XCTAssertTrue(button.isEnabled)
        // The print must still be available for a second attempt after denial.
        XCTAssertTrue(app.buttons["ai.film.doka_portrait"].isSelected)
    }

    func testSaveWithAddOnlyAccess() throws {
        try save(message: "已保存到系统相册", name: "19-portrait-save")
    }

    func testDeniedPhotoAccess() throws {
        try save(message: "未保存，请在系统设置中允许添加照片", name: "20-portrait-denied")
    }

    func testRomySettingsSurviveRelaunch() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        func open() {
            app.launch()
            let settings = app.buttons["相机设置"]
            XCTAssertTrue(settings.waitForExistence(timeout: 25))
            settings.tap()
            XCTAssertTrue(app.switches.matching(identifier: "portrait.voice").firstMatch.waitForExistence(timeout: 10))
        }
        func check(_ id: String, _ initial: String, _ final: String) {
            let option = app.switches.matching(identifier: id).firstMatch
            let before = option.value as? String
            XCTAssertEqual(before, initial, "Unexpected initial state of \(id)")
            // SwiftUI exposes either the complete settings row or its switch.
            // Tap the actual switch once, then observe the value. On a cold
            // runner the first accessibility query alone can take six seconds.
            XCTAssertTrue(waitUntil({
                guard option.exists, option.isEnabled, option.isHittable else { return false }
                let f = option.frame
                return f.width > 30 && f.height >= 28 && f == option.frame
            }, timeout: 18))
            let bounds = option.frame
            // The row includes a trailing inset. Press the centre of the
            // switch, away from its outer edge. Send only one touch.
            let offset = bounds.width < 100 ? 0.50 : 1 - 44 / bounds.width
            option.coordinate(withNormalizedOffset: CGVector(dx: offset, dy: 0.50)).press(forDuration: 0.16)
            let deadline = ProcessInfo.processInfo.systemUptime + 35
            var after = app.switches.matching(identifier: id).firstMatch.value as? String
            while after != final && ProcessInfo.processInfo.systemUptime < deadline {
                RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.3))
                after = app.switches.matching(identifier: id).firstMatch.value as? String
            }
            print("Setting", id, before ?? "missing", "->", after ?? "missing", "frame", bounds)
            if after != final { screenshot("error-setting") }
            XCTAssertEqual(after, final, "Failed to change \(id) after a single tap")
        }
        open()
        check("portrait.autoZoom", "1", "0")
        check("portrait.voice", "0", "1")
        app.buttons.matching(identifier: "完成").firstMatch.tap()
        app.terminate()
        open()
        check("portrait.autoZoom", "0", "1")
        check("portrait.voice", "1", "0")
        app.buttons.matching(identifier: "完成").firstMatch.tap()
    }
}
