# MacroScan

MacroScan is a native SwiftUI food journal for iPhone. Open [MacroScan.xcodeproj](MacroScan.xcodeproj) in Xcode, select the **MacroScan** scheme and run it on an iPhone or simulator. Use Xcode with the iOS 26 SDK or newer. The deployment target is iOS 16.4.

## Project map

- [MacroScan](MacroScan) contains the shipping Swift sources, asset catalog and app configuration. Start at [MacroScanApp.swift](MacroScan/Views/MacroScanApp.swift).
- [ReleaseChecks](ReleaseChecks) runs a disposable simulator test host with local StoreKit fixtures.
- [service](service/README.md) contains the Cloudflare Worker, scan estimator and local tests. Read its deployment notes before working on the backend.

## Checks

Run the Swift checks with a booted iPhone simulator and the Ruby `xcodeproj` gem. Run the service tests with Node 22.

```sh
xcrun simctl list devices booted
bash ReleaseChecks/run.sh "$SIM"  # Set SIM to the booted iPhone UDID first.
npm ci --prefix service --ignore-scripts
node --test service/test/*.mjs
```

The [archived React Native client](.legacy/react-native/) is for historical reference. The Swift app builds directly from the root Xcode project without Metro, Expo or CocoaPods.
