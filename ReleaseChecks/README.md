# Running the iPhone checks

Use Xcode with the iOS 26 SDK, the Ruby xcodeproj gem, Node 22 and a booted iPhone simulator. Run from the root of the Swift checkout. The temporary host has a random bundle ID, a separate keychain service, local StoreKit products and a loopback HTTP endpoint. The original Xcode project stays untouched. Use a trusted local machine.

```bash
xcrun simctl list devices booted
export SIM="the-booted-iphone-udid"
# Optional absolute path to the checksum-pinned offline export from service/README.md
export SCAN_EXPORT="/absolute/path/to/worker.mjs"
QA_RESULTS="$PWD/../MealChecks-$(uuidgen).xcresult" bash ReleaseChecks/full.sh "$SIM"
```

The full command runs the service checks, hosted XCTest and XCUITest, then compiles the Release scheme. With the pinned export, simulated uploads use the Worker input validator. One test carries an oriented JPEG from the iOS decoder through the Worker estimator and back into a journal preview. Only the provider reply for that test is synthetic. Without the export, the iOS fixture supplies responses and the export-dependent Node checks skip. No API keys are required. Use a new absolute path for each optional result bundle.

For faster runs use `bash ReleaseChecks/run.sh "$SIM" --unit` or `bash ReleaseChecks/run.sh "$SIM" --ui`. The UI suite taps the camera, checks shutter recovery after failure, edits a portion, handles rejection, waits for automatic logging, verifies Undo and examines ingredients at different text sizes. The disposable test project replaces the camera hardware boundary with a bundled image. The normal simulator camera stays black. A known breakfast and a 2,000-calorie goal make the preview math repeatable.

Run `bash ReleaseChecks/run.sh --photos --ui` for both gallery entry points. It creates an isolated compact simulator, adds the bundled bowl to Photos, runs the UI suite and removes that simulator on exit. The picker tests are excluded when using an existing simulator. This prevents selection or modification of personal media. The picker accessibility identifiers are specific to iOS 26.5.

Inspect the saved result in Xcode for the screenshots. The fixture serves predetermined food data, including deliberately malformed and interrupted responses. Never use the timings, portion estimates or correction results as measurements of real model performance.

## Before shipping

On physical iPhones verify first-run permission, denial and recovery, lens selection, focus, flash, barcode recognition, interruption during shutter release and photo orientation. Repeat gallery selection from both entry points with HEIC, iCloud-only photos, a canceled download and a failed download. Check VoiceOver, Reduce Motion, supported locales, the oldest supported iOS release, and legibility under real lighting. Compare weighed portions and labels to the actual deployed model in all three modes. Use disposable test accounts to verify Apple identity, quota renewal and StoreKit sandbox purchases, pending transactions and restoration.
