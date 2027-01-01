import Foundation
import XCTest
@testable import DokaFree

final class PortraitGuideTests: XCTestCase {
    func testPinFollowsSelectedPersonDespiteOrderAndSize() throws {
        let a = face(0.33, 0.27, height: 0.17).box
        let b = face(0.68, 0.30, height: 0.29).box
        let hit = try XCTUnwrap(PortraitPin.touched(CGPoint(x: 0.34, y: 0.28), in: [b, a]))
        XCTAssertEqual(hit, a)
        XCTAssertNil(PortraitPin.touched(CGPoint(x: 0.02, y: 0.8), in: [a, b]))
        var pin = PortraitPin(box: hit)
        XCTAssertEqual(pin.match([b, a]), 1)
        XCTAssertEqual(pin.match([a.offsetBy(dx: 0.03, dy: 0), b]), 0)
        XCTAssertNil(pin.match([b]))
        XCTAssertEqual(pin.match([b, a.offsetBy(dx: 0.055, dy: 0.02)]), 1)
        XCTAssertFalse(pin.lost)
    }

    func testPinSuspendsOnAmbiguityAndNeverReassignsAfterLoss() {
        let a = face().box
        var pin = PortraitPin(box: a)
        XCTAssertNil(pin.match([a.offsetBy(dx: -0.025, dy: 0), a.offsetBy(dx: 0.025, dy: 0)]))
        XCTAssertFalse(pin.lost)
        for _ in 0..<4 { XCTAssertNil(pin.match([])) }
        XCTAssertTrue(pin.lost)
        XCTAssertNil(pin.match([a]))
    }

    func testPinReprojectsAroundOpticalCenterAndRefusesAnUnsafeZoom() throws {
        let pin = PortraitPin(box: face(0.54, 0.46, height: 0.14).box)
        let projected = try XCTUnwrap(pin.projected(from: 1, to: 2))
        XCTAssertEqual(projected.midX, 0.58, accuracy: 0.001)
        XCTAssertEqual(projected.height, 0.28, accuracy: 0.001)
        XCTAssertNil(PortraitPin(box: face(0.2).box).projected(from: 1, to: 2))
        XCTAssertNil(pin.projected(from: 0, to: 2))
    }

    func testThirdsDoNotOverrideGroupProtection() {
        func target(_ placement: PortraitPlacement, _ faces: [PortraitFace]) -> Double {
            PortraitGuide.evaluate(faces: faces, body: nil, framing: .half,
                                   tiltDeg: 0, placement: placement).target.x
        }
        XCTAssertEqual(target(.left, [face()]), 1.0/3, accuracy: 0.001)
        XCTAssertEqual(target(.right, [face()]), 2.0/3, accuracy: 0.001)
        XCTAssertEqual(target(.center, [face(0.28)]), 0.5)
        XCTAssertEqual(target(.left, [face(0.32), face(0.72)]), 0.5)
    }

    func testSilhouetteCanGuideDistanceButNeverCertifiesAnkles() throws {
        let person = face(0.5, 0.22, height: 0.09)
        let box = CGRect(x: 0.34, y: 0.15, width: 0.32, height: 0.7)
        let body = try XCTUnwrap(PortraitBody.silhouette(box, face: person.box))
        let guidance = guide([person], .full, body: body)
        XCTAssertTrue(guidance.portraitSilhouette)
        XCTAssertTrue(guidance.cue.contains("鞋尖"))
        XCTAssertFalse(guidance.portraitFeetVisible)
        XCTAssertFalse(guidance.locked)
        XCTAssertNil(PortraitBody.silhouette(box, face: face().box))
        XCTAssertNil(PortraitBody.silhouette(box, face: face(0.2, 0.22, height: 0.09).box))
        XCTAssertNil(PortraitBody.silhouette(box.offsetBy(dx: 0, dy: 0.15), face: person.box))
    }
    func testAutoZoomWaitsForStableSinglePersonAndReservesHeadroom() {
        let steps = [0.5, 1, 1.5, 2, 2.5, 3]
        var plan = PortraitZoom()
        let centered = guide([face(0.5, 0.44, height: 0.12)])
        for time in [0.0, 0.17, 0.34] {
            XCTAssertNil(plan.next(centered, framing: .half, current: 1, steps: steps, at: time))
        }
        XCTAssertEqual(plan.next(centered, framing: .half, current: 1, steps: steps, at: 0.51), 2)
        for state in [guide([]), guide([face(0.5, 0.1, height: 0.12)]),
                      guide([face(0.4, 0.44, height: 0.12), face(0.6, 0.44, height: 0.12)]),
                      guide([face()])] {
            for time in [1.0, 1.2, 1.5, 2.0] {
                XCTAssertNil(plan.next(state, framing: .half, current: 1, steps: steps, at: time))
            }
        }
    }

    func testFullLengthZoomBacksOffAndNeverInventsAMissingLens() {
        let cropped = guide([face()], .full)
        var plan = PortraitZoom()
        for time in [0.0, 0.3, 0.6] {
            XCTAssertNil(plan.next(cropped, framing: .full, current: 2, steps: [1, 2], at: time))
        }
        XCTAssertEqual(plan.next(cropped, framing: .full, current: 2, steps: [1, 2], at: 1), 1)
        for time in [2.0, 2.4, 2.8, 3.2] {
            XCTAssertNil(plan.next(cropped, framing: .full, current: 2, steps: [2], at: time))
        }
    }

    func testAutoZoomNeverChangesAGreenCompositionOrFollowsAWalkingSubject() {
        var plan = PortraitZoom()
        // At 2x a 35% face could be reframed at 1.5x, but the camera has
        // already confirmed a good shot. Keep the framing until it changes.
        let ready = guide([face(0.5, 0.28, height: 0.34)])
        XCTAssertTrue(ready.locked)
        let steps = [1.0, 1.5, 2.0, 2.5]
        for time in [0.0, 0.2, 0.5, 0.8] {
            XCTAssertNil(plan.next(ready, framing: .half, current: 2, steps: steps, at: time))
        }
        for i in 0...5 {
            let moving = guide([face(0.34 + Double(i) * 0.065, 0.44, height: 0.12)])
            XCTAssertNil(plan.next(moving, framing: .half, current: 1, steps: steps, at: 1 + Double(i) * 0.2))
        }
    }

    func testVoiceWaitsAndPitchGuidanceDoesNotLock() {
        var voice = PortraitVoice()
        let high = PortraitGuide.evaluate(faces: [face()], body: nil, framing: .half,
                                          tiltDeg: 0, elevationDeg: -26)
        XCTAssertFalse(high.locked)
        XCTAssertTrue(high.cue.contains("放低"))
        XCTAssertNil(voice.prompt(high, at: 0))
        XCTAssertEqual(voice.prompt(high, at: 0.8), high.cue)
        XCTAssertNil(voice.prompt(high, at: 6))
        let ready = guide([face()])
        XCTAssertEqual(voice.prompt(ready, at: 7), ready.cue)
        XCTAssertNil(voice.prompt(ready, at: 22))
        XCTAssertNil(voice.prompt(guide([]), at: 23))
    }
    private func face(_ x: Double = 0.50, _ y: Double = 0.28, height: Double = 0.24) -> PortraitFace {
        let width = height * 0.85
        let box = CGRect(x: CGFloat(x - width / 2), y: CGFloat(y - height * 0.4),
                         width: CGFloat(width), height: CGFloat(height))
        return PortraitFace(box: box, eyes: NormalizedPoint(x: x, y: y))
    }

    private func guide(_ faces: [PortraitFace], _ mode: PortraitFraming = .half,
                       body: PortraitBody? = nil, tilt: Double = 0) -> CompositionState {
        PortraitGuide.evaluate(faces: faces, body: body, framing: mode, tiltDeg: tilt)
    }

    func testNoEvidenceCannotLock() {
        let invalid = [
            PortraitFace(box: .null, eyes: nil),
            PortraitFace(box: CGRect(x: CGFloat.nan, y: 0, width: 0.2, height: 0.2), eyes: nil),
            PortraitFace(box: CGRect(x: 0.40, y: 0.20, width: 0.01, height: 0.01), eyes: nil),
            PortraitFace(box: CGRect(x: -2, y: 0.20, width: 0.20, height: 0.20), eyes: nil)
        ]
        for mode in PortraitFraming.allCases {
            for faces in [[PortraitFace](), invalid] {
                let state = guide(faces, mode)
                XCTAssertFalse(state.hasSubject)
                XCTAssertFalse(state.locked)
                XCTAssertFalse(state.portraitTracksEyes)
                XCTAssertEqual(state.portraitFaceCount, 0)
                XCTAssertNil(state.portraitBox)
                XCTAssertEqual(state.score, 0)
            }
        }
        let pose = PortraitBody(box: CGRect(x: 0.3, y: 0.1, width: 0.4, height: 0.8), hasBothAnkles: true)
        XCTAssertFalse(guide([], .closeUp, body: pose).hasSubject)
        XCTAssertFalse(guide([], .half, body: pose).hasSubject)
    }

    func testSinglePortraitUsesRealEyesAndOffersTheRomyPreset() {
        let subject = face()
        let state = guide([subject])
        XCTAssertEqual(state.scene, .portrait)
        XCTAssertEqual(state.portraitFaceCount, 1)
        XCTAssertTrue(state.portraitTracksEyes)
        XCTAssertEqual(state.subject, subject.eyes)
        XCTAssertEqual(state.portraitBox, subject.box)
        XCTAssertTrue(state.locked)
        XCTAssertEqual(state.score, 100)
        XCTAssertEqual(state.recommendedFilterId, AIPhotographer.byId("romy").defaultFilterId)
    }

    func testMissingOrInvalidEyesUseVisibleFaceCenter() {
        let box = face().box
        let badEyes: [NormalizedPoint?] = [nil, NormalizedPoint(x: .nan, y: 0.3),
                                           NormalizedPoint(x: 0.8, y: 0.3)]
        for eyes in badEyes {
            let state = guide([PortraitFace(box: box, eyes: eyes)])
            XCTAssertTrue(state.hasSubject)
            XCTAssertFalse(state.portraitTracksEyes)
            XCTAssertEqual(state.subject.x, Double(box.midX), accuracy: 0.0001)
            XCTAssertEqual(state.subject.y, Double(box.midY), accuracy: 0.0001)
            XCTAssertFalse(state.cue.contains("双眼"))
        }
    }

    func testFramingChoicesChangeDistanceGuidance() {
        let close = face(0.5, 0.35, height: 0.44)
        XCTAssertTrue(guide([close], .closeUp).locked)
        XCTAssertTrue(guide([close], .half).cue.contains("拉远"))
        XCTAssertTrue(guide([face()], .closeUp).cue.contains("拉近"))
        XCTAssertTrue(guide([face(height: 0.10)], .half).cue.contains("拉近"))
        XCTAssertFalse(guide([face()], .full).locked)
    }

    func testHeadroomEdgeAndTiltOverrideAnOtherwiseGoodComposition() {
        let high = guide([face(0.5, 0.13)])
        XCTAssertFalse(high.locked)
        XCTAssertTrue(high.cue.contains("头顶"))
        let edge = guide([face(0.08)])
        XCTAssertFalse(edge.locked)
        XCTAssertTrue(edge.cue.contains("靠边"))
        for angle in [3.0, -3.0, Double.nan, Double.infinity] {
            let state = guide([face()], tilt: angle)
            XCTAssertFalse(state.locked)
            XCTAssertFalse(state.levelOk)
            XCTAssertTrue(state.tiltDeg.isFinite)
            XCTAssertLessThan(state.score, 84)
        }
    }

    func testThirdsAndPreviewDirectionsAreSymmetric() {
        XCTAssertTrue(guide([face(1.0 / 3)]).locked)
        XCTAssertTrue(guide([face(2.0 / 3)]).locked)
        let left = guide([face(0.22)])
        let right = guide([face(0.78)])
        XCTAssertTrue(left.cue.contains("右"))
        XCTAssertTrue(right.cue.contains("左"))
        XCTAssertEqual(left.target.x, 1 - right.target.x, accuracy: 0.0001)
        XCTAssertEqual(left.score, right.score)
        let a = guide([face(0.419)])
        let b = guide([face(0.421)])
        XCTAssertLessThan(abs(a.target.x - b.target.x), 0.01)
    }

    func testGroupTracksAllForegroundFacesAndIgnoresSmallPassersby() {
        let a = face(0.28, 0.31, height: 0.20)
        let b = face(0.72, 0.31, height: 0.20)
        let background = face(0.95, 0.35, height: 0.06)
        let group = guide([background, a, b])
        XCTAssertEqual(group.portraitFaceCount, 2)
        XCTAssertEqual(group.portraitBox, a.box.union(b.box))
        XCTAssertFalse(group.portraitTracksEyes)
        XCTAssertTrue(group.locked)
        XCTAssertEqual(group.target.x, 0.50)
        XCTAssertEqual(group, guide([b, a]))
        XCTAssertFalse(guide([a, face(0.93, 0.31, height: 0.20)]).locked)
    }

    func testFullLengthRequiresFeetAndFloorSpace() {
        let good = CGRect(x: 0.36, y: 0.15, width: 0.28, height: 0.73)
        let incomplete = PortraitBody(box: good, hasBothAnkles: false)
        let missing = guide([], .full, body: incomplete)
        XCTAssertTrue(missing.hasSubject)
        XCTAssertFalse(missing.locked)
        XCTAssertTrue(missing.cue.contains("双脚"))
        let low = PortraitBody(box: good.offsetBy(dx: 0, dy: 0.065), hasBothAnkles: true)
        let cropped = guide([], .full, body: low)
        XCTAssertFalse(cropped.locked)
        XCTAssertTrue(cropped.cue.contains("脚下"))
        let complete = PortraitBody(box: good, hasBothAnkles: true)
        let person = guide([face(0.50, 0.17, height: 0.10)], .full, body: complete)
        XCTAssertTrue(person.locked)
        XCTAssertFalse(person.portraitTracksEyes)
        let group = guide([face(0.36, 0.17, height: 0.10), face(0.64, 0.17, height: 0.10)],
                          .full, body: complete)
        XCTAssertFalse(group.locked)
        XCTAssertTrue(group.cue.contains("每个人"))
    }
}
