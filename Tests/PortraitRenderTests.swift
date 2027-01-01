import CoreImage
import UIKit
import XCTest
@testable import DokaFree

final class PortraitRenderTests: XCTestCase {
    private func pixel(_ image: CIImage, pipeline: FilmPipeline) -> [Int] {
        var values = [UInt8](repeating: 0, count: 4)
        pipeline.context.render(image, toBitmap: &values, rowBytes: 4,
                                bounds: CGRect(x: 8, y: 8, width: 1, height: 1),
                                format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        return values.prefix(3).map(Int.init)
    }

    func testFlashSeparatesPersonFromBackgroundAndZeroIsAnExactBypass() {
        let pipeline = FilmPipeline()
        let rect = CGRect(x: 0, y: 0, width: 18, height: 18)
        let input = CIImage(color: CIColor(red: 0.45, green: 0.45, blue: 0.45)).cropped(to: rect)
        let effect = PortraitFinish(style: .flash, strength: 1)
        let foreground = pipeline.applyFinish(effect, to: input, matte: CIImage(color: .white).cropped(to: rect))
        let background = pipeline.applyFinish(effect, to: input, matte: CIImage(color: .black).cropped(to: rect))
        let dark = pixel(background, pipeline: pipeline)
        let light = pixel(foreground, pipeline: pipeline)
        XCTAssertTrue(zip(light, dark).allSatisfy { $0.0 > $0.1 + 12 })
        XCTAssertEqual(foreground.extent, input.extent)
        XCTAssertTrue(pipeline.applyFinish(PortraitFinish(style: .night, strength: 0), to: input) === input)
        print("Flash test foreground", light, "background", dark)
    }

    func testPortraitMatteRejectsUniformOrDegenerateInput() throws {
        var buffer: CVPixelBuffer?
        XCTAssertEqual(CVPixelBufferCreate(nil, 32, 32, kCVPixelFormatType_OneComponent8,
                                            nil, &buffer), kCVReturnSuccess)
        let mask = try XCTUnwrap(buffer)
        for value: UInt8 in [0, 128, 255] {
            CVPixelBufferLockBaseAddress(mask, [])
            let base = try XCTUnwrap(CVPixelBufferGetBaseAddress(mask))
            memset(base, Int32(value), CVPixelBufferGetBytesPerRow(mask) * 32)
            CVPixelBufferUnlockBaseAddress(mask, [])
            XCTAssertFalse(FilmPipeline.hasPersonBoundary(mask))
        }
        CVPixelBufferLockBaseAddress(mask, [])
        let base = try XCTUnwrap(CVPixelBufferGetBaseAddress(mask))
        memset(base, 0, CVPixelBufferGetBytesPerRow(mask) * 16)
        CVPixelBufferUnlockBaseAddress(mask, [])
        XCTAssertTrue(FilmPipeline.hasPersonBoundary(mask))
    }

    @MainActor
    func testSixPortraitStylesOnSameOriginal() throws {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "portrait", withExtension: "png"))
        let original = try XCTUnwrap(UIImage(contentsOfFile: url.path))
        let photo = CapturedPhoto(id: "sample", createdAt: Date(), originalImage: original, finalImage: original,
                                  filterId: "natural", photographerId: "romy", sceneLabel: "", score: 0, isImported: true)
        let renderer = FilmPipeline()
        let prints = renderer.styleThumbnails(for: photo, filterId: "doka_portrait", strength: 0.8, side: 384)
        XCTAssertEqual(prints.count, 6)
        XCTAssertEqual(Set(prints.values.compactMap { $0.pngData() }).count, 6)
        let format = UIGraphicsImageRendererFormat()
        format.opaque = true
        format.scale = 1
        let size = CGSize(width: 1230, height: 990)
        let sheet = UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor(white: 0.06, alpha: 1).setFill()
            context.fill(CGRect(origin: .zero, size: size))
            ("Romy   /   同一原片 · Doka 人像 · 强度 80%" as NSString).draw(
                at: CGPoint(x: 24, y: 26), withAttributes: [.font: UIFont.systemFont(ofSize: 28, weight: .semibold),
                                                          .foregroundColor: UIColor.white])
            for (i, style) in PortraitStyle.allCases.enumerated() {
                let x = CGFloat(24 + i % 3 * 402), y = CGFloat(94 + i / 3 * 448)
                prints[style]?.draw(in: CGRect(x: x, y: y, width: 378, height: 378))
                (style.title as NSString).draw(at: CGPoint(x: x, y: y + 390), withAttributes: [
                    .font: UIFont.systemFont(ofSize: 24, weight: .medium), .foregroundColor: UIColor.white
                ])
            }
        }
        let result = XCTAttachment(data: try XCTUnwrap(sheet.pngData()), uniformTypeIdentifier: "public.png")
        result.name = "30-portrait-styles"
        result.lifetime = .keepAlways
        add(result)
        let fx = PortraitFinish(style: .sunset, strength: 0.8)
        let saved = try XCTUnwrap(renderer.grade(original, filterId: "doka_portrait", photographerId: "romy",
                                                 exposureEV: 0, autoRetouch: true, finish: fx))
        XCTAssertEqual(saved.size, original.size)
        XCTAssertNotEqual(saved.pngData(), original.pngData())
        XCTAssertTrue(renderer.grade(original, filterId: "natural", photographerId: "romy",
                                     exposureEV: 0, autoRetouch: true, finish: fx) === original)
    }
}
