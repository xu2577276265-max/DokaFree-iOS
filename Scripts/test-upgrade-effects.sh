#!/usr/bin/env bash
# Compare the app installed by 1.3's tests with the shipping 1.4 app in place.
set -euo pipefail
cd "$(dirname "$0")/.."
[[ "$GITHUB_ACTIONS" == true && "$RUNNER_ENVIRONMENT" == github-hosted ]] || exit 2
[[ "$DOKA_VERIFY_UPDATE" == 1 && "$DOKA_SIMULATOR_MODEL" == 'iPhone 12 Pro Max' ]] || exit 2
[[ "$DOKA_IOS_MAJOR" == 26 || "$DOKA_IOS_MAJOR" == 27 ]] || exit 2
export DOKA_VERIFY_SAVED_PREFERENCES=1
old=079b93fae2da0036714f6a4358ae46aab053e4e8
new=d36f7097f25b98f11a1f59e72d4cc22c7f868ba6
out="$PWD/build/update"
work="$(mktemp -d "$RUNNER_TEMP/upgrade.XXXXXX")"
mkdir -p "$out" "$work/legacy" "$work/current"
git diff --exit-code "$new" HEAD -- DokaFree Tests UITests project.yml
for sha in "$old" "$new" HEAD; do
    git rev-parse "$sha" "$sha:DokaFree" "$sha:Tests" "$sha:UITests" "$sha:project.yml"
done | tee "$out/source.txt"
git archive "$old" DokaFree Tests UITests project.yml | tar -xf - -C "$work/legacy"
git archive HEAD DokaFree Tests UITests project.yml | tar -xf - -C "$work/current"
cp Scripts/FinalStyleGridTests.swift "$work/current/Tests/"
for stage in legacy current; do
    cp Scripts/UpgradeSettingsTests.swift "$work/$stage/Tests/"
    (cd "$work/$stage" && xcodegen generate --spec project.yml)
done
xcodebuild -version | tee "$out/build-tools.txt"
for round in 1 2 3; do
    run="$work/round-$round"
    mkdir -p "$run"
    device="$(python3 Scripts/choose-simulator.py)"
    echo "$device" > "$run/udid"
    for stage in legacy current; do
        if [[ "$round" == 1 ]]; then
            xcodebuild -project "$work/$stage/DokaFree.xcodeproj" -scheme DokaFree -configuration Debug \
                -destination "id=$device" -derivedDataPath "$work/products-$stage" -jobs 2 \
                'OTHER_SWIFT_FLAGS=$(inherited) -j2' -parallel-testing-enabled NO build-for-testing \
                >"$work/build-$stage.log" 2>&1 || { tail -100 "$work/build-$stage.log"; exit 1; }
        fi
    done
    xcrun simctl boot "$device"
    xcrun simctl bootstatus "$device" -b
    for stage in legacy current; do
        prefix="$out/pass-$round-$stage"
        app="$work/products-$stage/Build/Products/Debug-iphonesimulator/DokaFree.app"
        xcrun simctl install "$device" "$app"
        tests=("-only-testing:DokaFreeTests/UpgradeSettingsTests")
        expected=1
        if [[ "$stage" == current ]]; then
            python3 Scripts/check-update.py "$device" after "$app" "$run/update.json" | tee "$prefix.txt"
            tests+=("-only-testing:DokaFreeTests/FinalStyleGridTests")
            expected=3
        fi
        result="$run/$stage.xcresult"
        xcodebuild -project "$work/$stage/DokaFree.xcodeproj" -scheme DokaFree -configuration Debug \
            -destination "id=$device" -derivedDataPath "$work/products-$stage" -parallel-testing-enabled NO \
            'OTHER_SWIFT_FLAGS=$(inherited) -j2' "${tests[@]}" -resultBundlePath "$result" test-without-building \
            2>&1 | tee "$prefix.log"
        xcrun xcresulttool get test-results summary --path "$result" >"$prefix.json"
        python3 - "$prefix.json" "$expected" "$DOKA_IOS_MAJOR" <<'PY'
import json,sys
a=json.load(open(sys.argv[1]))
d=a["devicesAndConfigurations"][0]["device"]
assert d["modelName"]=="iPhone 12 Pro Max" and d["osVersion"].startswith(sys.argv[3]+".")
assert a["passedTests"]==a["totalTestCount"]==int(sys.argv[2]) and a["result"]=="Passed"
assert a["failedTests"]==a["expectedFailures"]==a["skippedTests"]==0
print("Verified",d["modelName"],d["osVersion"],a["passedTests"])
PY
        if [[ "$stage" == legacy ]]; then
            grep -F 'UPGRADE_PREFS 1.3.0 build 5 six nondefault settings' "$prefix.log"
            python3 Scripts/check-update.py "$device" before "$app" "$run/update.json" | tee "$prefix.txt"
        else
            grep -F 'UPGRADE_PREFS 1.4.0 build 6 six nondefault settings' "$prefix.log"
            grep -E '^EFFECT_GRID 140 ' "$prefix.log"
            grep -E '^EFFECT_EXPORT 36 ' "$prefix.log"
            python3 Scripts/check-update.py "$device" after "$app" "$run/update.json" | tee "$prefix-post.txt"
        fi
    done
    xcrun simctl shutdown "$device"
    echo "UPGRADE_VERIFIED pass-$round preferences=6 combinations=140 exports=36"
done
