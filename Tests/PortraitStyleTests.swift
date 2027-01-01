import Foundation
import XCTest
@testable import DokaFree

final class PortraitStyleTests: XCTestCase {
    func testAllCubesHaveDistinctColoursAndFiniteRGB() throws {
        XCTAssertEqual(PortraitStyle.allCases.count, 6)
        XCTAssertNil(PortraitStyle.classic.cube)
        var tables = Set<Data>()
        let n = PortraitStyle.dimension
        for style in PortraitStyle.allCases where style != .classic {
            let data = try XCTUnwrap(style.cube)
            XCTAssertEqual(data.count, 4 * n * n * n * MemoryLayout<Float>.size)
            XCTAssertTrue(tables.insert(data).inserted)
            let values: [Float] = data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
            XCTAssertTrue(values.allSatisfy { $0.isFinite && (0...1).contains($0) })
            XCTAssertTrue(stride(from: 3, to: values.count, by: 4).allSatisfy { values[$0] == 1 })
            // Red changes fastest in the Core Image colour cube layout.
            let red = style.color(1, 0, 0)
            XCTAssertEqual(Double(values[4 * (n - 1)]), red.x, accuracy: 0.00001)
        }
    }

    func testNoColorLookLeaksIntoNaturalOrBlackAndWhite() {
        for style in PortraitStyle.allCases {
            let look = PortraitFinish(style: style, strength: 0.6)
            XCTAssertEqual(look.applicable(to: "natural"), .classic)
            XCTAssertEqual(look.applicable(to: "ilford_hp5"), .classic)
            XCTAssertEqual(look.applicable(to: "doka_portrait"), look)
        }
        XCTAssertEqual(PortraitFinish(style: .flash, strength: .nan).amount, 0)
        XCTAssertEqual(PortraitFinish(style: .flash, strength: -1).amount, 0)
        XCTAssertEqual(PortraitFinish(style: .flash, strength: 2).amount, 1)
    }

    func testExpectedWarmCoolAndHighlightRelationships() {
        let cream = PortraitStyle.cream.color(0.35, 0.35, 0.35)
        let gold = PortraitStyle.sunset.color(0.52, 0.52, 0.52)
        let blue = PortraitStyle.night.color(0.24, 0.24, 0.24)
        XCTAssertGreaterThan(cream.y, 0.42)
        XCTAssertGreaterThan(gold.x - gold.z, 0.16)
        XCTAssertGreaterThan(blue.z - blue.x, 0.11)
        for style in PortraitStyle.allCases {
            let neutral = style.color(0.6, 0.6, 0.6)
            let white = style.color(1, 1, 1)
            XCTAssertGreaterThan(white.y, 0.9)
            XCTAssertGreaterThan(white.x, neutral.x)
            XCTAssertGreaterThan(white.z, neutral.z)
        }
    }
}
