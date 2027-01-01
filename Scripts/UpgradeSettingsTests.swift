import XCTest
@testable import DokaFree

/// Instruments only the test target. Both versions use their own CameraManager.
final class UpgradeSettingsTests: XCTestCase {
    // Preference writes are asynchronous. Finish the legacy process only
    // after the six real settings are visible on disk. Do not seed the values
    // from outside the original camera or set them again on the new app.
    private let switches = ["doka_grid": false, "doka_haptics": false, "doka_voice": true,
                            "doka_auto_retouch": false, "doka_auto_zoom": false]

    private func matches(_ values: [String: Any]) -> Int {
        let framing = values["doka_portrait_framing"] as? String == "全身" ? 1 : 0
        return framing + switches.filter { values[$0.key] as? Bool == $0.value }.count
    }

    private func diskCount() -> Int {
        let preferences = URL(fileURLWithPath: NSHomeDirectory())
            .appendingPathComponent("Library/Preferences/com.dokafree.camera.plist")
        guard let data = try? Data(contentsOf: preferences),
              let raw = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
              let values = raw as? [String:Any] else { return 0 }
        return matches(values)
    }

    @MainActor
    func testPreferencesAcrossUpdate() async throws {
        let host = Bundle.main
        XCTAssertEqual(host.bundleIdentifier, "com.dokafree.camera")
        let version = try XCTUnwrap(host.infoDictionary?["CFBundleShortVersionString"] as? String)
        let build = try XCTUnwrap(host.infoDictionary?["CFBundleVersion"] as? String)
        if version == "1.4.0" {
            XCTAssertEqual(build, "6")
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
            let start = ProcessInfo.processInfo.systemUptime
            print("UPGRADE_INITIAL_DISK", diskCount())
            var consecutive = 0
            while consecutive < 4 && ProcessInfo.processInfo.systemUptime - start < 18 {
                try await Task.sleep(nanoseconds: 250_000_000)
                consecutive = diskCount() == 6 ? consecutive + 1 : 0
            }
            print("UPGRADE_COMMIT_SECONDS", ProcessInfo.processInfo.systemUptime - start, "stable", consecutive)
            XCTAssertEqual(consecutive, 4, "The 1.4 preference file was not ready on the simulator")
        } else {
            XCTAssertEqual(version, "1.5.0")
            XCTAssertEqual(build, "7")
        }
        let values = UserDefaults.standard.persistentDomain(forName: "com.dokafree.camera") ?? [:]
        print("UPGRADE_SNAPSHOT", version, "disk", diskCount(), "defaults", matches(values))
        XCTAssertEqual(matches(values), 6)
        XCTAssertEqual(diskCount(), 6)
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
