#!/bin/bash
# Node 22, xcodeproj Ruby gem and an installed iOS simulator runtime.
set -euo pipefail
cd "$(dirname "$0")"
checks="$PWD"
sim=${1:?Provide a simulator UDID or --photos}
photos=0
case "$sim" in
    --photos) photos=1 ;;
    *) [[ "$sim" =~ ^[0-9a-fA-F-]{36}$ ]] || exit 2 ;;
esac
export ISOLATED_PHOTOS="$photos"
export TEST_WORKSPACE="$(mktemp -d)"
export TEST_APP_ID="local.review.Checks-$(uuidgen)"
owned=""
cleanup() {
    if [[ -n "$owned" ]]; then
        xcrun simctl shutdown "$owned" >/dev/null 2>&1 || true
        xcrun simctl delete "$owned"
    elif [[ "$photos" == 0 ]]; then
        xcrun simctl uninstall "$sim" "$TEST_APP_ID.journeys.xctrunner" >/dev/null 2>&1 || true
        xcrun simctl uninstall "$sim" "$TEST_APP_ID" >/dev/null 2>&1 || true
    fi
    rm -rf -- "$TEST_WORKSPACE"
}
trap cleanup EXIT
if [[ "$photos" == 1 ]]; then
    # Only a new, disposable library may be seeded or tapped.
    xcrun simctl list devices available
    xcrun simctl list runtimes
    owned=$(xcrun simctl create "Meal QA isolated Photos" com.apple.CoreSimulator.SimDeviceType.iPhone-13-mini)
    sim="$owned"
    xcrun simctl boot "$sim"
    xcrun simctl bootstatus "$sim"
    xcrun simctl addmedia "$sim" ../MacroScan/Images.xcassets/WelcomeBowl.imageset/WelcomeBowl.png
fi
cp -R ../MacroScan ../MacroScan.xcodeproj Checks.swift ScanChecks.swift DepthFixture.swift Journeys.swift add-test-target.rb "$TEST_WORKSPACE/"
cd "$TEST_WORKSPACE"
# Keep fixture data and StoreKit configuration out of the shipping app.
sed -i '' 's/objectVersion = 77;/objectVersion = 56;/' MacroScan.xcodeproj/project.pbxproj
sed -i '' -E 's|https://[^"]+\.workers\.dev|http://127.0.0.1:1|g' MacroScan/Services/MacroScanAPI.swift
grep -q 'http://127.0.0.1:1' MacroScan/Services/MacroScanAPI.swift
sed -i '' "s/com.smallcactus.MacroScan/$TEST_APP_ID/g" MacroScan/Services/MacroScanAPI.swift
plutil -replace get-task-allow -bool YES MacroScan/MacroScan.entitlements
xcrun --sdk macosx swiftc -parse-as-library DepthFixture.swift -o write-depth-fixtures
./write-depth-fixtures
ruby add-test-target.rb
case "${2:---all}" in
    --all) cases=(-only-testing:Checks -only-testing:Journeys) ;;
    --unit) cases=(-only-testing:Checks) ;;
    --ui) cases=(-only-testing:Checks/Checks/testOnboardingOfferRequiresAFreeUserAndAvailablePlansAndOnlyShowsOnce -only-testing:Journeys) ;;
    *) exit 2 ;;
esac
if [[ -n "${QA_RESULTS:-}" ]]; then
    [[ "$QA_RESULTS" == /* ]] || { echo "Use an absolute path for QA_RESULTS" >&2; exit 2; }
    cases+=(-resultBundlePath "$QA_RESULTS")
fi
node "$checks/fixture.mjs" test -project MacroScan.xcodeproj -scheme MacroScan -configuration Debug \
    -destination "id=$sim" -derivedDataPath "$TEST_WORKSPACE/DerivedData" \
    -collect-test-diagnostics never -parallel-testing-enabled NO "${cases[@]}"
