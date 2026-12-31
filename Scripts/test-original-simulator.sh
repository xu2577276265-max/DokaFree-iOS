#!/usr/bin/env bash
# Run a generated original project after the device archives are available.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
base="51294e5119c6cfca3fe5fe12feb03a9b1da2492e"
checkout="${1:?Path to the original project required}"
out="${2:?Path to the screenshot folder required}"
mkdir -p "$out"
out="$(cd "$out" && pwd)"
cd "$checkout"
test -d DokaFree.xcodeproj
if [[ "${DOKA_VERIFY_UPDATE:-0}" == 1 ]]; then
    [[ "${GITHUB_ACTIONS:-}" == true && "${RUNNER_ENVIRONMENT:-}" == github-hosted ]] || exit 2
    work="$(cat "$root/build/verification/test-work")"
    udid="$(cat "$work/udid")"
else
    udid="$(python3 "$root/Scripts/choose-simulator.py")"
fi
xcodebuild -quiet -project DokaFree.xcodeproj -scheme DokaFree -configuration Debug \
    -destination "id=$udid" -derivedDataPath "$checkout/derived" \
    SWIFT_VERSION=5.0 build
xcrun simctl boot "$udid" || xcrun simctl list devices booted
xcrun simctl bootstatus "$udid" -b
xcrun simctl install "$udid" "$checkout/derived/Build/Products/Debug-iphonesimulator/DokaFree.app"
xcrun simctl privacy "$udid" grant camera com.dokafree.camera || true
if [[ "${DOKA_VERIFY_ORIGINAL_FEATURES:-0}" != 1 ]]; then
    xcrun simctl launch "$udid" com.dokafree.camera
    # Cold launches on a virtualized Mac can stay on the home screen for
    # several seconds after simctl returns the new process ID.
    sleep 25
    xcrun simctl spawn "$udid" launchctl list | grep com.dokafree.camera
    xcrun simctl io "$udid" screenshot "$out/00-original-simulator.png"
    if [[ "${DOKA_VERIFY_UPDATE:-0}" == 1 ]]; then
        xcrun simctl terminate "$udid" com.dokafree.camera
        python3 "$root/Scripts/check-update.py" "$udid" before \
            "$checkout/derived/Build/Products/Debug-iphonesimulator/DokaFree.app" \
            "$work/update.json" | tee "$root/build/verification/before-update.txt"
    fi
fi

# The two archives above contain no test harness. Add the tests only to
# this temporary checkout and run the upstream camera against the same frame.
if [[ "${DOKA_VERIFY_ORIGINAL_FEATURES:-0}" == 1 ]]; then
    mkdir UpstreamTests UpstreamUITests
    cp "$root/UITests/coffee.png" "$root/Tests/FilmContactSheetTests.swift" UpstreamTests/
    cp "$root/Scripts/UpstreamUITests.swift" UpstreamUITests/
    cat >> project.yml <<'SPEC'

  UpstreamTests:
    type: bundle.unit-test
    platform: iOS
    sources: [UpstreamTests]
    dependencies:
      - target: DokaFree
    settings:
      base:
        GENERATE_INFOPLIST_FILE: YES
        PRODUCT_BUNDLE_IDENTIFIER: com.dokafree.camera.upstreamtests
        SWIFT_ACTIVE_COMPILATION_CONDITIONS: "$(inherited) DOKA_ORIGINAL"
  UpstreamUITests:
    type: bundle.ui-testing
    platform: iOS
    sources: [UpstreamUITests]
    dependencies:
      - target: DokaFree
    settings:
      base:
        GENERATE_INFOPLIST_FILE: YES
        PRODUCT_BUNDLE_IDENTIFIER: com.dokafree.camera.upstreamuitests
        TEST_TARGET_NAME: DokaFree
schemes:
  DokaFree:
    build:
      targets:
        DokaFree: all
    test:
      targets:
        - UpstreamTests
        - UpstreamUITests
SPEC
    xcodegen generate --spec project.yml
    git -C "$root" show "$base:DokaFree/Info.plist" >DokaFree/Info.plist
    result="$checkout/Upstream.xcresult"
    status=0
    xcodebuild -project DokaFree.xcodeproj -scheme DokaFree -configuration Debug \
        -destination "id=$udid" -derivedDataPath "$checkout/derived" SWIFT_VERSION=5.0 \
        -parallel-testing-enabled NO -resultBundlePath "$result" test \
        2>&1 | tee "$out/original-tests.txt" || status=$?
    xcrun xcresulttool export attachments --path "$result" --output-path "$checkout/attachments"
    python3 "$root/Scripts/export-screens.py" "$checkout/attachments" "$checkout/named"
    cp "$checkout/named/00-original-simulator.png" "$out/" || status=1
    for name in 05-film-prints 06-photographers 07-composition; do
        cp "$checkout/named/$name.png" "$out/original-$name.png" || status=1
    done
    exit "$status"
fi
