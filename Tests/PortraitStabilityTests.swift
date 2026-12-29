import XCTest
@testable import DokaFree

final class PortraitStabilityTests: XCTestCase {
    private func candidate(_ x: Double = 0.5, count: Int = 1) -> CompositionState {
        var state = CompositionState.initial
        state.hasSubject = true
        state.locked = true
        state.portraitFaceCount = count
        state.subject = NormalizedPoint(x: x, y: 0.28)
        return state
    }

    func testOneAlignedImageIsNotReadyToShoot() {
        var gate = PortraitStability()
        XCTAssertFalse(gate.update(candidate(), at: 1).locked)
        XCTAssertFalse(gate.update(candidate(0.51), at: 1.16).locked)
        XCTAssertTrue(gate.update(candidate(0.52), at: 1.32).locked)
        XCTAssertFalse(gate.update(.initial, at: 1.48).locked)
        XCTAssertFalse(gate.update(candidate(), at: 1.65).locked)
    }

    func testSubjectMotionGroupAndStaleFramesBreakLock() {
        var gate = PortraitStability()
        _ = gate.update(candidate(), at: 0)
        _ = gate.update(candidate(), at: 0.15)
        XCTAssertFalse(gate.update(candidate(0.34), at: 0.30).locked)
        _ = gate.update(candidate(0.34), at: 0.45)
        XCTAssertFalse(gate.update(candidate(0.34, count: 2), at: 0.60).locked)
        _ = gate.update(candidate(0.34, count: 2), at: 0.76)
        XCTAssertTrue(gate.update(candidate(0.34, count: 2), at: 0.92).locked)
        XCTAssertFalse(gate.update(candidate(0.34, count: 2), at: 2).locked)
    }
}
