import CoreImage
import UIKit
import XCTest
@testable import DokaFree

/// Pixel checks on the actual Core Image rendering path. No new launch flags.
final class FinalStyleGridTests: XCTestCase {
    private let space = CGColorSpace(name: CGColorSpace.sRGB)!

    private func samples(_ image: CIImage, _ pipeline: FilmPipeline) -> [UInt8] {
        let w = Int(image.extent.width)
        let h = Int(image.extent.height)
        var values = [UInt8](repeating: 0, count: w * h * 4)
        pipeline.context.render(image, toBitmap: &values, rowBytes: w * 4,
                                bounds: image.extent, format: .RGBA8, colorSpace: space)
        return values
    }

    private func delta(_ x: [UInt8], _ y: [UInt8]) -> Double {
        var sum = 0
        for k in stride(from: 0, to: x.count, by: 4) {
            for channel in 0..<3 { sum += abs(Int(x[k+channel]) - Int(y[k+channel])) }
        }
        return Double(sum) / Double(x.count / 4 * 3)
    }

    @MainActor
    func testEveryColorFilmAtEveryStrength() throws {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "portrait", withExtension: "png"))
        let raw = try XCTUnwrap(UIImage(contentsOfFile: url.path))
        let input = CIImage(cgImage: try XCTUnwrap(raw.cgImage))
        let original = input.transformed(by: CGAffineTransform(scaleX: 0.25, y: 0.25),
                                         highQualityDownsample: true)
        XCTAssertEqual(original.extent.size, CGSize(width: 128, height: 128))
        let pipeline = FilmPipeline()
        let colors = FilmPreset.all.filter { !$0.params.mono && $0.id != "natural" }
        let styles = PortraitStyle.allCases.filter { $0 != .classic }
        XCTAssertEqual(colors.count, 7)
        XCTAssertEqual(styles.count, 5)
        var steps = 0
        var minStep = Double.greatestFiniteMagnitude
        var minFull = Double.greatestFiniteMagnitude
        var maxFull = 0.0
        var minPair = Double.greatestFiniteMagnitude
        for preset in colors {
            // Freeze the base grain and evaluate each transform on the same
            // image. Compare visible pixels, not the RGB table bytes.
            let film = pipeline.apply(to: original, params: preset.params, includeGrain: false)
            let base = samples(film, pipeline)
            var last: [[UInt8]] = []
            for style in styles {
                var previous = 0.0
                for strength in [0.4, 0.6, 0.8, 1.0] {
                    let fx = PortraitFinish(style: style, strength: strength).applicable(to: preset.id)
                    XCTAssertEqual(fx.amount, strength)
                    let image = pipeline.applyFinish(fx, to: film)
                    XCTAssertEqual(image.extent, original.extent)
                    let pixels = samples(image, pipeline)
                    let difference = delta(pixels, base)
                    let step = difference - previous
                    XCTAssertGreaterThan(step, 0.12, "\(preset.id) \(style) \(strength)")
                    minStep = min(minStep, step)
                    previous = difference
                    steps += 1
                    if strength == 1 {
                        for other in last { minPair = min(minPair, delta(pixels, other)) }
                        last.append(pixels)
                    }
                }
                minFull = min(minFull, previous)
                maxFull = max(maxFull, previous)
            }
        }
        XCTAssertEqual(steps, 140)
        XCTAssertGreaterThan(minFull, 1.0)
        XCTAssertGreaterThan(minPair, 1.0)
        print("EFFECT_GRID", steps, minStep, minFull, maxFull, minPair)
    }

    @MainActor
    func testExportAndSwitchingAcrossAllNineFilms() throws {
        let camera = CameraManager()
        XCTAssertEqual(camera.portraitFinish, .classic)
        XCTAssertEqual(camera.portraitPlacement, .automatic)
        XCTAssertFalse(camera.hasPortraitPin)
        XCTAssertFalse(camera.armed)
        XCTAssertFalse(camera.bestOfThree)
        XCTAssertTrue(camera.showPoseAdvice)
        let fx = PortraitFinish(style: .sunset, strength: 1)
        let pipeline = camera.pipeline
        var count = 0
        var graySpread = 0.0
        for (name, ext) in [("portrait","png"), ("coffee","png"), ("landscape","jpg"), ("night","jpg")] {
            let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: name, withExtension: ext))
            let raw = try XCTUnwrap(UIImage(contentsOfFile: url.path))
            let ref = try XCTUnwrap(raw.cgImage)
            let initial = try XCTUnwrap(raw.pngData())
            var results = Set<Data>()
            for film in FilmPreset.all {
                try autoreleasepool {
                    // Capture natural/monochrome despite the requested warm look.
                    let image = try XCTUnwrap(pipeline.grade(raw, filterId: film.id, photographerId: "romy",
                        exposureEV: 0, autoRetouch: true, finish: fx))
                    let cg = try XCTUnwrap(image.cgImage)
                    XCTAssertEqual(ref.width, cg.width)
                    XCTAssertEqual(ref.height, cg.height)
                    let blob = try XCTUnwrap(image.jpegData(compressionQuality: 0.94))
                    let saved = try XCTUnwrap(UIImage(data: blob)?.cgImage)
                    XCTAssertEqual(ref.width, saved.width)
                    XCTAssertEqual(ref.height, saved.height)
                    XCTAssertTrue(results.insert(blob).inserted)
                    if film.id == "natural" { XCTAssertTrue(image === raw) }
                    if film.params.mono {
                        let pixels = samples(CIImage(cgImage: saved), pipeline)
                        var sum = 0
                        for i in stride(from: 0, to: pixels.count, by: 4) {
                            let high = max(pixels[i], pixels[i+1], pixels[i+2])
                            let low = min(pixels[i], pixels[i+1], pixels[i+2])
                            sum += Int(high - low)
                        }
                        graySpread = max(graySpread, Double(sum) / Double(pixels.count / 4))
                    }
                    count += 1
                }
            }
            XCTAssertEqual(results.count, 9)
            XCTAssertEqual(raw.pngData(), initial)
        }
        XCTAssertLessThan(graySpread, 2.0)
        XCTAssertEqual(count, 36)
        for style in PortraitStyle.allCases where style != .classic {
            for safe in ["ilford_hp5", "natural"] {
                camera.choosePortraitStyle(style)
                XCTAssertEqual(camera.effectiveFinish.style, style)
                camera.selectedFilterId = safe
                XCTAssertEqual(camera.effectiveFinish, .classic)
                camera.choosePortraitStyle(style)
                XCTAssertEqual(camera.selectedFilterId, "doka_portrait")
                for photographer in ["nick","mina","koji"] {
                    camera.selectedPhotographerId = photographer
                    XCTAssertEqual(camera.effectiveFinish, .classic)
                }
                camera.selectedPhotographerId = "romy"
            }
        }
        print("EFFECT_EXPORT", count, graySpread)
    }
}
