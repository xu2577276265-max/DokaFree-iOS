import XCTest
import UIKit
import CoreImage
import Combine
@testable import DokaFree

final class CameraPipelineTests: XCTestCase {
    func testVisionChangesWithPhotoContent() async throws {
        guard #available(iOS 18.0, *) else { throw XCTSkip("Aesthetics requires iOS 18") }
        var scores = Set<Int>()
        var tags = Set<[String]>()
        let photos: [(String, String, PhotoScene)] = [
            ("coffee", "png", .food), ("landscape", "jpg", .landscape), ("night", "jpg", .night)
        ]
        for (name, ext, expected) in photos {
            let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: name, withExtension: ext))
            let input = try XCTUnwrap(UIImage(contentsOfFile: url.path))
            let result = try await OnDevicePhotoAnalyzer.analyze(input)
            XCTAssertEqual(result.scene, expected, name)
            print("Analysis path", name, result.usesImageFeatures ? "feature estimate" : "native Vision")
            #if !targetEnvironment(simulator)
            XCTAssertFalse(result.usesImageFeatures, "Physical device must pass the native Vision checks")
            #endif
            guard case .score(let score) = result.aesthetics else {
                XCTFail("Missing aesthetics for \(name)")
                continue
            }
            scores.insert(score)
            let detected = try XCTUnwrap(result.tags)
            XCTAssertFalse(detected.isEmpty, name)
            tags.insert(detected)
        }
        XCTAssertGreaterThan(scores.count, 1, "Identical scores on unrelated photos: \(scores)")
        XCTAssertEqual(tags.count, 3, "Identical tags on unrelated photos: \(tags)")
    }

    func testResizedJPEGKeepsSceneAndFilmChoices() async throws {
        let photos: [(String, String, PhotoScene)] = [
            ("coffee", "png", .food), ("landscape", "jpg", .landscape), ("night", "jpg", .night)
        ]
        for (name, ext, expected) in photos {
            let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: name, withExtension: ext))
            let image = try XCTUnwrap(UIImage(contentsOfFile: url.path))
            let small = try XCTUnwrap(image.preparingThumbnail(of: CGSize(width: 480, height: 480)))
            let data = try XCTUnwrap(small.jpegData(compressionQuality: 0.76))
            let compressed = try XCTUnwrap(UIImage(data: data))
            let report = try await OnDevicePhotoAnalyzer.analyze(compressed)
            XCTAssertEqual(report.scene, expected, name)
            XCTAssertEqual(report.scene.suggestedFilms.map(\.id), expected.suggestedFilms.map(\.id))
            let estimate = ImageFeatures.estimate(image: try XCTUnwrap(compressed.cgImage), faceArea: 0, text: nil)
            XCTAssertEqual(estimate?.scene, expected, "Feature estimate for \(name)")
            XCTAssertEqual(estimate?.usesImageFeatures, true)
        }
    }

    private func sample() -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let size = CGSize(width: 720, height: 480)
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(origin: .zero, size: size))
            UIColor(red: 0.75, green: 0.28, blue: 0.1, alpha: 1).setFill()
            context.fill(CGRect(x: 0, y: 0, width: 180, height: 480))
            ("DOKA 2026" as NSString).draw(at: CGPoint(x: 210, y: 185), withAttributes: [
                .font: UIFont.systemFont(ofSize: 76, weight: .semibold),
                .foregroundColor: UIColor.black
            ])
        }
    }

    func testRenderEveryFilmAndEveryPhotographer() throws {
        let pipeline = FilmPipeline()
        let original = sample()
        var renders = Set<Data>()
        for preset in FilmPreset.all {
            let output = try XCTUnwrap(pipeline.grade(original, filterId: preset.id,
                                                    photographerId: "romy", exposureEV: 0,
                                                    autoRetouch: false))
            XCTAssertEqual(output.size, original.size)
            if preset.id == "natural" { XCTAssertTrue(output === original) }
            let bytes = try XCTUnwrap(output.pngData())
            renders.insert(bytes)
        }
        XCTAssertEqual(renders.count, 9)
        for photographer in AIPhotographer.all {
            let output = try XCTUnwrap(pipeline.grade(original, filterId: photographer.defaultFilterId,
                                                    photographerId: photographer.id, exposureEV: 0,
                                                    autoRetouch: true))
            XCTAssertEqual(output.size, original.size)
            let plain = pipeline.grade(original, filterId: "natural", photographerId: photographer.id,
                                       exposureEV: 0.6, autoRetouch: true)
            XCTAssertTrue(plain === original)
        }
    }

    func testOrientationAndCenteredCrop() throws {
        let pipeline = FilmPipeline()
        let cg = try XCTUnwrap(sample().cgImage)
        for orientation in [UIImage.Orientation.right, .left, .leftMirrored, .rightMirrored] {
            let rotated = UIImage(cgImage: cg, scale: 1, orientation: orientation)
            let upright = try XCTUnwrap(pipeline.uprightOriginal(rotated))
            XCTAssertEqual(upright.imageOrientation, .up)
            XCTAssertEqual(upright.size, CGSize(width: 480, height: 720))
        }
        for ratio in AspectRatioMode.allCases {
            let crop = pipeline.cropToAspect(CIImage(cgImage: cg), ratio: ratio)
            XCTAssertEqual(crop.extent.origin, .zero)
            XCTAssertEqual(Double(crop.extent.width / crop.extent.height), ratio.widthOverHeight, accuracy: 0.003)
        }
    }

    @MainActor
    func testImportAndRegradePreserveOriginalAndNeverRequestSave() async throws {
        let camera = CameraManager()
        let original = sample()
        camera.aspectRatio = .square
        let imported = expectation(description: "import")
        let graded = expectation(description: "regrade")
        let restored = expectation(description: "restore natural")
        var received: [String] = []
        let observer = camera.$album.compactMap { $0.first?.filterId }.sink { film in
            received.append(film)
            switch received.count {
            case 1: imported.fulfill()
            case 2: graded.fulfill()
            case 3: restored.fulfill()
            default: break
            }
        }
        defer { observer.cancel() }
        camera.processImportedImage(original)
        await fulfillment(of: [imported], timeout: 12)
        let item = try XCTUnwrap(camera.album.first)
        XCTAssertTrue(item.isImported)
        XCTAssertEqual(item.score, 0)
        XCTAssertEqual(item.originalImage.size, original.size)
        XCTAssertFalse(camera.isSaving)
        camera.regradePhoto(id: item.id, newFilterId: "ilford_hp5")
        // The first Core Image render on a shared simulator can include
        // shader compilation. Still require the exact three notifications.
        await fulfillment(of: [graded], timeout: 60)
        XCTAssertTrue(camera.album.first?.originalImage === item.originalImage)
        camera.regradePhoto(id: item.id, newFilterId: "natural")
        await fulfillment(of: [restored], timeout: 12)
        XCTAssertEqual(received, ["natural", "ilford_hp5", "natural"])
        XCTAssertTrue(camera.album.first?.finalImage === item.originalImage)
        XCTAssertEqual(camera.album.count, 1)
        XCTAssertFalse(camera.isSaving)
    }

    @MainActor
    func testBlankFrameDoesNotLockOrInventSubject() async {
        let analyzer = VisionAnalyzer()
        let finished = expectation(description: "blank frame")
        analyzer.startMotionUpdates()
        defer { analyzer.stopMotionUpdates() }
        let frame = CIImage(color: .black).cropped(to: CGRect(x: 0, y: 0, width: 160, height: 200))
        analyzer.analyzeIfReady(ciImage: frame, photographerId: "mina") { result in
            XCTAssertFalse(result.hasSubject)
            XCTAssertFalse(result.locked)
            XCTAssertEqual(result.score, 0)
            finished.fulfill()
        }
        await fulfillment(of: [finished], timeout: 60)
    }

    func testRealVisionOnReadableCard() async throws {
        let report = try await OnDevicePhotoAnalyzer.analyze(sample())
        XCTAssertNotNil(report.tags, "The classifier failed to run")
        XCTAssertTrue(report.text?.contains("2026") == true, "OCR failed to read the printed year")
        if #available(iOS 18, *) {
            guard case .score(let points) = report.aesthetics else {
                XCTFail("The Vision aesthetics model did not return a score on this runtime")
                return
            }
            XCTAssertTrue((0...100).contains(points))
        } else {
            XCTAssertEqual(report.aesthetics, .needsIOS18)
        }
    }

    func testUnusableImageAndCancellation() async {
        do {
            _ = try await OnDevicePhotoAnalyzer.analyze(UIImage())
            XCTFail("Empty input should not produce results")
        } catch OnDevicePhotoAnalyzer.Failure.unreadableImage {
            // Expected.
        } catch { XCTFail("Unexpected input error: \(error)") }
        let image = sample()
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await OnDevicePhotoAnalyzer.analyze(image)
        }
        do {
            _ = try await task.value
            XCTFail("Cancelled analysis must not publish a report")
        } catch is CancellationError {
            // Expected.
        } catch { XCTFail("Unexpected cancellation error: \(error)") }
    }
}
