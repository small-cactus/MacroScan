#!/bin/bash
# Run with the UDID of a booted iPhone simulator. Requires the xcodeproj Ruby gem.
set -euo pipefail
sim=$(echo "$1" | grep -E '^[0-9a-fA-F-]{36}$')
cd "$(dirname "$0")"
export TEST_WORKSPACE="$(mktemp -d)"
export TEST_APP_ID="local.review.Checks-$(uuidgen)"
cleanup() {
    xcrun simctl uninstall "$sim" "$TEST_APP_ID" >/dev/null 2>&1 || true
    rm -rf -- "$TEST_WORKSPACE"
}
trap cleanup EXIT
cp -R ../MacroScan ../MacroScan.xcodeproj Checks.swift add-test-target.rb "$TEST_WORKSPACE/"
cd "$TEST_WORKSPACE"
# Keep fixture data and StoreKit configuration out of the shipping app.
sed -i '' 's/objectVersion = 77;/objectVersion = 56;/' MacroScan.xcodeproj/project.pbxproj
sed -i '' -E 's|https://[^"]+\.workers\.dev|http://127.0.0.1:1|g' MacroScan/Services/MacroScanAPI.swift
grep -q 'http://127.0.0.1:1' MacroScan/Services/MacroScanAPI.swift
sed -i '' "s/com.smallcactus.MacroScan/$TEST_APP_ID/g" MacroScan/Services/MacroScanAPI.swift
plutil -replace get-task-allow -bool YES MacroScan/MacroScan.entitlements
ruby add-test-target.rb
xcodebuild test -project MacroScan.xcodeproj -scheme MacroScan -configuration Debug \
    -destination "id=$sim" -derivedDataPath "$TEST_WORKSPACE/DerivedData" \
    -collect-test-diagnostics never -parallel-testing-enabled NO -only-testing:Checks
