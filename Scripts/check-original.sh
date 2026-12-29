#!/usr/bin/env bash
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
out="$root/build/original"
base="51294e5119c6cfca3fe5fe12feb03a9b1da2492e"
mkdir -p "$out"
checkout="$(mktemp -d "${RUNNER_TEMP:-${TMPDIR:-/tmp}}/original.XXXXXX")"
git -C "$root" archive "$base" | tar -x -C "$checkout"
cd "$checkout"
{
    echo "Source: csy9707/1 @ $base"
    xcodebuild -version
    xcodegen --version || xcodegen version || command -v xcodegen
} | tee "$out/environment.txt"

swiftc DokaFree/Sources/Models.swift Tests/CompositionCoreTest.swift -o "$checkout/composition-tests"
"$checkout/composition-tests" | tee "$out/composition.txt"
xcodegen generate --spec project.yml

# XcodeGen can replace custom usage descriptions when info.properties is absent.
# Inspect the generated product, then retry with just the build settings repaired.
build_app() {
    xcodebuild -quiet -project DokaFree.xcodeproj -scheme DokaFree \
        -configuration Release -destination 'generic/platform=iOS' \
        -derivedDataPath "$checkout/derived" CODE_SIGNING_ALLOWED=NO \
        CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY="" "$@" build
}
app="$checkout/derived/Build/Products/Release-iphoneos/DokaFree.app"
plist="$app/Info.plist"
has_descriptions() {
    for key in NSCameraUsageDescription NSPhotoLibraryAddUsageDescription NSMotionUsageDescription; do
        /usr/libexec/PlistBuddy -c "Print $key" "$plist" >/dev/null || return 1
    done
}
if build_app 2>&1 | tee "$out/xcode.txt" && has_descriptions; then
    echo "Original build passed with camera, motion and photos usage descriptions." | tee -a "$out/environment.txt"
else
    echo "Original build or usage descriptions failed. Retrying with SWIFT_VERSION=5.0 and the original Info.plist. No Swift source changes." | tee -a "$out/environment.txt"
    git -C "$root" show "$base:DokaFree/Info.plist" >DokaFree/Info.plist
    python3 - <<'PY'
from pathlib import Path
spec = Path("project.yml")
text = spec.read_text()
text = text.replace('SWIFT_VERSION: "5.9"', 'SWIFT_VERSION: "5.0"')
text = text.replace("    info:\n      path: DokaFree/Info.plist\n", "")
spec.write_text(text)
PY
    xcodegen generate --spec project.yml
    git -C "$root" show "$base:DokaFree/Info.plist" | cmp - DokaFree/Info.plist
    build_app 2>&1 | tee "$out/retry.txt"
    has_descriptions
fi
xcrun lipo "$app/DokaFree" -verify_arch arm64
for file in DokaFree/Sources/*.swift; do
    git -C "$root" show "$base:$file" | cmp - "$file"
done
COPYFILE_DISABLE=1 zip -qry "$out/DokaFree-Original-Xcode.zip" \
    DokaFree.xcodeproj DokaFree Tests project.yml README.md \
    -x '*/xcuserdata/*' '*/.DS_Store'
mkdir Payload
ditto "$app" Payload/DokaFree.app
COPYFILE_DISABLE=1 zip -qry "$out/DokaFree-unsigned.ipa" Payload
(cd "$out" && unzip -tq DokaFree-unsigned.ipa && shasum -a 256 DokaFree-unsigned.ipa | tee SHA256SUMS)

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
