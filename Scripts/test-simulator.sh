#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
out="$PWD/build/verification"
mkdir -p "$out"
# Compile before starting the simulator on a cold CI runner. iOS data
# migration and clang module compilation contend for the same CPU cores.
mode="${1:-all}"
if [[ "$mode" == run ]]; then
    work="$(cat "$out/test-work")"
    device="$(cat "$work/udid")"
else
    work="$(mktemp -d "$out/ios.XXXXXX")"
    xcrun simctl list runtimes | tee "$out/runtimes.txt"
    device="$(python3 Scripts/choose-simulator.py)"
    echo "$device" >"$work/udid"
    echo "$work" >"$out/test-work"
fi
build_args=(-project DokaFree.xcodeproj -scheme DokaFree -configuration Debug
            -destination "id=$device" -derivedDataPath "$work/derived"
            -parallel-testing-enabled NO)
if [[ -n "${DOKA_SIMULATOR_JOBS:-}" ]]; then
    [[ "$DOKA_SIMULATOR_JOBS" =~ ^[1-9][0-9]*$ ]] || exit 2
    build_args+=(-jobs "$DOKA_SIMULATOR_JOBS" "OTHER_SWIFT_FLAGS=\$(inherited) -j$DOKA_SIMULATOR_JOBS")
fi
if [[ "$mode" != run ]]; then
    xcodebuild "${build_args[@]}" build-for-testing 2>&1 | tee "$out/test-build.txt"
    if [[ "$mode" == build ]]; then exit 0; fi
fi
pass="${2:-1}"
[[ "$pass" =~ ^[123]$ ]] || exit 2
if [[ "$pass" != 1 ]]; then
    out="$out/pass-$pass"
    mkdir -p "$out"
    # Each invocation gets an independent result bundle and attachments.
    # Preserve the same built app and its preferences between launches.
else
    xcrun simctl boot "$device" || xcrun simctl list devices booted
fi
xcrun simctl bootstatus "$device" -b
xcrun simctl list devices booted | tee "$out/device.txt"
if [[ "$pass" == 1 && "${GITHUB_ACTIONS:-}" == true ]]; then
    # Launch once without LLDB. A fresh runner can spend most of the first
    # XCUIApplication timeout installing SwiftUI frameworks and font caches.
    app="$work/derived/Build/Products/Debug-iphonesimulator/DokaFree.app"
    xcrun simctl install "$device" "$app"
    if [[ "${DOKA_VERIFY_UPDATE:-0}" == 1 ]]; then
        python3 Scripts/check-update.py "$device" after "$app" "$work/update.json" | tee "$out/after-update.txt"
    fi
    xcrun simctl launch "$device" com.dokafree.camera
    sleep 20
    xcrun simctl terminate "$device" com.dokafree.camera
fi
work="$(mktemp -d "$work/pass-$pass.XXXXXX")"

# Keep failing tests and their screenshots visible, even on a runtime that
# cannot run a particular Vision model.
status=0
xcodebuild "${build_args[@]}" -resultBundlePath "$work/Tests.xcresult" test-without-building \
    2>&1 | tee "$out/tests.txt" || status=$?

# A cold runner can fail before XCUITest has a session. Preserve that log and
# allow one clean first pass only if all unit tests succeeded and no UI test
# began. Never resume after an assertion failure or mix partial results.
if [[ "$status" != 0 && "$pass" == 1 && "${RUNNER_ENVIRONMENT:-}" == github-hosted ]] &&
    grep -Eq 'Timed out waiting for AX loaded notification|Timed out while loading Accessibility\.' "$out/tests.txt" &&
    grep -Eq 'Executed ([4-9][0-9]|[1-9][0-9]{2,}) tests, with 0 failures' "$out/tests.txt" &&
    ! grep -Eq "Test Case '.*DokaFreeUITests\.|Test Case '.*' failed|XCTAssert.*failed" "$out/tests.txt"; then
    cp "$out/tests.txt" "$out/first-startup.txt"
    echo "::warning::UI test runner failed before discovery. Preserved first-startup.txt. Starting a complete first pass."
    work="$(mktemp -d "$work/pass-1.XXXXXX")"
    status=0
    xcodebuild "${build_args[@]}" -resultBundlePath "$work/Tests.xcresult" test-without-building \
        2>&1 | tee "$out/tests.txt" || status=$?
fi

if test -d "$work/Tests.xcresult"; then
    xcrun xcresulttool get test-results summary --path "$work/Tests.xcresult" >"$out/summary.json" || true
    xcrun xcresulttool export attachments --path "$work/Tests.xcresult" \
        --output-path "$work/screens" || true
    if test -d "$work/screens"; then
        python3 Scripts/export-screens.py "$work/screens" "$out/screens"
    fi
fi
if [[ $status -eq 0 ]]; then
    python3 Scripts/check-pass.py "$out" "$pass"
    for image in 01-analysis 02-recommended-film 03-ocr 04-film-menu \
        05-film-prints 06-photographers 07-composition 08-camera-controls \
        09-portrait 10-landscape 11-night 12-portrait-guide 13-portrait-framing \
        14-portrait-close 15-portrait-full 16-portrait-print 17-portrait-standing 18-portrait-settings \
        29-subject-pin 30-portrait-styles 31-live-style 32-style-palette 33-style-graded \
        34-portrait-reframe 35-portrait-crop 36-portrait-coach 37-portrait-plan \
        38-burst-choice 39-burst-alternate 40-portrait-light; do
        if [[ ! -s "$out/screens/$image.png" ]]; then
            echo "::error::Missing screenshot $image"
            status=1
        fi
    done
fi
exit "$status"
