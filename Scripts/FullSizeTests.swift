// Full-resolution memory, orientation and render checks on a disposable iPhone.
// A public sample is enlarged to exercise the real pixel count and file paths.
// Its detail is not a measure of the physical iPhone lens.
import CoreImage
import ImageIO
import UIKit
import XCTest
@testable import DokaFree

final class FullSizeTests: XCTestCase {
    private let portrait = CGSize(width: 3024, height: 4032)

    private func sample(_ image: CGImage) throws -> [UInt8] {
        let info = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        let ctx = try XCTUnwrap(CGContext(data: nil, width: 48, height: 64, bitsPerComponent: 8,
                                         bytesPerRow: 192, space: CGColorSpaceCreateDeviceRGB(),
                                         bitmapInfo: info))
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: 48, height: 64))
        let data = try XCTUnwrap(ctx.data)
        return withExtendedLifetime(ctx) { Array(UnsafeRawBufferPointer(start: data, count: 48 * 64 * 4)) }
    }

    private func difference(_ a: [UInt8], _ b: [UInt8], mirrored: Bool = false) -> Double {
        var delta = 0
        for y in 0..<64 {
            for x in 0..<48 {
                let i = (48 * y + x) * 4
                let j = (48 * y + (mirrored ? 47 - x : x)) * 4
                for c in 0..<3 { delta += abs(Int(a[i + c]) - Int(b[j + c])) }
            }
        }
        return Double(delta) / Double(48 * 64 * 3)
    }

    private func input(_ orientation: CGImagePropertyOrientation,
                       pipeline: FilmPipeline) throws -> (Data, [UInt8]) {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "portrait", withExtension: "png"))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let original = try XCTUnwrap(UIImage(contentsOfFile: url.path))
        let canvas = UIGraphicsImageRenderer(size: portrait, format: format).image { _ in
            original.draw(in: CGRect(x: -504, y: 0, width: 4032, height: 4032))
        }
        let upright = try XCTUnwrap(canvas.cgImage)
        let storage = CIImage(cgImage: upright).oriented(.left)
        let raw = try XCTUnwrap(pipeline.context.createCGImage(storage, from: storage.extent))
        XCTAssertEqual(raw.width, 4032)
        XCTAssertEqual(raw.height, 3024)
        let bytes = NSMutableData()
        let encoder = try XCTUnwrap(CGImageDestinationCreateWithData(bytes, "public.jpeg" as CFString, 1, nil))
        let options: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: 0.90,
                                        kCGImagePropertyOrientation: orientation.rawValue]
        CGImageDestinationAddImage(encoder, raw, options as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(encoder))
        return (bytes as Data, try sample(upright))
    }

    private func render(mirrored: Bool, pipeline: FilmPipeline) throws -> Data {
        let orientation: CGImagePropertyOrientation = mirrored ? .leftMirrored : .right
        let (jpeg, reference) = try autoreleasepool { try input(orientation, pipeline: pipeline) }
        let imported = try autoreleasepool { () throws -> [UInt8] in
            let source = try XCTUnwrap(UIImage(data: jpeg))
            XCTAssertEqual(source.imageOrientation, mirrored ? .leftMirrored : .right)
            let image = try XCTUnwrap(pipeline.uprightOriginal(source))
            XCTAssertEqual(image.size, portrait)
            return try sample(XCTUnwrap(image.cgImage))
        }
        let pixels = try XCTUnwrap(CIImage(data: jpeg, options: [.applyOrientationProperty: true]))
        let original = try XCTUnwrap(pipeline.renderUIImage(pipeline.cropToAspect(pixels, ratio: .threeFour)))
        XCTAssertEqual(original.size, portrait)
        let captured = try sample(XCTUnwrap(original.cgImage))
        let expected = difference(captured, reference, mirrored: mirrored)
        let reversed = difference(captured, reference, mirrored: !mirrored)
        XCTAssertLessThan(expected, 4)
        XCTAssertGreaterThan(reversed, expected + 12)
        XCTAssertLessThan(difference(imported, captured), 3)
        let graded = try XCTUnwrap(pipeline.grade(original, filterId: "doka_portrait",
                                                   photographerId: "romy", exposureEV: 0,
                                                   autoRetouch: true, portraitMetering: true))
        XCTAssertEqual(graded.size, portrait)
        XCTAssertEqual(graded.imageOrientation, .up)
        let output = try XCTUnwrap(graded.jpegData(compressionQuality: 0.9))
        let decoded = try XCTUnwrap(UIImage(data: output))
        XCTAssertEqual(decoded.size, portrait)
        let referencePrint = try sample(XCTUnwrap(decoded.cgImage))
        let change = difference(captured, referencePrint)
        XCTAssertGreaterThan(change, 1)
        print("Full size 3024x4032 mirrored", mirrored, "orientation error", expected,
              "opposite", reversed, "film change", change, "bytes", output.count)
        // Exercise the same high-resolution recipe that the studio applies
        // after the thumbnail is tapped. Compare it to the base film, then
        // require an exact return to the retained, unfiltered original.
        let effect = PortraitFinish(style: mirrored ? .cinema : .flash, strength: 0.8)
        try autoreleasepool {
            let styled = try XCTUnwrap(pipeline.grade(original, filterId: "doka_portrait",
                                                       photographerId: "romy", exposureEV: 0,
                                                       autoRetouch: true, portraitMetering: true, finish: effect))
            let bytes = try XCTUnwrap(styled.jpegData(compressionQuality: 0.9))
            let reopened = try XCTUnwrap(UIImage(data: bytes))
            XCTAssertEqual(reopened.size, portrait)
            XCTAssertEqual(reopened.imageOrientation, .up)
            let samples = try sample(XCTUnwrap(reopened.cgImage))
            let delta = difference(samples, referencePrint)
            let opposite = difference(samples, referencePrint, mirrored: true)
            XCTAssertGreaterThan(delta, 1)
            XCTAssertGreaterThan(opposite, delta + 12)
            let reset = try XCTUnwrap(pipeline.grade(original, filterId: "natural",
                                                      photographerId: "romy", exposureEV: 0,
                                                      autoRetouch: true, portraitMetering: true, finish: effect))
            XCTAssertTrue(reset === original)
            XCTAssertEqual(try sample(XCTUnwrap(reset.cgImage)), captured)
            print("Full style", effect.style.rawValue, "3024x4032", delta, opposite, bytes.count)
        }
        return output
    }

    func testFullSizeOrientationRetouchAndReopen() async throws {
        let pipeline = FilmPipeline()
        for mirrored in [false, true] {
            let data = try autoreleasepool { try render(mirrored: mirrored, pipeline: pipeline) }
            let photo = try XCTUnwrap(UIImage(data: data))
            let report = try await OnDevicePhotoAnalyzer.analyze(photo)
            XCTAssertEqual(report.scene, .portrait)
            XCTAssertEqual(report.scene.suggestedFilms.first?.id, "doka_portrait")
            let attachment = XCTAttachment(data: data, uniformTypeIdentifier: "public.jpeg")
            attachment.name = mirrored ? "full-mirrored" : "full-upright"
            attachment.lifetime = .keepAlways
            add(attachment)
        }
    }
}
