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
        let film = app.buttons["ai.film.doka_portrait"]
        XCTAssertTrue(film.waitForExistence(timeout: 70))
        film.tap()
        let selected = XCTNSPredicateExpectation(predicate: NSPredicate(format: "selected == true"), object: film)
        XCTAssertEqual(XCTWaiter.wait(for: [selected], timeout: 20), .completed)
        XCTAssertTrue(app.buttons["studio.films"].label.contains("Doka 人像"))
        return app
    }

    private func save(message: String, name: String) throws {
        let app = try startPortrait()
        let button = app.buttons["studio.save"]
        XCTAssertTrue(button.isEnabled)
        button.tap()
        let confirmation = app.staticTexts.matching(identifier: message).firstMatch
        let confirmed = confirmation.waitForExistence(timeout: 18)
        let item = XCTAttachment(data: XCUIScreen.main.screenshot().pngRepresentation,
                                 uniformTypeIdentifier: "public.png")
        item.name = name
        item.lifetime = .keepAlways
        add(item)
        XCTAssertTrue(confirmed, "Missing \(message). \(app.debugDescription)")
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

    func testSettingsSurviveRelaunch() throws {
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
            let bounds = option.frame
            let offset = max(0.50, 1 - 30 / max(1, bounds.width))
            option.coordinate(withNormalizedOffset: CGVector(dx: offset, dy: 0.50)).tap()
            let deadline = ProcessInfo.processInfo.systemUptime + 35
            var after = app.switches.matching(identifier: id).firstMatch.value as? String
            while after != final && ProcessInfo.processInfo.systemUptime < deadline {
                RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.3))
                after = app.switches.matching(identifier: id).firstMatch.value as? String
            }
            print("Setting", id, before ?? "missing", "->", after ?? "missing", "frame", bounds)
            if after != final {
                let shot = XCTAttachment(data: XCUIScreen.main.screenshot().pngRepresentation,
                                        uniformTypeIdentifier: "public.png")
                shot.name = "error-setting"
                shot.lifetime = .keepAlways
                add(shot)
            }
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
