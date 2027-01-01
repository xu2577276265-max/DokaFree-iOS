import Foundation
import XCTest
@testable import DokaFree

final class PortraitCropTests: XCTestCase {
    let square = CGSize(width: 512, height: 512)

    private func face(_ rect: CGRect) -> PortraitFace {
        PortraitFace(box: rect, eyes: NormalizedPoint(x: Double(rect.midX), y: Double(rect.minY + rect.height * 0.4)))
    }

    func testHeadshotAndSquareComeFromOriginalPixels() {
        let subject = face(CGRect(x: 0.34, y: 0.13, width: 0.19, height: 0.21))
        let options = PortraitCrop.proposals(size: square, faces: [subject], body: nil)
        XCTAssertEqual(options.map(\.shape), [.vertical, .square])
        for item in options {
            let r = item.pixels
            XCTAssertTrue(CGRect(origin: .zero, size: square).contains(r))
            XCTAssertEqual(r.integral, r)
            XCTAssertEqual(r.minY, 0)
            XCTAssertTrue(r.contains(CGPoint(x: 222, y: 120)))
            XCTAssertEqual(r.width / r.height, item.shape == .vertical ? 0.75 : 1)
        }
    }

    func testGroupAndFeetHavePriorityOverDesiredRatio() throws {
        let first = face(CGRect(x: 0.05, y: 0.2, width: 0.12, height: 0.17))
        let second = face(CGRect(x: 0.80, y: 0.19, width: 0.14, height: 0.19))
        XCTAssertTrue(PortraitCrop.proposals(size: square, faces: [first, second], body: nil).isEmpty)
        let body = PortraitBody(box: CGRect(x: 0.41, y: 0.12, width: 0.19, height: 0.78), hasBothAnkles: true)
        let full = face(CGRect(x: 0.44, y: 0.12, width: 0.08, height: 0.10))
        let proposals = PortraitCrop.proposals(size: square, faces: [full], body: body)
        let vertical = try XCTUnwrap(proposals.first { $0.shape == .vertical })
        XCTAssertGreaterThanOrEqual(vertical.pixels.maxY, 0.95 * square.height)
        XCTAssertLessThanOrEqual(vertical.pixels.minY, 0.06 * square.height)
    }

    func testEveryProposalRespectsBoundsAndKnownFaces() {
        var checked = 0
        for size in [CGSize(width: 3024, height: 4032), CGSize(width: 4032, height: 3024), square] {
            XCTAssertTrue(PortraitCrop.proposals(size: size, faces: [], body: nil).isEmpty)
            for x in stride(from: 0, through: 80, by: 4) {
                for y in stride(from: 1, through: 71, by: 5) {
                    let r = CGRect(x: CGFloat(x) / 100, y: CGFloat(y) / 100, width: 0.18, height: 0.24)
                    let expected = CGRect(x: r.minX * size.width, y: r.minY * size.height,
                                          width: r.width * size.width, height: r.height * size.height)
                    for item in PortraitCrop.proposals(size: size, faces: [face(r)], body: nil) {
                        XCTAssertTrue(CGRect(origin: .zero, size: size).contains(item.pixels))
                        XCTAssertTrue(item.pixels.contains(expected))
                        checked += 1
                    }
                }
            }
        }
        XCTAssertGreaterThan(checked, 300)
        print("Verified portrait crop rectangles", checked)
    }
}
