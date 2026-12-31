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

    private func pixels(_ image: UIImage, width: Int, height: Int) throws -> [UInt8] {
        let cg = try XCTUnwrap(image.cgImage)
        let format = CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        let ctx = try XCTUnwrap(CGContext(data: nil, width: width, height: height,
            bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: format))
        ctx.interpolationQuality = .high
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height))
        let source = try XCTUnwrap(ctx.data).assumingMemoryBound(to: UInt8.self)
        return Array(UnsafeBufferPointer(start: source, count: width * height * 4))
    }

    // PHPicker replaces its accessibility elements as thumbnails arrive.
    // Use one immutable screenshot at a time. Locate only the known, square
    // test portrait across the grid, never a guessed first item or a fixed tap.
    private func portraitPosition(_ target: [UInt8]) throws -> CGVector? {
        let w = 214, h = 463
        let screen = try pixels(XCUIScreen.main.screenshot().image, width: w, height: h)
        // Average the same 8 x 8 cells as the reference instead of comparing
        // high-frequency pixels against averages. A summed-area table keeps
        // the search independent of grid cell size.
        let step = (w + 1) * 3
        var sums = [Int](repeating: 0, count: (h + 1) * step)
        for y in 0..<h {
            for x in 0..<w {
                let p = (y + 1) * step + (x + 1) * 3
                for ch in 0..<3 {
                    let k = p + ch
                    sums[k] = Int(screen[4 * (y * w + x) + ch]) + sums[k - step]
                        + sums[k - 3] - sums[k - step - 3]
                }
            }
        }
        var error = 23 * 36 * 3
        var best: CGVector?
        for size in stride(from: 34, through: 106, by: 3) {
            var samples = [(Int, Int, Int, Int, Int, Int)]()
            for j in 1...6 {
                for i in 1...6 {
                    let x0 = (i * size + 4) / 8
                    let y0 = (j * size + 4) / 8
                    let x1 = ((i+1) * size + 4) / 8
                    let y1 = ((j+1) * size + 4) / 8
                    let area = (x1 - x0) * (y1 - y0)
                    samples.append((y1 * step + x1 * 3, y1 * step + x0 * 3, y0 * step + x1 * 3,
                                    y0 * step + x0 * 3, area, (j * 8 + i) * 4))
                }
            }
            for y in stride(from: 24, through: h - size, by: 2) {
                for x in stride(from: 0, through: w - size, by: 2) {
                    let base = y * step + x * 3
                    var distance = 0
                    for (a, b, c, d, area, ref) in samples {
                        for ch in 0..<3 {
                            let k = base + ch
                            let total = sums[k+a] - sums[k+b] - sums[k+c] + sums[k+d]
                            distance += abs(total / area - Int(target[ref + ch]))
                        }
                        if distance >= error { break }
                    }
                    if distance < error {
                        error = distance
                        best = CGVector(dx: CGFloat(x + size / 2) / CGFloat(w),
                                        dy: CGFloat(y + size / 2) / CGFloat(h))
                    }
                }
            }
        }
        print("Picker thumbnail mean difference", Double(error) / 108)
        return best
    }

    private func stablePortrait() throws -> CGVector? {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "portrait", withExtension: "png"))
        let source = try pixels(try XCTUnwrap(UIImage(contentsOfFile: url.path)), width: 512, height: 512)
        var sums = [Int](repeating: 0, count: 8 * 8 * 4)
        for y in 0..<512 {
            for x in 0..<512 {
                let cell = ((y / 64) * 8 + x / 64) * 4
                for c in 0..<3 { sums[cell + c] += Int(source[(y * 512 + x) * 4 + c]) }
            }
        }
        let target = sums.map { UInt8($0 / 4096) }
        let deadline = ProcessInfo.processInfo.systemUptime + 90
        var last: CGVector?
        repeat {
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 1))
            let current = try portraitPosition(target)
            if let last, let current, abs(current.dx-last.dx) < 0.03, abs(current.dy-last.dy) < 0.03 {
                return current
            }
            last = current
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
        guard let point = try stablePortrait() else {
            capture("error-picker-grid")
            XCTFail("Could not identify the system picker grid. " + app.debugDescription)
            return
        }
        capture("22-picker")
        app.coordinate(withNormalizedOffset: point).tap()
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
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"),
                                             object: app.buttons["studio.save"])
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 20), .completed)
        capture("24-picker-grade")
        app.buttons["studio.close"].tap()
        XCTAssertTrue(choose.waitForExistence(timeout: 15))
        XCTAssertFalse(menu.exists)
        print("Picker passed: system photo, portrait, original, two recommendations, grade, close")
    }
}
