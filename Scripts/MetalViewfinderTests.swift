// This UI test is built only for the disposable Metal test simulator.
import XCTest
import UIKit

@MainActor
final class MetalViewfinderTests: XCTestCase {
    private func preview(_ input: UIImage, metal: Bool, label: String) throws -> [Int] {
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        let jpeg = try XCTUnwrap(input.jpegData(compressionQuality: 0.78))
        let encoded = jpeg.base64EncodedString()
        XCTAssertLessThan(encoded.count, 120_000)
        app.launchEnvironment["DOKA_UI_TEST_PHOTO"] = encoded
        app.launchEnvironment["DOKA_GUIDE_SAMPLE"] = "half"
        app.launchEnvironment["DOKA_TEST_METAL"] = metal ? "1" : "0"
        app.launch()
        defer { app.terminate() }
        let face = app.staticTexts["camera.guidance.result"]
        guard face.waitForExistence(timeout: 60) else {
            XCTFail("No portrait observation from sample " + label)
            return []
        }
        XCTAssertFalse(app.buttons["camera.shutter"].isEnabled)
        let inputMeter = try XCTUnwrap(face.value as? String)
        print("Viewfinder source", label, inputMeter)
        if metal {
            let fields = inputMeter.split(separator: " ")
            XCTAssertEqual(fields.first.map(String.init), "BGRA")
            let mean = try XCTUnwrap(fields.dropFirst().first.flatMap { Int($0) })
            XCTAssertGreaterThan(mean, 28)
        } else {
            XCTAssertEqual(inputMeter, "reference")
        }
        // Guidance describes the input frame, not the display compositor.
        // Wait only for non-black content. Do not choose the closest match,
        // and compare the first visible frame at the original thresholds.
        let start = ProcessInfo.processInfo.systemUptime
        var screen = XCUIScreen.main.screenshot()
        var pixels = try sample(screen.image)
        while pixels.reduce(0, +) < pixels.count * 28 &&
              ProcessInfo.processInfo.systemUptime - start < 12 {
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.25))
            screen = XCUIScreen.main.screenshot()
            pixels = try sample(screen.image)
        }
        print("Viewfinder sample", label, "mean", pixels.reduce(0, +) / max(1, pixels.count),
              "after", ProcessInfo.processInfo.systemUptime - start)
        let file = XCTAttachment(data: screen.pngRepresentation, uniformTypeIdentifier: "public.png")
        file.name = label
        file.lifetime = .keepAlways
        add(file)
        XCTAssertGreaterThan(pixels.reduce(0, +), pixels.count * 28, "Preview stayed dark: " + label)
        return pixels
    }

    private func sample(_ image: UIImage) throws -> [Int] {
        let cg = try XCTUnwrap(image.cgImage)
        let width = 214
        let height = 463
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.interpolationQuality = .high
        context.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height))
        let data = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
        var pixels = [Int]()
        for y in 100..<285 {
            for x in 28..<186 {
                let index = (y * width + x) * 4
                for channel in 0..<3 { pixels.append(Int(data[index + channel])) }
            }
        }
        return pixels
    }

    func testMetalOrientationAndMirroring() throws {
        continueAfterFailure = false
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "portrait", withExtension: "png"))
        let original = try XCTUnwrap(UIImage(contentsOfFile: url.path))
        let mirror = UIImage(cgImage: try XCTUnwrap(original.cgImage), scale: 1, orientation: .upMirrored)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let flipped = UIGraphicsImageRenderer(size: original.size, format: format).image { _ in
            mirror.draw(at: .zero)
        }
        let a = try preview(original, metal: false, label: "25-still-forward")
        let b = try preview(original, metal: true, label: "26-metal-forward")
        let c = try preview(flipped, metal: false, label: "27-still-mirror")
        let d = try preview(flipped, metal: true, label: "28-metal-mirror")
        func delta(_ first: [Int], _ second: [Int]) -> Double {
            let total = zip(first, second).reduce(0) { $0 + abs($1.0 - $1.1) }
            return Double(total) / Double(first.count)
        }
        let normal = delta(a, b)
        let mirrored = delta(c, d)
        let opposite = min(delta(a, d), delta(c, b))
        print("Metal comparison", normal, mirrored, opposite)
        XCTAssertLessThan(normal, 8)
        XCTAssertLessThan(mirrored, 8)
        XCTAssertGreaterThan(opposite, max(normal, mirrored) + 16)
    }
}
