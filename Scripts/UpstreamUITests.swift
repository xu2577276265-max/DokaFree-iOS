import XCTest

/// Copied only into the temporary, pinned upstream checkout by the smoke test.
final class UpstreamUITests: XCTestCase {
    @MainActor
    func testOriginalCameraScreen() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()
        let guide = app.buttons["AR 构图"]
        guard guide.waitForExistence(timeout: 60), app.state == .runningForeground else {
            XCTFail("The original camera did not reach the foreground. \(app.debugDescription)")
            return
        }
        XCTAssertTrue(app.staticTexts["Doka Free"].exists)
        XCTAssertTrue(app.buttons["导入"].exists)
        let image = XCTAttachment(data: XCUIScreen.main.screenshot().pngRepresentation,
                                  uniformTypeIdentifier: "public.png")
        image.name = "00-original-simulator"
        image.lifetime = .keepAlways
        add(image)
        guide.tap()
        guide.tap()
    }
}
