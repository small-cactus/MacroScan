#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
sim=${1:?Pass the UDID of a booted iPhone simulator}
node --test service/test/*.mjs
bash ReleaseChecks/run.sh "$sim"
build=$(mktemp -d)
trap 'rm -rf -- "$build"' EXIT
xcodebuild -project MacroScan.xcodeproj -scheme MacroScan -configuration Release \
    -destination "id=$sim" -derivedDataPath "$build" build
