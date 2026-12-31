#!/usr/bin/env bash
# Check camera responses to known changes in field of view using real Vision.
set -euo pipefail
cd "$(dirname "$0")/.."
[[ "${GITHUB_ACTIONS:-}" == true && "${RUNNER_ENVIRONMENT:-}" == github-hosted ]] || exit 2
mode="${DOKA_TEST:-sequence}"
case "$mode" in
    sequence) suite=PortraitSequenceTests ;;
    fullsize) suite=FullSizeTests ;;
    *) exit 2 ;;
esac
out="$PWD/build/$mode"
mkdir -p "$out"
git rev-parse HEAD HEAD:DokaFree HEAD:Tests HEAD:UITests HEAD:project.yml >"$out/source.txt"
cp "Scripts/$suite.swift" "Tests/$suite.swift"
xcodegen generate --spec project.yml
bash Scripts/test-simulator.sh build
work="$(cat build/verification/test-work)"
device="$(cat "$work/udid")"
xcrun simctl boot "$device"
xcrun simctl bootstatus "$device" -b
args=(-project DokaFree.xcodeproj -scheme DokaFree -configuration Debug
      -destination "id=$device" -derivedDataPath "$work/derived" -parallel-testing-enabled NO
      "-only-testing:DokaFreeTests/$suite")
for round in 1 2 3; do
    prefix="$out/pass-$round"
    result="$work/sequence-$round.xcresult"
    status=0
    xcodebuild "${args[@]}" -resultBundlePath "$result" test-without-building \
        2>&1 | tee "$prefix.log" || status=$?
    xcrun xcresulttool get test-results summary --path "$result" >"$prefix.json"
    xcrun xcresulttool export attachments --path "$result" --output-path "$work/screens-$round"
    python3 Scripts/export-screens.py "$work/screens-$round" "$prefix"
    [[ "$status" == 0 ]] || exit "$status"
    if [[ "$mode" == sequence ]]; then
        test -s "$prefix/21-romy-sequence.png"
    else
        test -s "$prefix/full-upright.jpg"
        test -s "$prefix/full-mirrored.jpg"
    fi
    python3 - "$prefix.json" <<'PY'
import json, sys
result = json.load(open(sys.argv[1]))
assert result["devicesAndConfigurations"][0]["device"]["modelName"] == "iPhone 12 Pro Max"
assert result["result"] == "Passed"
assert result["passedTests"] == result["totalTestCount"] == 1
assert result["failedTests"] == result["skippedTests"] == result["expectedFailures"] == 0
PY
done
