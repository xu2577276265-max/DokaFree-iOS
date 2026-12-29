import CoreImage
import UIKit
import XCTest
@testable import DokaFree

final class PortraitLightTests: XCTestCase {
    func testExposureDependsOnContrastAndManualIntent() {
        XCTAssertEqual(PortraitLight.correctionEV(face: 0.20, scene: 0.25, manualEV: 0), 0)
        XCTAssertEqual(PortraitLight.correctionEV(face: 0.59, scene: 0.93, manualEV: 0), 0)
        XCTAssertEqual(PortraitLight.correctionEV(face: 0.10, scene: 0.85, manualEV: 0), 0.50)
        XCTAssertEqual(PortraitLight.correctionEV(face: 0.10, scene: 0.85, manualEV: 0.30), 0.25)
        XCTAssertEqual(PortraitLight.correctionEV(face: 0.10, scene: 0.85, manualEV: -0.60), 0)
        XCTAssertEqual(PortraitLight.correctionEV(face: 0.97, scene: 0.52, manualEV: 0), -0.25)
        XCTAssertEqual(PortraitLight.correctionEV(face: .nan, scene: 0.8, manualEV: 0), 0)
    }

    private func flat(_ level: CGFloat, _ rect: CGRect) -> CIImage {
        CIImage(color: CIColor(red: level, green: level, blue: level)).cropped(to: rect)
    }

    private func redChannel(_ image: CIImage, at point: CGPoint, using pipeline: FilmPipeline) -> Int {
        var bytes = [UInt8](repeating: 0, count: 4)
        pipeline.context.render(image, toBitmap: &bytes, rowBytes: 4,
                                bounds: CGRect(origin: point, size: CGSize(width: 1, height: 1)),
                                format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        return Int(bytes[0])
    }

    func testCorrectionStaysOnSubjectAndDoesNotStack() {
        let pipeline = FilmPipeline()
        let rect = CGRect(x: 0, y: 0, width: 300, height: 400)
        let face = CGRect(x: 0.2, y: 0.7, width: 0.2, height: 0.2)
        let source = flat(0.23, CGRect(x: 60, y: 280, width: 60, height: 80))
            .composited(over: flat(0.9, rect))
        let result = pipeline.adjustPortrait(source, sample: source, faces: [face], manualEV: 0)
        let duplicate = pipeline.adjustPortrait(source, sample: source, faces: [face, face], manualEV: 0)
        let eye = CGPoint(x: 90, y: 320)
        let background = CGPoint(x: 90, y: 80)
        XCTAssertEqual(result.extent, rect)
        XCTAssertGreaterThan(redChannel(result, at: eye, using: pipeline), redChannel(source, at: eye, using: pipeline))
        XCTAssertLessThanOrEqual(abs(redChannel(result, at: background, using: pipeline)
                                     - redChannel(source, at: background, using: pipeline)), 1)
        XCTAssertLessThanOrEqual(abs(redChannel(result, at: eye, using: pipeline)
                                     - redChannel(duplicate, at: eye, using: pipeline)), 1)
        XCTAssertTrue(pipeline.adjustPortrait(source, sample: source, faces: [], manualEV: 0) === source)
        XCTAssertTrue(pipeline.adjustPortrait(source, sample: source, faces: [face], manualEV: 0.6) === source)

        let bright = flat(0.97, rect)
        let protected = pipeline.adjustPortrait(bright, sample: bright, faces: [face], manualEV: 0)
        XCTAssertLessThan(redChannel(protected, at: eye, using: pipeline), redChannel(bright, at: eye, using: pipeline))
    }

    func testNoMeteringWithoutOptInRomyAndRetouch() {
        let pipeline = FilmPipeline()
        let source = flat(0.5, CGRect(x: 0, y: 0, width: 120, height: 120))
        for (person, automatic, optIn) in [("romy", false, true), ("romy", true, false), ("nick", true, true)] {
            let input = pipeline.meteredInput(source, photographerId: person, manualEV: 0,
                                             autoRetouch: automatic, portraitMetering: optIn)
            XCTAssertTrue(input === source)
        }
    }

    @MainActor
    func testRomyPortraitPrintFromRealFixture() throws {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "portrait", withExtension: "png"))
        let photo = try XCTUnwrap(UIImage(contentsOfFile: url.path))
        let pipeline = FilmPipeline()
        let film = AIPhotographer.byId("romy").defaultFilterId
        let result = try XCTUnwrap(pipeline.grade(photo, filterId: film, photographerId: "romy",
                                                  exposureEV: 0, autoRetouch: true, portraitMetering: true))
        XCTAssertEqual(photo.size, result.size)
        XCTAssertTrue(pipeline.grade(photo, filterId: "natural", photographerId: "romy",
                                    exposureEV: 0.4, autoRetouch: true, portraitMetering: true) === photo)
        XCTAssertNotEqual(try XCTUnwrap(photo.pngData()), try XCTUnwrap(result.pngData()))

        // Side-by-side evidence only. Neither the original nor the print contains any label.
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let size = CGSize(width: 1096, height: 704)
        let sheet = UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor(white: 0.06, alpha: 1).setFill()
            context.fill(CGRect(origin: .zero, size: size))
            ("Romy  /  人像直出" as NSString).draw(at: CGPoint(x: 24, y: 28), withAttributes: [
                .font: UIFont.systemFont(ofSize: 32, weight: .semibold), .foregroundColor: UIColor.white
            ])
            for (index, image) in [photo, result].enumerated() {
                let x = CGFloat(24 + 536 * index)
                image.draw(in: CGRect(x: x, y: 96, width: 512, height: 512))
                let label = index == 0 ? "原片" : "\(FilmPreset.byId(film).name)  ·  自动精修"
                (label as NSString).draw(at: CGPoint(x: x, y: 632), withAttributes: [
                    .font: UIFont.systemFont(ofSize: 25, weight: .medium), .foregroundColor: UIColor.white
                ])
            }
        }
        let item = XCTAttachment(data: try XCTUnwrap(sheet.pngData()), uniformTypeIdentifier: "public.png")
        item.name = "16-portrait-print"
        item.lifetime = .keepAlways
        add(item)
    }
}
