#!/usr/bin/env bash
# Check camera responses to known changes in field of view using real Vision.
set -euo pipefail
cd "$(dirname "$0")/.."
[[ "${GITHUB_ACTIONS:-}" == true && "${RUNNER_ENVIRONMENT:-}" == github-hosted ]] || exit 2
mode="${DOKA_TEST:-sequence}"
target=DokaFreeTests
directory=Tests
case "$mode" in
    sequence) suite=PortraitSequenceTests ;;
    fullsize) suite=FullSizeTests ;;
    picker) suite=SystemPickerTests; target=DokaFreeUITests; directory=UITests ;;
    metal) suite=MetalViewfinderTests; target=DokaFreeUITests; directory=UITests ;;
    *) exit 2 ;;
esac
out="$PWD/build/$mode"
mkdir -p "$out"
git rev-parse HEAD HEAD:DokaFree HEAD:Tests HEAD:UITests HEAD:project.yml >"$out/source.txt"
cp "Scripts/$suite.swift" "$directory/$suite.swift"
if [[ "$mode" == metal ]]; then
    # No change to the shipping target. Adapt only the simulator fixture
    # and require the actual MetalPreviewView source to remain byte-identical.
    python3 Scripts/metal-input.py
fi
xcodegen generate --spec project.yml
bash Scripts/test-simulator.sh build
work="$(cat build/verification/test-work)"
device="$(cat "$work/udid")"
xcrun simctl boot "$device"
xcrun simctl bootstatus "$device" -b
if [[ "$mode" == picker ]]; then
    # The simulator was created for this run and contains no user photos.
    # Import the known public fixture with Apple's picker, without any launch
    # payload or a broad permission to read the user's photo library.
    xcrun simctl install "$device" "$work/derived/Build/Products/Debug-iphonesimulator/DokaFree.app"
    xcrun simctl addmedia "$device" UITests/portrait.png
    xcrun simctl launch "$device" com.dokafree.camera
    sleep 20
    xcrun simctl terminate "$device" com.dokafree.camera
    python3 Scripts/check-photo-write.py "$device" snapshot "$work/library.json"
fi
args=(-project DokaFree.xcodeproj -scheme DokaFree -configuration Debug
      -destination "id=$device" -derivedDataPath "$work/derived" -parallel-testing-enabled NO
      "-only-testing:$target/$suite")
for round in 1 2 3; do
    prefix="$out/pass-$round"
    result="$work/sequence-$round.xcresult"
    status=0
    xcodebuild "${args[@]}" -resultBundlePath "$result" test-without-building \
        2>&1 | tee "$prefix.log" || status=$?
    if [[ "$target" == DokaFreeUITests && "$round" == 1 && "$status" != 0 ]] &&
        grep -Eq 'Timed out waiting for AX loaded notification|Timed out while loading Accessibility\.' "$prefix.log" &&
        ! grep -Fq "Test Case '" "$prefix.log"; then
        cp "$prefix.log" "$prefix.accessibility-startup.log"
        echo "::warning::UI test runner failed before discovery. Preserving log and starting once more."
        result="$work/ui-first-launch.xcresult"
        status=0
        xcodebuild "${args[@]}" -resultBundlePath "$result" test-without-building \
            2>&1 | tee "$prefix.log" || status=$?
    fi
    xcrun xcresulttool get test-results summary --path "$result" >"$prefix.json"
    xcrun xcresulttool export attachments --path "$result" --output-path "$work/screens-$round"
    python3 Scripts/export-screens.py "$work/screens-$round" "$prefix"
    [[ "$status" == 0 ]] || exit "$status"
    if [[ "$mode" == sequence ]]; then
        test -s "$prefix/21-romy-sequence.png"
        test -s "$prefix/41-portrait-director.png"
    elif [[ "$mode" == metal ]]; then
        for image in 25-still-forward 26-metal-forward 27-still-mirror 28-metal-mirror; do
            test -s "$prefix/$image.png"
        done
    elif [[ "$mode" == picker ]]; then
        test -s "$prefix/22-picker.png"
        test -s "$prefix/23-picker-portrait.png"
        test -s "$prefix/24-picker-grade.png"
        python3 Scripts/check-photo-write.py "$device" unchanged "$work/library.json" | tee "$prefix.txt"
    else
        test -s "$prefix/full-upright.jpg"
        test -s "$prefix/full-mirrored.jpg"
    fi
    python3 - "$prefix.json" "$mode" <<'PY'
import json, sys
result = json.load(open(sys.argv[1]))
assert result["devicesAndConfigurations"][0]["device"]["modelName"] == "iPhone 12 Pro Max"
assert result["result"] == "Passed"
assert result["passedTests"] == result["totalTestCount"] == (2 if sys.argv[2] == "sequence" else 1)
assert result["failedTests"] == result["skippedTests"] == result["expectedFailures"] == 0
PY
done
