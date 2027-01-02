import Foundation
import XCTest
@testable import DokaFree

final class PortraitDirectorTests: XCTestCase {
    private let face = CGRect(x: 0.40, y: 0.30, width: 0.20, height: 0.24)
    private var good: CompositionState {
        var s = CompositionState.initial
        s.portraitBox = face
        s.detectedFaces = [face]
        s.hasSubject = true
        s.portraitFaceCount = 1
        s.locked = true
        s.portraitEyesOpen = true
        s.portraitStill = true
        s.portraitClarity = 0.65
        return s
    }
    private func inspect(_ bytes: [UInt8]) -> PortraitReadings {
        bytes.withUnsafeBufferPointer { PortraitReadings.inspect($0, width: 200, height: 200, face: face) }
    }

    func testSeparateBusySideFromFaceAndPole() {
        var pixels = [UInt8](repeating: 154, count: 40000)
        for y in 0..<120 {
            for x in 0..<59 where (x/4).isMultiple(of: 2) { pixels[y*200+x] = 10 }
        }
        let plain = inspect(pixels)
        XCTAssertGreaterThan(plain.left, plain.right + 0.4)
        XCTAssertEqual(plain.clarity, 0)
        XCTAssertFalse(plain.pole)
        for y in 0...47 { for x in 98...102 { pixels[y*200+x] = 4 } }
        XCTAssertTrue(inspect(pixels).pole)
        XCTAssertNil(inspect([]).light)
    }

    func testCompareThreePlansAndRespectUserChoice() {
        var planner = PortraitPlanner()
        let field = PortraitReadings(left: 0.95, right: 0.06)
        func choose(_ field: PortraitReadings, _ placement: PortraitPlacement) -> PortraitPlacement {
            planner.plan(face: face, hints: PoseHints(), field: field, others: [], preference: placement).placement
        }
        XCTAssertEqual(choose(field, .automatic), .left)
        XCTAssertEqual(choose(field, .right), .right)
        let reversed = PortraitReadings(left: 0.03, right: 0.91)
        XCTAssertEqual(choose(reversed, .automatic), .left)
        XCTAssertEqual(choose(reversed, .automatic), .left)
        XCTAssertEqual(choose(reversed, .automatic), .right)
        planner = PortraitPlanner()
        XCTAssertEqual(choose(PortraitReadings(), .automatic), .center)
    }

    func testKeepSpaceForFaceDirectionAndWarnOfBystander() {
        var planner = PortraitPlanner()
        let plan = planner.plan(face: face, hints: PoseHints(facing: 0.4), field: PortraitReadings(),
                                others: [], preference: .automatic)
        XCTAssertEqual(plan.placement, .left)
        XCTAssertTrue(plan.reason.contains("朝向"))
        let other = face.offsetBy(dx: -0.2, dy: 0.01)
        for i in 1...3 {
            let p = planner.plan(face: face, hints: PoseHints(), field: PortraitReadings(),
                                 others: [other], preference: .automatic)
            XCTAssertEqual(p.obstacle.contains("重叠"), i >= 2)
        }
    }

    func testShoulderWristAndAnglePriority() {
        var pose = PoseHints(shoulderSlope: -0.27, wristOnFace: true)
        XCTAssertTrue(pose.suggestion(framing: .half, elevation: -14).contains("手"))
        pose.wristOnFace = false
        XCTAssertTrue(pose.suggestion(framing: .half, elevation: -14).contains("放低"))
        XCTAssertTrue(pose.suggestion(framing: .half, elevation: nil).contains("肩"))
        pose.shoulderSlope = 0
        XCTAssertTrue(pose.suggestion(framing: .full, elevation: 0).contains("双脚"))
    }

    func testEyeTargetFollowsSubjectMotionButRejectsLandmarkJumps() throws {
        var track = PortraitEyeTrack()
        let a = NormalizedPoint(x: 0.50, y: 0.39)
        let first = track.update(PortraitFace(box: face, eyes: a, lids: .open))
        XCTAssertEqual(try XCTUnwrap(first.eyes).x, 0.50, accuracy: 1e-5)
        let mobile = face.offsetBy(dx: 0.026, dy: -0.035)
        let changed = track.update(PortraitFace(box: mobile, eyes: .init(x: 0.54, y: 0.355), lids: .closed))
        let point = try XCTUnwrap(changed.eyes)
        XCTAssertGreaterThan(point.x, 0.526)
        XCTAssertLessThan(point.x, 0.533)
        XCTAssertEqual(point.y, 0.355, accuracy: 1e-5)
        XCTAssertEqual(changed.lids, .closed)
        let jump = track.update(PortraitFace(box: mobile, eyes: .init(x: 0.574, y: 0.36), lids: .open))
        XCTAssertNil(jump.eyes)
        XCTAssertEqual(jump.lids, .unknown)
        let next = track.update(PortraitFace(box: mobile, eyes: .init(x: 0.545, y: 0.36), lids: .open))
        XCTAssertEqual(try XCTUnwrap(next.eyes).x, 0.545, accuracy: 1e-5)
    }

    func testMissingOrImplausibleEyesCannotReuseAnOpenReading() throws {
        var track = PortraitEyeTrack()
        let valid = PortraitFace(box: face, eyes: .init(x: 0.49, y: 0.39), lids: .open)
        let invalid: [NormalizedPoint?] = [nil, .init(x: 0.41, y: 0.31),
                                           .init(x: .nan, y: 0.38), .init(x: 0.54, y: 0.51)]
        for point in invalid {
            XCTAssertEqual(track.update(valid).lids, .open)
            let rejected = track.update(PortraitFace(box: face, eyes: point, lids: .open))
            XCTAssertEqual(rejected.lids, .unknown)
            XCTAssertNil(rejected.eyes)
        }
        _ = track.update(valid)
        let other = track.update(PortraitFace(box: face.offsetBy(dx: 0.35, dy: 0.03),
                                             eyes: .init(x: 0.88, y: 0.42), lids: .unknown))
        XCTAssertEqual(try XCTUnwrap(other.eyes).x, 0.88, accuracy: 1e-5)
        XCTAssertEqual(other.lids, .unknown)
    }

    func testRotationInvariantEyelidsAndAmbiguity() throws {
        func eye(_ height: Double, _ angle: Double) -> [CGPoint] {
            (0..<12).map { i -> CGPoint in
                let phi = Double(i) * .pi / 6
                let x = 0.12 * cos(phi), y = 0.12 * height * sin(phi)
                return CGPoint(x: 0.3 + x * cos(angle) - y * sin(angle),
                               y: 0.5 + x * sin(angle) + y * cos(angle))
            }
        }
        for angle in [0.0, 0.24, -0.8, 1.6] {
            let size = CGSize(width: 100, height: 100)
            let open = try XCTUnwrap(EyeState.aperture(eye(0.31, angle), size: size))
            let closed = try XCTUnwrap(EyeState.aperture(eye(0.08, angle), size: size))
            XCTAssertEqual(EyeState.judge(open, open), .open)
            XCTAssertEqual(EyeState.judge(closed, closed), .closed)
            XCTAssertEqual(EyeState.judge(closed, open), .closed)
        }
        XCTAssertEqual(EyeState.judge(nil, 0.0), .unknown)
        XCTAssertEqual(EyeState.judge(0.18, 0.18), .unknown)
        XCTAssertNil(EyeState.aperture([], size: .zero))
    }

    func testBlinkBlurAndShakeRejectLockWithoutLosingPrimaryCue() {
        for (eyes, clarity, spin, text) in [(EyeState.closed, 0.8, 0.0, "眨眼"), (.open, 0.04, 0, "糊"),
                                             (.open, 0.87, 0.51, "稳住")] {
            var detector = PortraitReadiness()
            for i in 1...2 {
                var state = good
                detector.apply(&state, eyes: eyes, reading: PortraitReadings(clarity: clarity),
                               rotation: spin, validLevel: true, obstructed: false)
                XCTAssertFalse(state.locked)
                if i == 2 { XCTAssertTrue(state.cue.contains(text)) }
                state.cue = "给双脚留白"
                detector.apply(&state, eyes: eyes, reading: PortraitReadings(clarity: clarity),
                               rotation: spin, validLevel: true, obstructed: false)
                XCTAssertEqual(state.cue, "给双脚留白")
            }
        }
    }

    func testOneShotFiresOnceThenCannotRepeat() {
        var engine = PortraitTrigger()
        XCTAssertEqual(engine.update(good, at: 0, fresh: true, focusing: false), .off)
        engine.arm(at: 0)
        let samples = (0...50).map { engine.update(good, at: Double($0) / 5, fresh: true, focusing: false) }
        XCTAssertEqual(samples[0], .countdown(2))
        XCTAssertTrue(samples.contains(.countdown(1)))
        XCTAssertEqual(samples.filter { $0 == .fire }.count, 1)
        XCTAssertFalse(engine.armed)
    }

    func testOneBlinkPreservesPositionButNeverGrantsShutterPermission() {
        for duration in 1...2 {
            var alignment = PortraitStability()
            var checks = PortraitReadiness()
            var trigger = PortraitTrigger()
            trigger.arm(at: 0)
            let quality = PortraitReadings(light: 0.52, clarity: 0.6)
            for i in 0...(duration + 3) {
                var frame = good
                let blink = (1...duration).contains(i)
                checks.apply(&frame, eyes: blink ? .closed : .open, reading: quality,
                             rotation: 0.05, validLevel: true, obstructed: false)
                let time = Double(i) / 5
                let decision = alignment.update(frame, at: time)
                XCTAssertEqual(decision.locked, i >= (duration == 1 ? 2 : 5))
                if blink {
                    XCTAssertFalse(decision.cue.contains("按下"))
                    XCTAssertFalse(decision.portraitEyesOpen)
                    XCTAssertFalse(decision.captureWarning.isEmpty)
                }
                XCTAssertNotEqual(trigger.update(decision, at: time, fresh: true, focusing: false), .fire)
            }
        }
    }

    func testTriggerRejectsEveryUnsafeConditionAndLongFrameGaps() {
        for i in 0...18 {
            var trigger = PortraitTrigger()
            trigger.arm(at: 0)
            var state = good
            switch i {
            case 0: state.hasSubject = false
            case 1: state.locked = false
            case 2: state.portraitStill = false
            case 3: state.portraitFaceCount = 2
            case 4: state.pinLost = true
            case 5: state.portraitEyesOpen = false
            case 6: state.portraitClarity = nil
            case 7: state.subjectClutter = true
            case 8: state.captureWarning = "眨眼"
            case 9: state.portraitSilhouette = true
            case 10: state.levelOk = false
            case 11: state.portraitBox = nil
            case 15: state.detectedFaces = []
            case 16: state.detectedFaces = [.null]
            case 17: state.portraitClarity = .infinity
            case 18: state.portraitClarity = .nan
            default: break
            }
            for j in 0..<120 {
                let step = trigger.update(state, at: Double(j) * (i == 12 ? 0.7 : 0.2),
                                          fresh: i != 13, focusing: i == 14)
                XCTAssertNotEqual(step, .fire, "Unsafe case \(i)")
            }
            XCTAssertFalse(trigger.armed)
        }
    }

    func testTriggerResetsOnMotionAndDisarmsAfterLoss() {
        var t = PortraitTrigger()
        t.arm(at: 0)
        for i in 0..<30 {
            var s = good
            s.portraitBox = face.offsetBy(dx: i.isMultiple(of: 2) ? 0.05 : 0, dy: 0)
            XCTAssertNotEqual(t.update(s, at: Double(i)*0.2, fresh: true, focusing: false), .fire)
        }
        XCTAssertEqual(t.update(.initial, at: 6, fresh: true, focusing: false), .expired)
        XCTAssertEqual(t.update(good, at: 6.2, fresh: true, focusing: false), .off)
    }

    func testTriggerCannotFollowAnotherFaceEvenWithPin() {
        let bystander = face.offsetBy(dx: -0.34, dy: 0)
        for next in [[face, bystander], [bystander], [face.insetBy(dx: 0.06, dy: 0.06)]] {
            var trigger = PortraitTrigger()
            trigger.arm(at: 1)
            var state = good
            state.pinnedFace = face
            for n in 0...7 {
                XCTAssertNotEqual(trigger.update(state, at: 1 + Double(n)/5, fresh: true, focusing: false), .fire)
            }
            state.detectedFaces = next
            XCTAssertEqual(trigger.update(state, at: 2.62, fresh: true, focusing: false), .expired)
            XCTAssertFalse(trigger.armed)
            XCTAssertEqual(trigger.update(good, at: 2.85, fresh: true, focusing: false), .off)
        }
    }

    func testObstructionCannotShowGreenOrFire() {
        var ready = PortraitReadiness()
        var state = good
        state.poseAdvice = "头顶有竖线，向左侧移一点"
        ready.apply(&state, eyes: .open, reading: PortraitReadings(clarity: 0.8),
                    rotation: 0, validLevel: true, obstructed: true)
        XCTAssertFalse(state.locked)
        XCTAssertEqual(state.cue, state.poseAdvice)
        var trigger = PortraitTrigger()
        trigger.arm(at: 0)
        for n in 0...20 {
            XCTAssertEqual(trigger.update(state, at: Double(n)/5, fresh: true, focusing: false), .waiting(state.cue))
        }
        XCTAssertEqual(trigger.update(good, at: 4.2, fresh: true, focusing: false), .countdown(2))
    }

    func testBlinkOrFocusAtLastInstantStartsANewCountdown() {
        for reason in 0...4 {
            for frame in 1...8 {
                var trigger = PortraitTrigger()
                trigger.arm(at: 0)
                var fires = [Int]()
                for n in 0...38 {
                    var state = good
                    let interrupted = n == frame
                    if interrupted && reason == 0 { state.portraitEyesOpen = false }
                    if interrupted && reason == 1 { state.portraitStill = false }
                    if interrupted && reason == 2 { state.portraitClarity = 0.02 }
                    let outcome = trigger.update(state, at: Double(n)/5, fresh: !interrupted || reason != 3,
                                                 focusing: interrupted && reason == 4)
                    if outcome == .fire { fires.append(n) }
                }
                XCTAssertEqual(fires.count, 1)
                XCTAssertGreaterThanOrEqual(fires.first ?? 0, frame + 9)
            }
        }
    }

    func testBestMomentPrefersMatchingOpenClearSubjectAndStableTies() {
        let best = PortraitTake(subject: true, eyes: .open, clarity: 0.83, light: 0.53, quality: 0.72)
        var closed = best, blurred = best
        closed.eyes = .closed
        closed.quality = 1
        blurred.clarity = 0.065
        XCTAssertEqual(PortraitTake.winner([closed, best, blurred]), 1)
        XCTAssertEqual(PortraitTake.winner([best, best, best]), 0)
        XCTAssertEqual(PortraitTake.winner([.init(), .init(), best]), 2)
        XCTAssertEqual(PortraitTake.winner([.init(), .init()]), 0)
        XCTAssertNil(PortraitTake.winner([]))
        XCTAssertTrue(PortraitTake(subject: true, light: .nan, quality: .nan).rank.isFinite)
    }

    func testBurstNeverFlashesRepeatedlyAndProtectsHotPhones() {
        for mask in 0..<16 {
            let count = PortraitTake.count(enabled: mask & 1 > 0, romy: mask & 2 > 0,
                                           flashOff: mask & 4 > 0, constrained: mask & 8 > 0)
            XCTAssertEqual(count, mask == 7 ? 3 : 1)
        }
    }

    func testVirtualCameraCrossoverAndLowLightPolicy() {
        let tele = PortraitLens.telephoto(wide: 2, factors: [2,5], hasTelephoto: true)
        XCTAssertEqual(tele, 2.5)
        XCTAssertNil(PortraitLens.telephoto(wide: 2, factors: [2], hasTelephoto: false))
        let rear = PortraitLens(tele: tele)
        let steps = [0.5, 1, 1.5, 2, 2.5, 3]
        let dim = PortraitLens(tele: tele, dim: true)
        XCTAssertEqual(dim.allowed(steps, current: 1), [1])
        XCTAssertEqual(PortraitLens(front: true).allowed(steps, current: 1), [1,1.5])
        var state = good
        state.locked = false
        state.portraitBox = CGRect(x: 0.45, y: 0.415, width: 0.10, height: 0.105)
        func next(_ policy: PortraitLens) -> Double? {
            var planner = PortraitZoom()
            var result: Double?
            for i in 0...2 {
                result = planner.next(state, framing: .half, current: 1, steps: steps,
                                      at: Double(i) * 0.26, lens: policy)
            }
            return result
        }
        XCTAssertEqual(next(rear), 2.5)
        XCTAssertNil(next(dim))
    }
}
