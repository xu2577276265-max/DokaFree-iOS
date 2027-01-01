#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build/native
git rev-parse HEAD HEAD:DokaFree HEAD:UITests >build/native/source.txt
python3 Scripts/native-style.py
swiftc -swift-version 5 -target "$(uname -m)-apple-macos15.0" \
    DokaFree/Sources/Models.swift \
    DokaFree/Analysis/PortraitStyle.swift build/NativeStyle.swift \
    DokaFree/Analysis/{PortraitDirector,PortraitPlanning,PortraitMoment}.swift \
    DokaFree/Analysis/{PhotoInsights,ImageFeatures,FilmRecommendations,PortraitGuide,PortraitVision,OnDevicePhotoAnalyzer}.swift \
    Scripts/VisionAcceptance.swift -o build/check-native
for round in 1 2 3; do
    echo "Native Vision pass $round"
    build/check-native | tee "build/native/pass-$round.txt"
done
