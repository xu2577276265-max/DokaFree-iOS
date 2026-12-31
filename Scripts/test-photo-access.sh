#!/usr/bin/env bash
# Never modify a developer's simulator or request the user's photos.
set -euo pipefail
cd "$(dirname "$0")/.."
[[ "${GITHUB_ACTIONS:-}" == true && "${RUNNER_ENVIRONMENT:-}" == github-hosted ]] || exit 2
[[ "${DOKA_SIMULATOR_MODEL:-}" == "iPhone 12 Pro Max" ]] || exit 2
out="$PWD/build/photo-tests"
mkdir -p "$out"
git rev-parse HEAD HEAD:DokaFree HEAD:UITests HEAD:project.yml >"$out/source.txt"
cp Scripts/PhotoAccessTests.swift UITests/PhotoAccessTests.swift
xcodegen generate --spec project.yml
bash Scripts/test-simulator.sh build
work="$(cat build/verification/test-work)"
device="$(cat "$work/udid")"
bundle=com.dokafree.camera
xcrun simctl boot "$device"
xcrun simctl bootstatus "$device" -b
xcrun simctl install "$device" "$work/derived/Build/Products/Debug-iphonesimulator/DokaFree.app"
xcrun simctl launch "$device" "$bundle"
# Let a freshly created simulator complete the first SwiftUI launch and
# initialize the accessibility service before starting the UI test runner.
sleep 25
xcrun simctl terminate "$device" "$bundle"
args=(-project DokaFree.xcodeproj -scheme DokaFree -configuration Debug
      -destination "id=$device" -derivedDataPath "$work/derived" -parallel-testing-enabled NO)
testgroup=DokaFreeUITests/PhotoAccessTests
for round in 1 2 3; do
    for access in grant revoke; do
        checks=("-only-testing:$testgroup/testDeniedPhotoAccess")
        if [[ "$access" == grant ]]; then
            checks=("-only-testing:$testgroup/testRomySettingsSurviveRelaunch"
                    "-only-testing:$testgroup/testSaveWithAddOnlyAccess")
        fi
        prefix="$out/$round-$access"
        result="$work/photos-$round-$access.xcresult"
        xcrun simctl privacy "$device" "$access" photos-add "$bundle"
        python3 Scripts/check-photo-write.py "$device" before "$work/before.json"
        status=0
        xcodebuild "${args[@]}" "${checks[@]}" -resultBundlePath "$result" test-without-building \
            2>&1 | tee "$prefix.log" || status=$?
        # The Intel simulator can fail before XCTest even creates a test
        # session. Preserve that failure and retry initialization only when
        # no test case has begun. Never retry a failed assertion or a write.
        if [[ "$status" != 0 ]] &&
            grep -Eq 'Timed out waiting for AX loaded notification|Timed out while loading Accessibility\.' "$prefix.log" &&
            ! grep -Fq "Test Case '" "$prefix.log"; then
            cp "$prefix.log" "$prefix.accessibility-startup.log"
            echo "::warning::Accessibility was not ready before test discovery. Retrying startup once."
            result="$work/photos-$round-$access-relaunch.xcresult"
            status=0
            xcodebuild "${args[@]}" "${checks[@]}" -resultBundlePath "$result" test-without-building \
                2>&1 | tee "$prefix.log" || status=$?
        fi
        xcrun xcresulttool get test-results summary --path "$result" >"$prefix.json"
        xcrun xcresulttool export attachments --path "$result" --output-path "$work/screens-$round-$access"
        python3 Scripts/export-screens.py "$work/screens-$round-$access" "$prefix"
        # Validate the filesystem separately from the SwiftUI confirmation.
        python3 Scripts/check-photo-write.py "$device" "$access" "$work/before.json" | tee "$prefix.txt"
        [[ "$status" == 0 ]] || exit "$status"
        python3 - "$prefix.json" "${#checks[@]}" <<'PY'
import json, sys
result = json.load(open(sys.argv[1]))
assert result["result"] == "Passed"
assert result["passedTests"] == int(sys.argv[2]) == result["totalTestCount"]
assert result["failedTests"] == result["skippedTests"] == result["expectedFailures"] == 0
PY
    done
done
