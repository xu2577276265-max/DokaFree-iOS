#!/usr/bin/env bash
# The input is a generated Xcode project. No signing identity or profile is read.
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root"
out="${1:-$root/build/iphone}"
mkdir -p "$out"
out="$(cd "$out" && pwd)"
work="$(mktemp -d "$out/work.XXXXXX")"

xcodebuild -project DokaFree.xcodeproj -scheme DokaFree \
    -configuration Release -destination 'generic/platform=iOS' \
    -derivedDataPath "$work/derived" CODE_SIGNING_ALLOWED=NO \
    CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY="" DEVELOPMENT_TEAM="" build

app="$work/derived/Build/Products/Release-iphoneos/DokaFree.app"
test -d "$app"
plutil -lint "$app/Info.plist"
executable="$(/usr/libexec/PlistBuddy -c 'Print CFBundleExecutable' "$app/Info.plist")"
xcrun lipo "$app/$executable" -verify_arch arm64
for permission in NSCameraUsageDescription NSPhotoLibraryAddUsageDescription NSMotionUsageDescription; do
    test -n "$(/usr/libexec/PlistBuddy -c "Print $permission" "$app/Info.plist")"
done

mkdir "$work/Payload"
ditto "$app" "$work/Payload/DokaFree.app"
(
    cd "$work"
    COPYFILE_DISABLE=1 /usr/bin/zip -qry DokaFree-unsigned.ipa Payload
    /usr/bin/unzip -tq DokaFree-unsigned.ipa
)
cp "$work/DokaFree-unsigned.ipa" "$out/DokaFree-unsigned.ipa"
(
    cd "$out"
    shasum -a 256 DokaFree-unsigned.ipa | tee SHA256SUMS
)
