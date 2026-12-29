#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
out="$PWD/build/verification"
mkdir -p "$out"
work="$(mktemp -d "$out/ios.XXXXXX")"
device="$(python3 Scripts/choose-simulator.py)"
xcrun simctl boot "$device" || xcrun simctl list devices booted
# Compile while the simulator initializes. A broken test target should fail
# quickly even if the OS is still migrating its data on a new runner.
build_args=(-project DokaFree.xcodeproj -scheme DokaFree -configuration Debug
            -destination "id=$device" -derivedDataPath "$work/derived"
            -parallel-testing-enabled NO)
xcodebuild "${build_args[@]}" build-for-testing 2>&1 | tee "$out/test-build.txt"
xcrun simctl bootstatus "$device" -b
xcrun simctl list devices booted | tee "$out/device.txt"

# Keep failing tests and their screenshots visible, even on a runtime that
# cannot run a particular Vision model.
status=0
xcodebuild "${build_args[@]}" -resultBundlePath "$work/Tests.xcresult" test-without-building \
    2>&1 | tee "$out/tests.txt" || status=$?

if test -d "$work/Tests.xcresult"; then
    xcrun xcresulttool get test-results summary --path "$work/Tests.xcresult" >"$out/summary.json" || true
    xcrun xcresulttool export attachments --path "$work/Tests.xcresult" \
        --output-path "$work/screens" || true
    if test -d "$work/screens"; then
        python3 Scripts/export-screens.py "$work/screens" "$out/screens"
    fi
fi
if [[ $status -eq 0 ]]; then
    for image in 01-analysis 02-recommended-film 03-ocr 04-film-menu \
        05-film-prints 06-photographers 07-composition 08-camera-controls \
        09-portrait 10-landscape 11-night 12-portrait-guide 13-portrait-framing \
        14-portrait-close 15-portrait-full 16-portrait-print 17-portrait-standing; do
        if [[ ! -s "$out/screens/$image.png" ]]; then
            echo "::error::Missing screenshot $image"
            status=1
        fi
    done
fi
exit "$status"
