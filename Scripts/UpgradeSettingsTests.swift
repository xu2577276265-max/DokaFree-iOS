import XCTest
@testable import DokaFree

/// Instruments only the test target. Both versions use their own CameraManager.
final class UpgradeSettingsTests: XCTestCase {
    @MainActor
    func testPreferencesAcrossUpdate() throws {
        let host = Bundle.main
        XCTAssertEqual(host.bundleIdentifier, "com.dokafree.camera")
        let version = try XCTUnwrap(host.infoDictionary?["CFBundleShortVersionString"] as? String)
        let build = try XCTUnwrap(host.infoDictionary?["CFBundleVersion"] as? String)
        if version == "1.3.0" {
            XCTAssertEqual(build, "5")
            let legacy = CameraManager()
            XCTAssertEqual(legacy.portraitFraming, .half)
            XCTAssertTrue(legacy.showGrid && legacy.autoRetouch && legacy.autoPortraitZoom)
            XCTAssertTrue(legacy.enableHaptics && !legacy.spokenGuidance)
            legacy.portraitFraming = .full
            legacy.showGrid = false
            legacy.autoRetouch = false
            legacy.autoPortraitZoom = false
            legacy.spokenGuidance = true
            legacy.enableHaptics = false
            legacy.savePrefs()
            UserDefaults.standard.synchronize()
        } else {
            XCTAssertEqual(version, "1.4.0")
            XCTAssertEqual(build, "6")
        }
        let restored = CameraManager()
        XCTAssertEqual(restored.portraitFraming, .full)
        XCTAssertFalse(restored.showGrid)
        XCTAssertFalse(restored.autoRetouch)
        XCTAssertFalse(restored.autoPortraitZoom)
        XCTAssertTrue(restored.spokenGuidance)
        XCTAssertFalse(restored.enableHaptics)
        XCTAssertTrue(restored.album.isEmpty)
        print("UPGRADE_PREFS \(version) build \(build) six nondefault settings")
    }
}
