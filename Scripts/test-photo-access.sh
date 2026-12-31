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
sleep 6
xcrun simctl terminate "$device" "$bundle"
args=(-project DokaFree.xcodeproj -scheme DokaFree -configuration Debug
      -destination "id=$device" -derivedDataPath "$work/derived" -parallel-testing-enabled NO)
testgroup=DokaFreeUITests/PhotoAccessTests
for round in 1 2 3; do
    for access in grant revoke; do
        checks=("-only-testing:$testgroup/testDeniedPhotoAccess")
        if [[ "$access" == grant ]]; then
            checks=("-only-testing:$testgroup/testSaveWithAddOnlyAccess"
                    "-only-testing:$testgroup/testSettingsSurviveRelaunch")
        fi
        prefix="$out/$round-$access"
        result="$work/photos-$round-$access.xcresult"
        xcrun simctl privacy "$device" "$access" photos-add "$bundle"
        python3 Scripts/check-photo-write.py "$device" before "$work/before.json"
        status=0
        xcodebuild "${args[@]}" "${checks[@]}" -resultBundlePath "$result" test-without-building \
            2>&1 | tee "$prefix.log" || status=$?
        xcrun xcresulttool get test-results summary --path "$result" >"$prefix.json"
        xcrun xcresulttool export attachments --path "$result" --output-path "$work/screens-$round-$access"
        python3 Scripts/export-screens.py "$work/screens-$round-$access" "$prefix"
        [[ "$status" == 0 ]] || exit "$status"
        python3 - "$prefix.json" "${#checks[@]}" <<'PY'
import json, sys
result = json.load(open(sys.argv[1]))
assert result["result"] == "Passed"
assert result["passedTests"] == int(sys.argv[2]) == result["totalTestCount"]
assert result["failedTests"] == result["skippedTests"] == result["expectedFailures"] == 0
PY
        python3 Scripts/check-photo-write.py "$device" "$access" "$work/before.json" | tee "$prefix.txt"
    done
done
