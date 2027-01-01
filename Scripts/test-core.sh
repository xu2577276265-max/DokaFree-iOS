#!/usr/bin/env bash
# The rule set, film catalog and composition math use only Foundation.
# Run them without an iOS SDK; this does not test the Vision models or hardware.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build
work="$(mktemp -d "$PWD/build/core.XXXXXX")"
swiftc -swift-version 5 DokaFree/Sources/Models.swift Tests/CompositionCoreTest.swift -o "$work/composition"
"$work/composition"
swiftc -swift-version 5 -O DokaFree/Sources/Models.swift DokaFree/Analysis/{PortraitGuide,PortraitDirector,PortraitPlanning,PortraitMoment}.swift \
    Scripts/PortraitCoverage.swift -o "$work/portrait-coverage"
"$work/portrait-coverage"
mkdir -p "$work/Sources/DokaFree" "$work/Tests/DokaFreeTests"
cp DokaFree/Sources/Models.swift DokaFree/Analysis/PhotoInsights.swift DokaFree/Analysis/PortraitGuide.swift \
    DokaFree/Analysis/{PortraitDirector,PortraitPlanning,PortraitMoment}.swift \
    DokaFree/Analysis/ImageFeatures.swift DokaFree/Analysis/FilmRecommendations.swift \
    DokaFree/Analysis/PortraitStyle.swift DokaFree/Analysis/PortraitCrop.swift "$work/Sources/DokaFree/"
cp Tests/PhotoInsightsTests.swift Tests/FilmRecommendationTests.swift Tests/PortraitGuideTests.swift \
    Tests/PortraitDirectorTests.swift \
    Tests/PortraitStabilityTests.swift Tests/PortraitStyleTests.swift Tests/PortraitCropTests.swift "$work/Tests/DokaFreeTests/"
cat >"$work/Package.swift" <<'SWIFT'
// swift-tools-version: 5.9
import PackageDescription
let package = Package(
    name: "DokaCoreChecks",
    targets: [
        .target(name: "DokaFree"),
        .testTarget(name: "DokaFreeTests", dependencies: ["DokaFree"])
    ]
)
SWIFT
swift test --package-path "$work"
