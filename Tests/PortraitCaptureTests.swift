import CoreImage
import UIKit
import Vision
import XCTest
@testable import DokaFree

final class PortraitCaptureTests: XCTestCase {
    private func portrait() throws -> CIImage {
        let file = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "portrait", withExtension: "png"))
        return try XCTUnwrap(CIImage(contentsOf: file, options: [.applyOrientationProperty: true]))
    }

    private func pixel(_ source: CIImage, x: CGFloat, y: CGFloat, using pipeline: FilmPipeline) -> [Int] {
        var bytes = [UInt8](repeating: 0, count: 4)
        pipeline.context.render(source, toBitmap: &bytes, rowBytes: 4,
                                bounds: CGRect(x: x, y: y, width: 1, height: 1), format: .RGBA8,
                                colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        return bytes.prefix(3).map { Int($0) }
    }

    @MainActor
    func testMissingEyeRecoveryMatchesOnlyCurrentFace() throws {
        let pipeline = FilmPipeline()
        let photo = pipeline.cropToAspect(try portrait(), ratio: .threeFour)
        let bitmap = try XCTUnwrap(pipeline.renderUIImage(photo)?.cgImage)
        func run(_ request: VNRequest) -> Bool {
            #if targetEnvironment(simulator)
            configureSimulatorVision(request)
            #endif
            do {
                try makeVisionHandler(bitmap).perform([request])
                return true
            } catch { return false }
        }
        let rectangles = VNDetectFaceRectanglesRequest()
        XCTAssertTrue(run(rectangles))
        let box = try XCTUnwrap(rectangles.results?.compactMap(PortraitVision.viewfinderBox).first)
        let missing = PortraitFace(box: box, eyes: nil)
        let size = photo.extent.size
        let found = try XCTUnwrap(PortraitVision.recoverEyes(for: missing, imageSize: size, perform: run))
        XCTAssertEqual(found.box, box)
        XCTAssertNotNil(found.eyes)
        let wrong = PortraitFace(box: CGRect(x: 0.76, y: 0.78, width: 0.17, height: 0.17), eyes: nil)
        XCTAssertNil(PortraitVision.recoverEyes(for: wrong, imageSize: size, perform: run))
        XCTAssertNil(PortraitVision.recoverEyes(for: missing, imageSize: size) { _ in false })
        XCTAssertNil(PortraitVision.recoverEyes(for: found, imageSize: size) { _ in
            XCTFail("Do not replace a valid eye measurement")
            return false
        })
        let steady = PortraitFace(box: box, eyes: .init(x: Double(box.midX), y: Double(box.midY)), lids: .open)
        let shifted = PortraitFace(box: box, eyes: .init(x: Double(box.midX + 0.1 * box.width),
                                                         y: Double(box.midY)), lids: .open)
        var blink = steady
        blink.lids = .closed
        XCTAssertTrue(PortraitVision.agrees(steady, steady))
        for bad in [missing, shifted, blink] {
            XCTAssertFalse(PortraitVision.agrees(steady, bad))
            #if targetEnvironment(simulator)
            var calls = 0
            XCTAssertNil(PortraitVision.checkedEyes { calls += 1; return calls == 1 ? steady : bad })
            XCTAssertEqual(calls, 2)
            #endif
        }
        XCTAssertEqual(PortraitVision.checkedEyes { steady }, steady)
    }

    @MainActor
    func testBurstRanksRealPortraitAboveDefocusAndDarkness() throws {
        let pipeline = FilmPipeline()
        let input = try portrait()
        let blur = input.clampedToExtent().applyingGaussianBlur(sigma: 9).cropped(to: input.extent)
        let dim = input.applyingFilter("CIExposureAdjust", parameters: ["inputEV": -5.0])
        let payloads = try [blur, input, dim].map { frame in
            try XCTUnwrap(pipeline.renderUIImage(frame)?.jpegData(compressionQuality: 0.95))
        }
        let burst = try XCTUnwrap(pipeline.compareBurst(payloads, ratio: .threeFour, anchor: nil))
        XCTAssertEqual(burst.frames.count, 3)
        print("Portrait burst scores", burst.frames.map(\.measurement))
        XCTAssertEqual(burst.recommended, 1)
        XCTAssertEqual(burst.selected, 1)
        let best = burst.frames[1]
        XCTAssertTrue(best.measurement.subject)
        XCTAssertGreaterThan(best.measurement.clarity ?? 0, 0.2)
        XCTAssertNotEqual(best.measurement.eyes, .closed)
        XCTAssertGreaterThan(best.measurement.rank, burst.frames[0].measurement.rank)
        XCTAssertGreaterThan(best.measurement.rank, burst.frames[2].measurement.rank)
        XCTAssertEqual(best.encoded, payloads[1])
        XCTAssertGreaterThan(burst.estimatedBytes, payloads.reduce(0) { $0 + $1.count })
        let result = try XCTUnwrap(pipeline.capturedSource(best.encoded, ratio: .threeFour))
        XCTAssertEqual(result.size.width / result.size.height, 0.75, accuracy: 0.005)
    }

    @MainActor
    func testBurstKeepsUsableFramesWhenInputOrSubjectIsMissing() throws {
        let pipeline = FilmPipeline()
        let flat = CIImage(color: CIColor(red: 0.5, green: 0.5, blue: 0.5))
            .cropped(to: CGRect(x: 0, y: 0, width: 200, height: 300))
        let data = try XCTUnwrap(pipeline.renderUIImage(flat)?.jpegData(compressionQuality: 0.95))
        XCTAssertNil(pipeline.compareBurst([Data()], ratio: .threeFour, anchor: nil))
        let burst = try XCTUnwrap(pipeline.compareBurst([Data(), data, data], ratio: .threeFour, anchor: nil))
        XCTAssertEqual(burst.frames.count, 2)
        XCTAssertFalse(burst.frames[0].measurement.subject)
        XCTAssertEqual(burst.recommended, 0)
        XCTAssertTrue(burst.title.contains("保留首张"))
        let bytes = try XCTUnwrap(pipeline.renderUIImage(try portrait())?.jpegData(compressionQuality: 0.95))
        let other = CGRect(x: 0.8, y: 0.84, width: 0.07, height: 0.06)
        let unmatched = try XCTUnwrap(pipeline.compareBurst([bytes], ratio: .threeFour, anchor: other))
        XCTAssertFalse(unmatched.frames[0].measurement.subject)
    }

    func testAdaptiveFillIsSymmetricBoundedAndRespectsManualEV() {
        XCTAssertEqual(PortraitLight.sideFill(left: 0.1, right: 0.1, manualEV: 0), 0)
        XCTAssertEqual(PortraitLight.sideFill(left: 0.9, right: 0.1, manualEV: 0), 0.24)
        XCTAssertEqual(PortraitLight.sideFill(left: 0.1, right: 0.9, manualEV: 0.3), 0.12)
        XCTAssertEqual(PortraitLight.sideFill(left: 0.1, right: 0.9, manualEV: -0.6), 0)
        XCTAssertEqual(PortraitLight.sideFill(left: .nan, right: 0.9, manualEV: 0), 0)
        XCTAssertEqual(PortraitLight.colorWeight(saturation: 1, warmth: -1, light: 1, manualEV: 0), 0.56)
        XCTAssertEqual(PortraitLight.colorWeight(saturation: 1, warmth: 1, light: 1, manualEV: 0.6), 0)
        XCTAssertEqual(PortraitLight.colorWeight(saturation: .nan, warmth: 1, light: 1, manualEV: 0), 0)
    }

    func testSideFillOnlyLiftsShadedCheek() {
        let pipeline = FilmPipeline()
        let rect = CGRect(x: 100, y: 80, width: 300, height: 300)
        let face = CGRect(x: 0.25, y: 0.25, width: 0.50, height: 0.50)
        let left = CIImage(color: CIColor(red: 0.24, green: 0.24, blue: 0.24))
            .cropped(to: CGRect(x: 100, y: 80, width: 150, height: 300))
        let right = CIImage(color: CIColor(red: 0.78, green: 0.78, blue: 0.78)).cropped(to: rect)
        let source = left.composited(over: right)
        let input = pipeline.portraitTreatment(source, sample: source, faces: [face], manualEV: 0)
        func delta(_ x: CGFloat) -> Int {
            pixel(input.image, x: x, y: 230, using: pipeline)[0] - pixel(source, x: x, y: 230, using: pipeline)[0]
        }
        XCTAssertGreaterThan(delta(217), 1)
        XCTAssertLessThanOrEqual(abs(delta(294)), 1)
        XCTAssertLessThanOrEqual(abs(delta(101)), 1)
        XCTAssertEqual(rect, input.image.extent)
    }

    func testChromaProtectionKeepsFilmOutsideFaceAndRespectsMonochrome() throws {
        let pipeline = FilmPipeline()
        let rect = CGRect(x: 0, y: 0, width: 320, height: 320)
        let face = CGRect(x: 0.3, y: 0.3, width: 0.4, height: 0.4)
        let raw = CIImage(color: CIColor(red: 0.66, green: 0.51, blue: 0.43)).cropped(to: rect)
        let film = CIImage(color: CIColor(red: 0.25, green: 0.50, blue: 0.84)).cropped(to: rect)
        let input = pipeline.portraitTreatment(raw, sample: raw, faces: [face], manualEV: 0)
        let graded = input.protectColor(film, monochrome: false)
        let center = pixel(graded, x: 160, y: 160, using: pipeline)
        let before = pixel(film, x: 160, y: 160, using: pipeline)
        XCTAssertGreaterThan(center[0], before[0])
        XCTAssertLessThan(center[2], before[2])
        // Compare each background point with itself. A constant 0.5 can
        // quantise to either 127 or 128 on an 8-bit destination. Require a
        // genuinely zero mask and no change larger than one code value.
        let mask = try XCTUnwrap(input.colorMask)
        for point in [CGPoint(x: 16, y: 20), CGPoint(x: 300, y: 24),
                      CGPoint(x: 24, y: 298), CGPoint(x: 300, y: 300)] {
            var rgba = [UInt8](repeating: 0, count: 4)
            pipeline.context.render(mask, toBitmap: &rgba, rowBytes: 4,
                bounds: CGRect(origin: point, size: CGSize(width: 1, height: 1)),
                format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
            XCTAssertEqual(rgba[3], 0)
            let reference = pixel(film, x: point.x, y: point.y, using: pipeline)
            let result = pixel(graded, x: point.x, y: point.y, using: pipeline)
            for (a, b) in zip(reference, result) {
                XCTAssertLessThanOrEqual(abs(a - b), 1, "Background changed at \(point)")
            }
        }
        XCTAssertTrue(input.protectColor(film, monochrome: true) === film)
        let plain = pipeline.portraitTreatment(raw, sample: raw, faces: [], manualEV: 0)
        XCTAssertTrue(plain.protectColor(film, monochrome: false) === film)
    }

    func testFaceMaskUsesLinearCoverageAndTracksTallFaces() throws {
        let pipeline = FilmPipeline()
        let rect = CGRect(x: 64, y: 28, width: 320, height: 400)
        let face = CGRect(x: 0.375, y: 0.30, width: 0.25, height: 0.40)
        let neutral = CIImage(color: CIColor(red: 0.45, green: 0.45, blue: 0.45)).cropped(to: rect)
        func alpha(_ mask: CIImage, _ dx: CGFloat, _ dy: CGFloat) -> Double {
            var rgba = [UInt8](repeating: 0, count: 4)
            pipeline.context.render(mask, toBitmap: &rgba, rowBytes: 4,
                bounds: CGRect(x: rect.midX + dx, y: rect.midY + dy, width: 1, height: 1),
                format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
            return Double(rgba[3]) / 255
        }
        for manualEV in [0.0, 0.3, -0.3] {
            let input = pipeline.portraitTreatment(neutral, sample: neutral,
                                                    faces: [face, face], manualEV: manualEV)
            let mask = try XCTUnwrap(input.colorMask)
            let strength = PortraitLight.colorWeight(saturation: 0, warmth: 0, light: 0.45, manualEV: manualEV)
            XCTAssertEqual(alpha(mask, 0, 0), strength, accuracy: 0.012)
            XCTAssertEqual(alpha(mask, 0, 44), strength, accuracy: 0.012)
            XCTAssertEqual(alpha(mask, 0, -44), strength, accuracy: 0.012)
            XCTAssertGreaterThan(alpha(mask, 36, 0), 0)
            XCTAssertLessThan(alpha(mask, 36, 0), strength)
            XCTAssertEqual(alpha(mask, 54, 0), 0)
            XCTAssertEqual(alpha(mask, 0, 110), 0)
        }
        XCTAssertNil(pipeline.portraitTreatment(neutral, sample: neutral,
                                                 faces: [face], manualEV: 0.6).colorMask)
    }

    @MainActor
    func testRomyLocalizedColorOnPublicPortrait() throws {
        let pipeline = FilmPipeline()
        let raw = try portrait()
        let metered = pipeline.preparePortrait(raw, photographerId: "romy", manualEV: 0,
                                               autoRetouch: true, portraitMetering: true)
        XCTAssertNotNil(metered.colorMask)
        let params = FilmPreset.byId("cinestill_800t").params
        let film = pipeline.apply(to: metered.image, params: params, includeGrain: false)
        let output = metered.protectColor(film, monochrome: false)
        let images = try [raw, film, output].map { try XCTUnwrap(pipeline.renderUIImage($0)) }
        XCTAssertNotEqual(try XCTUnwrap(images[1].pngData()), try XCTUnwrap(images[2].pngData()))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let size = CGSize(width: 1584, height: 690)
        let sheet = UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor(white: 0.06, alpha: 1).setFill()
            context.fill(CGRect(origin: .zero, size: size))
            ("Romy  /  人像色彩保护" as NSString).draw(at: CGPoint(x: 24, y: 26), withAttributes: [
                .font: UIFont.systemFont(ofSize: 32, weight: .semibold), .foregroundColor: UIColor.white
            ])
            for (i, name) in ["原片", "Cine 800T · 局部测光", "同一胶片 · 加入脸部色彩保护"].enumerated() {
                let x = CGFloat(24 + i * 516)
                images[i].draw(in: CGRect(x: x, y: 90, width: 504, height: 504))
                (name as NSString).draw(at: CGPoint(x: x, y: 618), withAttributes: [
                    .font: UIFont.systemFont(ofSize: 25, weight: .medium), .foregroundColor: UIColor.white
                ])
            }
        }
        let attachment = XCTAttachment(data: try XCTUnwrap(sheet.pngData()), uniformTypeIdentifier: "public.png")
        attachment.lifetime = .keepAlways
        attachment.name = "40-portrait-light"
        add(attachment)
    }
}
