import XCTest
import UIKit
import SwiftUI
import CoreImage
@testable import DokaFree

/// These attachments are native rendering comparisons, not camera screenshots.
final class FilmContactSheetTests: XCTestCase {
    private struct Print {
        let title: String
        let image: UIImage
    }

    @MainActor
    private func coffee() throws -> UIImage {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "coffee", withExtension: "png"))
        return try XCTUnwrap(UIImage(contentsOfFile: url.path))
    }

    @MainActor
    private func render(_ image: UIImage, film: FilmPreset, camera: CameraManager,
                        autoRetouch: Bool) throws -> UIImage {
        #if DOKA_ORIGINAL
        // The upstream camera's import method writes to Photos. Provide the
        // same unfiltered album input directly and exercise its real regrade.
        camera.autoRetouch = autoRetouch
        camera.enableWatermark = false
        let item = CapturedPhoto(id: UUID().uuidString, createdAt: Date(), originalImage: image,
                                 finalImage: image, filterId: "", photographerId: camera.selectedPhotographerId,
                                 sceneLabel: "", score: 0)
        camera.album = [item]
        camera.regradePhoto(id: item.id, newFilterId: film.id)
        let output = try XCTUnwrap(camera.album.first)
        XCTAssertEqual(output.filterId, film.id)
        XCTAssertTrue(output.originalImage === image)
        return output.finalImage
        #else
        return try XCTUnwrap(camera.pipeline.grade(image, filterId: film.id,
            photographerId: camera.selectedPhotographerId, exposureEV: 0, autoRetouch: autoRetouch))
        #endif
    }

    @MainActor
    private func attach(_ prints: [Print], columns: Int, name: String, caption: String) throws {
        let width: CGFloat = 432
        let height: CGFloat = 288
        let padding: CGFloat = 24
        let rowHeight = height + 78
        let rows = (prints.count + columns - 1) / columns
        let size = CGSize(width: padding + CGFloat(columns) * (width + padding),
                          height: 94 + CGFloat(rows) * rowHeight)
        let format = UIGraphicsImageRendererFormat()
        format.opaque = true
        format.scale = 1
        let sheet = UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor(white: 0.06, alpha: 1).setFill()
            context.fill(CGRect(origin: .zero, size: size))
            (caption as NSString).draw(at: CGPoint(x: padding, y: 27), withAttributes: [
                .font: UIFont.systemFont(ofSize: 30, weight: .semibold),
                .foregroundColor: UIColor.white
            ])
            for (i, print) in prints.enumerated() {
                let x = padding + CGFloat(i % columns) * (width + padding)
                let y = 94 + CGFloat(i / columns) * rowHeight
                print.image.draw(in: CGRect(x: x, y: y, width: width, height: height))
                (print.title as NSString).draw(at: CGPoint(x: x, y: y + height + 12), withAttributes: [
                    .font: UIFont.systemFont(ofSize: 24, weight: .medium),
                    .foregroundColor: UIColor(white: 0.93, alpha: 1)
                ])
            }
        }
        let item = XCTAttachment(data: try XCTUnwrap(sheet.pngData()), uniformTypeIdentifier: "public.png")
        item.name = name
        item.lifetime = .keepAlways
        add(item)
    }

    @MainActor
    func testNineFilmPrints() throws {
        let image = try coffee()
        let camera = CameraManager()
        let prints = try FilmPreset.all.map { film -> Print in
            let result = try render(image, film: film, camera: camera, autoRetouch: false)
            return Print(title: film.name, image: result)
        }
        XCTAssertEqual(prints.count, 9)
        XCTAssertEqual(Set(prints.compactMap { $0.image.pngData() }).count, 9)
        #if !DOKA_ORIGINAL
        XCTAssertTrue(prints.last?.image === image)
        #endif
        try attach(prints, columns: 3, name: "05-film-prints", caption: "九档胶片  /  同一原片，关闭自动精修")
    }

    @MainActor
    func testPhotographerPrintsAndCompositionOverlay() async throws {
        let image = try coffee()
        let camera = CameraManager()
        let ci = CIImage(cgImage: try XCTUnwrap(image.cgImage))
        var prints = [Print]()
        var compositions = [Print]()
        for photographer in AIPhotographer.all {
            camera.selectPhotographer(photographer.id)
            XCTAssertEqual(camera.selectedPhotographerId, photographer.id)
            XCTAssertEqual(camera.selectedFilterId, photographer.defaultFilterId)
            let film = FilmPreset.byId(camera.selectedFilterId)
            let result = try render(image, film: film, camera: camera, autoRetouch: true)
            let label = "\(photographer.name)  ·  \(film.name)"
            prints.append(Print(title: label, image: result))

            let analyzer = VisionAnalyzer()
            let rendered = expectation(description: photographer.name)
            analyzer.startMotionUpdates()
            var state = CompositionState.initial
            analyzer.analyzeIfReady(ciImage: ci, photographerId: photographer.id) { measurement in
                state = measurement
                rendered.fulfill()
            }
            await fulfillment(of: [rendered], timeout: 15)
            analyzer.stopMotionUpdates()
            #if DOKA_ORIGINAL
            let cue = "原版构图 \(state.score)"
            #else
            if !state.hasSubject { XCTAssertFalse(state.locked) }
            let cue = state.hasSubject ? "构图 \(state.score)" : "寻找主体"
            #endif
            let overlay = Image(uiImage: result)
                .resizable()
                .frame(width: 432, height: 288)
                .overlay(AROverlayView(state: state, showGrid: true, showAR: true))
            let renderer = ImageRenderer(content: overlay)
            let output = try XCTUnwrap(renderer.uiImage)
            compositions.append(Print(title: "\(photographer.name)  ·  \(cue)", image: output))
        }
        XCTAssertEqual(prints.count, 4)
        try attach(prints, columns: 2, name: "06-photographers", caption: "四位摄影师  /  默认胶片与自动精修")
        try attach(compositions, columns: 2, name: "07-composition", caption: "构图引导  /  本机 Vision 静态样片测试")
    }
}
