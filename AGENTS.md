# MacroScan

MacroScan is a native SwiftUI food journal for iPhone. Open the checked-in `MacroScan.xcodeproj` at the repository root. The bundle identifier is `com.smallcactus.MacroScan`. Regenerating the project can discard hand-written Swift, target membership, entitlements and asset catalogs.

Treat `.legacy/` as a reference archive. Exclude it from routine searches and edits unless the user asks about the old client. The archived React Native app, its workspace and its setup instructions do not build the current app.

## Connect the CodexOffload disk on macOS

If a command fails before it starts because the workspace is missing, set the command's working directory to `/` for these checks. The external drive mounts at `/Volumes/SSD`. Its disk image supplies the separate APFS volume `/Volumes/CodexOffload`.

1. Run `diskutil info /Volumes/CodexOffload`. Reuse it if the mount point matches and the repository is readable. Otherwise check `diskutil info /Volumes/SSD` and `test -f /Volumes/SSD/CodexOffload.sparsebundle/Info.plist`. If the SSD is missing, check `diskutil list` and mount the volume named SSD with `diskutil mount SSD` if present. If absent, reconnect the physical drive.
2. Check `hdiutil info` for the exact image path. If detached, run `diskutil image attach /Volumes/SSD/CodexOffload.sparsebundle`. If already attached but unmounted, try `diskutil mount CodexOffload`.
3. If mounting fails after reconnecting the SSD, check the matching image block in `hdiutil info`. Only when all its volumes are unmounted and idle, run `diskutil eject /dev/diskN` using the **whole image device** on the `GUID_partition_scheme` line in that block. Never use the physical SSD or a remembered disk number. Repeat the attach command once. If busy or still failing, report the error. Avoid force, repair, or creating a substitute directory under `/Volumes`.
4. Verify `diskutil info /Volumes/CodexOffload` and check that the volume is writable before editing. Run `git -C /Volumes/CodexOffload/repos/GitHub/macroscan status -sb`. The older `NutriLens` path is a symlink to that checkout.

The disk checkout can have independent changes and history. For SwiftUI work, verify the intended checkout contains `MacroScan.xcodeproj` at its root and check `git log -1 --oneline`. Mounting the disk does not require switching checkouts, resetting files, or syncing branches.

## Commit and push every change

After each change, including documentation and configuration edits, run the relevant checks, commit only the files or hunks for that change, and immediately push the commit to the working branch's remote. Verify that the remote branch contains the commit before starting the next change or reporting completion. Preserve unrelated work. If a push fails, keep the local commit, resolve the issue without force-pushing, and retry. Report any remaining blocker and the unpushed commit hash.

## Product standard

Design is priority #1. Beat Cal AI on every screen and interaction. Use the original MacroScan App Store screenshots as the visual reference. Compare the same user task at the same screen size in both apps. Evaluate hierarchy, legibility, accessibility, motion, time to log a meal, and how easily a person can correct a mistake. Record a specific improvement for each flow before claiming a win.

Maximize paywall conversion through design, positioning, timing and continuous measurement. Make the value immediately visible. Try the highest leverage ideas first, including contextual placements, an instantly recognizable hero, clear benefits, verified social proof, localized savings, a strong trial call to action, polished motion, and a fast purchase path. Change one variable at a time and measure impressions, eligible trial starts, paid conversion, retention, refunds and restore success by cohort. Count users separately from renewals. Use aggregate data. Never send a meal, photo or personal detail as analytics. Only display ratings, rankings, savings and prices that can be substantiated. Respect StoreKit eligibility, the visible close control, billing disclosures and restoration.

- Preserve the current SwiftUI design, Home, Insights and Profile tabs, and Nutrition, Ingredients and Details views. Correct clipping or flicker without changing the visual language.
- Keep the gallery and camera accessible during concurrent scans. Only committed meals change totals. A correction replaces its original entry on the original date. A canceled scan or stale result must never reinsert deleted data.
- The Worker owns model routing, prompts and response schemas. The app sends the chosen mode and renders normalized results. Read service/README.md before changing production settings.

## Start here

1. Read git status and the relevant diffs. Preserve existing work. Use Xcode with the iOS 26 SDK or newer. The deployment target is iOS 16.4. Check installed runtimes and devices with `xcrun simctl list` before creating anything.
2. Build with the MacroScan scheme. The Swift app needs no JavaScript dependencies or CocoaPods. For a Release build, set SIM to a compatible simulator UDID and DD to a temporary build directory. Run `xcodebuild -project MacroScan.xcodeproj -scheme MacroScan -configuration Release -destination "id=$SIM" -derivedDataPath "$DD" build`.
3. Run `bash ReleaseChecks/run.sh "$SIM"` with a booted iPhone simulator and the Ruby xcodeproj gem. It uses a disposable copy and local StoreKit fixtures. Test the release bundle too. Remove temporary builds, test installations, devices and runtimes created for the task when finished. Preserve existing user devices and data.
4. Use Node 22 for `node --test service/test/*.mjs`. Install the Worker dependency with `npm ci --prefix service --ignore-scripts`. Follow `service/README.md` before service work. Keep production data and keys out of tests, the app, logs, git and screenshots. Use public food fixtures and remove test sessions. Keep infrastructure on the authorized free tiers.

## Code map

| Area | Files |
| --- | --- |
| Entry, navigation and scan actions | MacroScan/Views/MacroScanApp.swift |
| Home, Insights, History and weight | MacroScan/Views/HomeView.swift, MacroScan/Views/InsightsView.swift |
| Camera, barcode, selection and meal details | MacroScan/Views/CameraView.swift, MacroScan/Views/CircleToScanView.swift, MacroScan/Views/MealDetailSheet.swift |
| Onboarding, settings and profile | MacroScan/Views/WelcomeOnboardingView.swift, MacroScan/Views/ProfileView.swift |
| Plans, eligibility, restore and paywall | MacroScan/Services/SubscriptionManager.swift, MacroScan/Views/PaywallView.swift |
| Journal, quota, identity and scan requests | MacroScan/Services/JournalStore.swift, MacroScan/Services/MacroScanAPI.swift |
| Reminders, local counters and reviews | MacroScan/Services/Engagement.swift |
| Shared components and models | MacroScan/Components/DesignSystem.swift, MacroScan/Models/Models.swift |
| Verification and access rules | ReleaseChecks/Checks.swift, service/README.md, service/access.mjs, service/test/ |

Keep migration support for existing users. Keep the client, Apple products and server entitlement allowlist consistent. Changes to dashboard campaigns are separate from client releases.

## Required QA for every change

1. Before editing, capture the current behavior and enumerate every variation of each feature being added or changed. Include every relevant combination of device class, OS, appearance, accessibility, locale, keyboard, data state, plan, permission, connectivity, success, error, cancellation, interruption and retry. Include long names, zero and missing goals, overages, midnight, relaunch, backgrounding, rapid taps, dismissals and reversed gestures.
2. Test every variation. Walk through fresh install, returning guest and Apple sign-in, onboarding, camera allow and deny, gallery single and batch, typed meals, masks, scans finishing out of order, corrections, delete, goals, weekly trends, History filters, consent withdrawal, purchase, restore and account deletion with disposable data. Test monthly, yearly, legacy, eligible, ineligible, unavailable, interrupted and pending purchases in StoreKit sandbox. Never make real purchases for QA.
3. Record each changed animation in the running app. Capture simulator video with xcrun simctl io "$SIM" recordVideo --codec=h264 "$VIDEO" and stop with SIGINT. Decode every frame in presentation order with ffmpeg -i "$VIDEO" -fps_mode passthrough "$FRAMES/%06d.png". Watch each sequence frame by frame at full resolution and at normal speed. Inspect the first and final frames, swipes in both directions, mid-gesture cancellation, consecutive actions, and re-entry. Check for clipping, opacity gaps, flicker, layout jumps, premature resets, wrong page offsets and dropped transitions. A swipe between nutrient pages must never replay the entrance. Repeat with Reduce Motion.
4. Log build, device, scenario, expected and observed behavior, screenshots, recording, frame ranges inspected and regression results. Repair defects and rerun affected paths. Declare missing coverage explicitly. A successful build or a static screenshot alone cannot establish motion quality. Keep unverified claims and unfinished work out of release notes.
5. Before release verify real hardware, StoreKit sandbox, signing, service health, privacy labels, screenshots, support URLs, and Apple review notes. Verify the system camera permission prompt appears directly. Never relist the old broken build. Keep Apple submission, approval, release and Superwall campaign activation distinct.
