#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
out="$PWD/build/verification"
mkdir -p "$out"
work="$(mktemp -d "$out/ios.XXXXXX")"
device="$(python3 Scripts/choose-simulator.py)"
xcrun simctl boot "$device" || xcrun simctl list devices booted
xcrun simctl bootstatus "$device" -b
xcrun simctl list devices booted | tee "$out/device.txt"

# Keep failing tests and their screenshots visible, even on a runtime that
# cannot run a particular Vision model.
status=0
xcodebuild -project DokaFree.xcodeproj -scheme DokaFree \
    -configuration Debug -destination "id=$device" \
    -derivedDataPath "$work/derived" -parallel-testing-enabled NO \
    -resultBundlePath "$work/Tests.xcresult" test \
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
    test -s "$out/screens/01-analysis.png"
    test -s "$out/screens/02-recommended-film.png"
    test -s "$out/screens/03-ocr.png"
fi
exit "$status"
