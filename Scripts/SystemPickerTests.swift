// Copied into UITests only on a disposable GitHub-hosted simulator. The public
// portrait is in Photos. Nothing is injected into the app's launch environment.
import UIKit
import XCTest

@MainActor
final class SystemPickerTests: XCTestCase {
    private func waitForStudio(_ condition: () -> Bool) -> Bool {
        let deadline = ProcessInfo.processInfo.systemUptime + 60
        repeat {
            if condition() { return true }
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.5))
        } while ProcessInfo.processInfo.systemUptime < deadline
        return false
    }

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
        return withExtendedLifetime(ctx) {
            Array(UnsafeBufferPointer(start: source, count: width * height * 4))
        }
    }

    // PHPicker replaces its accessibility elements as thumbnails arrive.
    // Use one immutable screenshot at a time. Locate only the known, square
    // test portrait across the grid, never a guessed first item or a fixed tap.
    private func portraitPosition(_ target: [UInt8], near candidate: CGVector? = nil,
                                  studio: Bool = false) throws -> CGVector? {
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
        let sizes = studio ? stride(from: 112, through: 172, by: 3) : stride(from: 34, through: 106, by: 3)
        for size in sizes {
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
            // Confirm a previous visual match within its existing 3% window,
            // on a *new* screenshot. Do not scan unrelated cells again.
            var x0 = 0, y0 = 24, x1 = w - size, y1 = h - size
            if studio {
                // The large studio print is centered above the analysis
                // panel. It is larger than every thumbnail in the picker.
                x0 = max(0, ((w - size) / 2 - 6) & ~1)
                x1 = min(x1, (w - size) / 2 + 6)
                y1 = min(y1, 178)
            }
            if let candidate {
                let left = Int((candidate.dx * CGFloat(w)).rounded()) - size / 2
                let top = Int((candidate.dy * CGFloat(h)).rounded()) - size / 2
                x0 = max(x0, (left - 8) & ~1)
                y0 = max(y0, (top - 16) & ~1)
                x1 = min(x1, left + 8)
                y1 = min(y1, top + 16)
            }
            guard x0 <= x1 && y0 <= y1 else { continue }
            for y in stride(from: y0, through: y1, by: 2) {
                for x in stride(from: x0, through: x1, by: 2) {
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
        print(studio ? "Studio print mean difference" : "Picker thumbnail mean difference", Double(error) / 108)
        return best
    }

    private func portraitCells() throws -> [UInt8] {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "portrait", withExtension: "png"))
        let source = try pixels(try XCTUnwrap(UIImage(contentsOfFile: url.path)), width: 512, height: 512)
        var sums = [Int](repeating: 0, count: 8 * 8 * 4)
        for y in 0..<512 {
            for x in 0..<512 {
                let cell = ((y / 64) * 8 + x / 64) * 4
                for c in 0..<3 { sums[cell + c] += Int(source[(y * 512 + x) * 4 + c]) }
            }
        }
        return sums.map { UInt8($0 / 4096) }
    }

    private func stablePortrait(_ target: [UInt8]) throws -> CGVector? {
        let deadline = ProcessInfo.processInfo.systemUptime + 120
        repeat {
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 1))
            if let first = try portraitPosition(target) {
                // The system can deliver its first thumbnail late. Finish
                // checking that candidate even if the search budget expired
                // while the full-screen comparison was running.
                RunLoop.current.run(until: Date(timeIntervalSinceNow: 1))
                if let second = try portraitPosition(target, near: first),
                   abs(second.dx - first.dx) < 0.03, abs(second.dy - first.dy) < 0.03 {
                    print("Picker confirmed the same image on two screenshots")
                    return second
                }
            }
        } while ProcessInfo.processInfo.systemUptime < deadline
        return nil
    }

    private func studioShowsOriginal(_ target: [UInt8]) throws -> Bool {
        // Reading a transient out-of-process Photos hierarchy can stall AX
        // even when a photo was selected. Check the actual screen first.
        let start = ProcessInfo.processInfo.systemUptime
        repeat {
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.8))
            if try portraitPosition(target, studio: true) != nil {
                print("Studio original matched after selection", ProcessInfo.processInfo.systemUptime - start)
                return true
            }
        } while ProcessInfo.processInfo.systemUptime - start < 90
        return false
    }

    func testOpenSystemPickerAndPreviewPortrait() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()
        let choose = app.buttons["camera.import"]
        XCTAssertTrue(choose.waitForExistence(timeout: 40))
        choose.tap()
        let target = try portraitCells()
        guard let point = try stablePortrait(target) else {
            capture("error-picker-grid")
            XCTFail("Could not identify the system picker grid. " + app.debugDescription)
            return
        }
        capture("22-picker")
        app.coordinate(withNormalizedOffset: point).tap()
        guard try studioShowsOriginal(target) else {
            capture("error-picker-preview")
            XCTFail("No large, ungraded preview of the selected source photo")
            return
        }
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
        let settled = waitForStudio {
            guard choice.isEnabled && choice.isHittable && !choice.isSelected else { return false }
            let frame = choice.frame
            return frame.height >= 44 && frame.maxY < menu.frame.minY && frame == choice.frame
        }
        if !settled { capture("error-picker-not-ready") }
        XCTAssertTrue(settled)
        capture("23-picker-portrait")
        choice.tap()
        // Resolve the button again when rendering recreates a SwiftUI cell.
        // A single tap must update all three independent controls.
        let applied = waitForStudio {
            app.buttons["ai.film.doka_portrait"].isSelected &&
                menu.label.contains("Doka 人像") && app.buttons["studio.save"].isEnabled
        }
        if !applied {
            capture("error-picker-grade")
            print("Picker grade failed", menu.label, app.buttons["ai.film.doka_portrait"].isSelected)
        }
        XCTAssertTrue(applied, "Portrait effect was not ready after a single tap")
        // A quick recommendation must not cancel the rest of the report.
        XCTAssertTrue(app.staticTexts["ai.tags"].waitForExistence(timeout: 105))
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "ai.score").firstMatch.exists)
        XCTAssertTrue(app.buttons["ai.film.doka_portrait"].isSelected)
        capture("24-picker-grade")
        app.buttons["studio.close"].tap()
        XCTAssertTrue(choose.waitForExistence(timeout: 45))
        XCTAssertFalse(menu.exists)
        print("Picker passed: system photo, portrait, original, two recommendations, grade, close")
    }
}
