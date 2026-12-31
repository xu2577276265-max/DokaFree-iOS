// Copied into UITests only on a disposable GitHub-hosted simulator. The public
// portrait is in Photos. Nothing is injected into the app's launch environment.
import UIKit
import XCTest

@MainActor
final class SystemPickerTests: XCTestCase {
    private func capture(_ label: String) {
        let data = XCUIScreen.main.screenshot().pngRepresentation
        let file = XCTAttachment(data: data, uniformTypeIdentifier: "public.png")
        file.name = label
        file.lifetime = .keepAlways
        add(file)
    }

    private func newestImage(in app: XCUIApplication) -> XCUIElement? {
        // PHPicker exposes the grid as a collection of cells or as individual
        // images, depending on the runtime. Ignore the camera's small icons.
        let deadline = ProcessInfo.processInfo.systemUptime + 50
        let thumbs = app.descendants(matching: .any).matching(NSPredicate(
            format: "elementType == %d OR elementType == %d",
            XCUIElement.ElementType.cell.rawValue, XCUIElement.ElementType.image.rawValue))
        repeat {
            let tiles = thumbs.allElementsBoundByIndex.compactMap { element -> (XCUIElement, CGRect)? in
                let f = element.frame
                guard f.width >= 66, f.width < 225, f.height >= 66, f.height < 225,
                      abs(f.width - f.height) < 10, f.minY > 65, f.minY < 810,
                      element.isHittable else { return nil }
                return (element, f)
            }
            if let first = tiles.min(by: { a,b in
                abs(a.1.minY-b.1.minY) < 4 ? a.1.minX < b.1.minX : a.1.minY < b.1.minY
            }) { return first.0 }
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.7))
        } while ProcessInfo.processInfo.systemUptime < deadline
        return nil
    }

    func testOpenSystemPickerAndPreviewPortrait() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()
        let choose = app.buttons["camera.import"]
        XCTAssertTrue(choose.waitForExistence(timeout: 40))
        choose.tap()
        guard let image = newestImage(in: app) else {
            capture("error-picker-grid")
            XCTFail("Could not identify the system picker grid. " + app.debugDescription)
            return
        }
        capture("22-picker")
        image.tap()
        let choice = app.buttons["ai.film.doka_portrait"]
        guard choice.waitForExistence(timeout: 75) else {
            capture("error-picker-choice")
            XCTFail("No portrait recommendation from the picked image. " + app.debugDescription)
            return
        }
        let menu = app.buttons["studio.films"]
        XCTAssertTrue(menu.label.contains("原图直出"))
        XCTAssertTrue(app.staticTexts["ai.scene"].label.contains("人像"))
        XCTAssertTrue(app.buttons["ai.film.kodak_portra"].exists)
        capture("23-picker-portrait")
        choice.tap()
        let applied = XCTNSPredicateExpectation(predicate: NSPredicate(format: "selected == true"), object: choice)
        XCTAssertEqual(XCTWaiter.wait(for: [applied], timeout: 25), .completed)
        XCTAssertTrue(menu.label.contains("Doka 人像"))
        XCTAssertTrue(app.buttons["studio.save"].isEnabled)
        capture("24-picker-grade")
        app.buttons["studio.close"].tap()
        XCTAssertTrue(choose.waitForExistence(timeout: 15))
        XCTAssertFalse(menu.exists)
        print("Picker passed: system photo, portrait, original, two recommendations, grade, close")
    }
}
