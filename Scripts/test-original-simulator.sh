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
udid="$(python3 "$root/Scripts/choose-simulator.py")"
xcrun simctl boot "$udid" || xcrun simctl list devices booted
xcodebuild -quiet -project DokaFree.xcodeproj -scheme DokaFree -configuration Debug \
    -destination "id=$udid" -derivedDataPath "$checkout/derived" \
    SWIFT_VERSION=5.0 build
xcrun simctl bootstatus "$udid" -b
xcrun simctl install "$udid" "$checkout/derived/Build/Products/Debug-iphonesimulator/DokaFree.app"
xcrun simctl privacy "$udid" grant camera com.dokafree.camera || true
xcrun simctl launch "$udid" com.dokafree.camera
sleep 4
xcrun simctl io "$udid" screenshot "$out/00-original-simulator.png"
xcrun simctl spawn "$udid" launchctl list | grep com.dokafree.camera

# The two archives above contain no test harness. Add the tests only to
# this temporary checkout and run the upstream camera against the same frame.
if [[ "${DOKA_VERIFY_ORIGINAL_FEATURES:-0}" == 1 ]]; then
    xcrun simctl terminate "$udid" com.dokafree.camera || true
    mkdir UpstreamTests
    cp "$root/UITests/coffee.png" "$root/Tests/FilmContactSheetTests.swift" UpstreamTests/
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
schemes:
  DokaFree:
    build:
      targets:
        DokaFree: all
    test:
      targets:
        - UpstreamTests
SPEC
    xcodegen generate --spec project.yml
    git -C "$root" show "$base:DokaFree/Info.plist" >DokaFree/Info.plist
    result="$checkout/Upstream.xcresult"
    xcodebuild -project DokaFree.xcodeproj -scheme DokaFree -configuration Debug \
        -destination "id=$udid" -derivedDataPath "$checkout/derived" SWIFT_VERSION=5.0 \
        -parallel-testing-enabled NO -resultBundlePath "$result" test \
        2>&1 | tee "$out/original-tests.txt"
    xcrun xcresulttool export attachments --path "$result" --output-path "$checkout/attachments"
    python3 "$root/Scripts/export-screens.py" "$checkout/attachments" "$checkout/named"
    for name in 05-film-prints 06-photographers 07-composition; do
        cp "$checkout/named/$name.png" "$out/original-$name.png"
    done
fi
