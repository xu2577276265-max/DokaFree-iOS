import XCTest
@testable import DokaFree

final class PhotoInsightsTests: XCTestCase {
    func testVisionScoreUsesWholeRangeAndHandlesMissingData() {
        XCTAssertEqual(PhotoInsights.Aesthetics.fromVision(-1), .score(0))
        XCTAssertEqual(PhotoInsights.Aesthetics.fromVision(0), .score(50))
        XCTAssertEqual(PhotoInsights.Aesthetics.fromVision(0.75), .score(88))
        XCTAssertEqual(PhotoInsights.Aesthetics.fromVision(1), .score(100))
        XCTAssertEqual(PhotoInsights.Aesthetics.fromVision(1.02), .score(100))
        XCTAssertEqual(PhotoInsights.Aesthetics.fromVision(-1.02), .score(0))
        XCTAssertEqual(PhotoInsights.Aesthetics.fromVision(nil), .unavailable)
        XCTAssertEqual(PhotoInsights.Aesthetics.fromVision(.nan), .unavailable)
    }

    func testForegroundPortraitWinsOverContextButNotDistantPasserby() {
        let labels = [PhotoLabel("mountain_range", confidence: 0.95),
                      PhotoLabel("person", confidence: 0.6)]
        XCTAssertEqual(scene(labels, face: 0.04), .portrait)
        XCTAssertEqual(scene(labels, face: 0.001), .landscape)
        XCTAssertEqual(scene([], face: 0.04), .portrait)
    }

    func testSubjectAndNightCues() {
        XCTAssertEqual(scene([PhotoLabel("Ice_Cream", confidence: 0.86)]), .food)
        XCTAssertEqual(scene([PhotoLabel("coffee_cup", confidence: 0.85)]), .food)
        XCTAssertEqual(scene([PhotoLabel("cup", confidence: 0.95)]), .unknown)
        XCTAssertEqual(scene([PhotoLabel("beach", confidence: 0.84)]), .landscape)
        XCTAssertEqual(scene([PhotoLabel("night-sky", confidence: 0.74)]), .night)
        let skyline = [PhotoLabel("cityscape", confidence: 0.75)]
        XCTAssertEqual(scene(skyline, brightness: 0.1), .night)
        XCTAssertEqual(scene(skyline, brightness: 0.55), .landscape)
        XCTAssertEqual(scene([PhotoLabel("night", confidence: 0.86)], face: 0.08), .portrait)
    }

    func testNoFalseSceneFromDarknessSubstringOrWeakEvidence() {
        XCTAssertEqual(scene([], brightness: 0), .unknown)
        XCTAssertEqual(scene([PhotoLabel("keyboard", confidence: 0.99)]), .unknown)
        XCTAssertEqual(scene([PhotoLabel("seafood", confidence: 0.1)]), .unknown)
        XCTAssertEqual(scene([PhotoLabel("night", confidence: .nan)]), .unknown)
    }

    func testPlaceSettingNeedsIndependentEvidenceAndNightNeedsCompatibleLight() {
        let cup = PhotoLabel("cup", confidence: 0.92)
        let table = PhotoLabel("tableware", confidence: 0.95)
        let spoon = PhotoLabel("spoon", confidence: 0.89)
        XCTAssertEqual(scene([cup, table]), .unknown)
        XCTAssertEqual(scene([cup, table, spoon]), .food)
        XCTAssertEqual(scene([cup, table, spoon], face: 0.04), .portrait)
        let sky = [PhotoLabel("night_sky", confidence: 0.7), PhotoLabel("sky", confidence: 0.95)]
        XCTAssertEqual(scene(sky, brightness: 0.72), .landscape)
        XCTAssertEqual(scene(sky, brightness: 0.13), .night)
        let city = [PhotoLabel("cityscape", confidence: 0.9), PhotoLabel("outdoor", confidence: 0.94)]
        XCTAssertEqual(scene(city, brightness: 0.29), .night)
        XCTAssertEqual(scene(city, brightness: 0.58), .landscape)
    }

    func testTagsAreRankedTranslatedUniqueAndBounded() {
        let labels = [PhotoLabel("ocean", confidence: 0.7), PhotoLabel("sky", confidence: 0.9),
                      PhotoLabel("sea", confidence: 0.64), PhotoLabel("dog", confidence: 0.01),
                      PhotoLabel("fishing_boat", confidence: 0.45)]
        XCTAssertEqual(PhotoSceneClassifier.tags(for: labels), ["天空", "海", "Fishing Boat"])
        let many = (1...20).map { PhotoLabel("item_\($0)", confidence: 0.7) }
        XCTAssertEqual(PhotoSceneClassifier.tags(for: many).count, 6)
    }

    func testControlNeedsSameLabelsConfidencesAndScore() {
        let labels = ["flower", "petal", "leaf", "grass", "garden"].map {
            PhotoLabel($0, confidence: 0.4)
        }
        XCTAssertTrue(VisionSelfCheck.needsControl(labels))
        XCTAssertFalse(VisionSelfCheck.needsControl([]))
        XCTAssertFalse(VisionSelfCheck.needsControl([PhotoLabel("person", confidence: 0.91)] + labels))
        func repeats(_ alternative: [PhotoLabel], _ score: PhotoInsights.Aesthetics) -> Bool {
            VisionSelfCheck.repeatsControl(labels, .score(62), control: alternative, controlScore: score)
        }
        XCTAssertTrue(repeats(labels, .score(62)))
        let drift = labels.reversed().map { PhotoLabel($0.name, confidence: $0.confidence + 0.0045) }
        XCTAssertTrue(repeats(drift, .score(62)))
        XCTAssertFalse(repeats(labels, .score(63)))
        XCTAssertFalse(repeats(labels, .unavailable))
        XCTAssertFalse(repeats([], .score(62)))
        var different = labels
        different[4] = PhotoLabel("garden", confidence: 0.39)
        XCTAssertFalse(repeats(different, .score(62)))
        different[4] = PhotoLabel("tree", confidence: 0.4)
        XCTAssertFalse(repeats(different, .score(62)))
    }

    func testDimDetailRequiresSeparatePointsOfLight() {
        let side = ImageFeatures.side
        let dark = [UInt8](arrayLiteral: 22, 29, 41, 255)
        let light: [UInt8] = [177, 160, 157, 255]
        var night: [UInt8] = [], flat: [UInt8] = []
        for n in 0..<(side * side) {
            let x = n % side, y = n / side
            night += x % 6 < 2 && y % 6 < 2 ? light : dark
            flat += y < 10 ? light : dark
        }
        XCTAssertEqual(ImageFeatures.estimate(rgba: night, faceArea: 0, text: nil)?.scene, .night)
        XCTAssertEqual(ImageFeatures.estimate(rgba: flat, faceArea: 0, text: nil)?.scene, .unknown)
    }

    func testFeatureEstimateRejectsBlackFrameWarmTableAndEmptyRim() throws {
        let side = ImageFeatures.side
        XCTAssertNil(ImageFeatures.estimate(rgba: [0, 0], faceArea: 0, text: nil))
        let dark = [UInt8](repeating: 0, count: 4 * side * side)
        let blank = try XCTUnwrap(ImageFeatures.estimate(rgba: dark, faceArea: 0, text: nil))
        XCTAssertEqual(blank.scene, .unknown)
        XCTAssertTrue(blank.usesImageFeatures)
        XCTAssertEqual(blank.aesthetics, .score(0))
        var table: [UInt8] = [], empty: [UInt8] = [], meal: [UInt8] = []
        for i in 0..<(side * side) {
            let x = i % side - side / 2, y = i / side - side / 2
            let d = x * x + y * y
            let wood: [UInt8] = (x + y) % 7 == 0 ? [220, 135, 60, 255] : [130, 73, 26, 255]
            let white: [UInt8] = [246, 245, 225, 255]
            table += wood
            empty += d < 900 ? white : wood
            meal += (400..<900).contains(d) ? white : wood
        }
        for pixels in [table, empty] {
            XCTAssertEqual(ImageFeatures.estimate(rgba: pixels, faceArea: 0, text: nil)?.scene, .unknown)
        }
        let plate = try XCTUnwrap(ImageFeatures.estimate(rgba: meal, faceArea: 0, text: "MENU"))
        XCTAssertTrue(plate.usesImageFeatures)
        XCTAssertEqual(plate.scene, .food)
        XCTAssertEqual(plate.text, "MENU")
        XCTAssertEqual(ImageFeatures.estimate(rgba: meal, faceArea: 0.05, text: nil)?.scene, .portrait)
    }

    private func scene(_ labels: [PhotoLabel], face: Double = 0,
                       brightness: Double? = nil) -> PhotoScene {
        PhotoSceneClassifier.classify(labels, largestFaceArea: face, brightness: brightness)
    }
}
