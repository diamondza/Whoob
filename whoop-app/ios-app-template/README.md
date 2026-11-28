# GenieMax iOS app

The app project is generated with [XcodeGen](https://github.com/yonaskolb/XcodeGen) from `project.yml`. Almost all
code lives in the Swift package [`../WhoopCore`](../WhoopCore) (libraries `WhoopCore` + `WhoopUI`); this folder only
holds the app entry points, the app icons and the Live Activity widget.

## Requirements
- macOS with Xcode 16 or newer, and an iPhone on iOS 16+
- XcodeGen: `brew install xcodegen`
- To run on a device: an Apple Developer account. HealthKit, Sign in with Apple and iCloud need a paid team — if you
  don't have one, remove those entitlements from `project.yml`.

## Build
1. In `project.yml`, set `DEVELOPMENT_TEAM` and change the bundle ids (`com.tata.whooplocal`, `com.tata.whoopdemo`,
   `com.tata.whooplocal.widgets`) and the iCloud container (`iCloud.com.tata.whooplocal`) to your own.
2. Generate and open the project:
   ```bash
   cd whoop-app/ios-app-template
   xcodegen generate
   open WhoopLocal.xcodeproj
   ```
3. Pick a scheme:
   - **WhoopLocal** — the app. Run it on a real iPhone (the Simulator has no Bluetooth).
   - **WhoopDemo** — sample data only (no Bluetooth or Health); runs in the Simulator.

Command-line check without signing:
```bash
xcodebuild -project WhoopLocal.xcodeproj -scheme WhoopDemo \
  -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO build
```

## Optional configuration
- **Encrypted sync** — deploy [`e2ee-backend/`](../../e2ee-backend) and set your Worker URL
  (`E2EEManager.defaultWorkerURL`, or enter it in the app's sync settings).
- **Google sign-in** (for sync) — replace `YOUR_IOS_CLIENT_ID` in `project.yml` (`GIDClientID` and the URL scheme).
- **Admin-only settings** — set the `ADMIN_EMAILS` Info.plist key to a comma-separated list; empty by default.
- **AI coach** — nothing to configure at build time. Each user pastes their own provider key (OpenRouter or
  Anthropic) in Settings; no key ships with the app.

## Pairing a strap
Wear the strap and follow onboarding (**Connect your strap → Scan**). Live heart rate uses the open Bluetooth Heart
Rate service; the full data stream uses the strap's encrypted custom service and needs an iOS Bluetooth bond with
the strap. A strap can be bonded to only one phone at a time — if it connects but no data arrives, remove the strap
under **Settings → Bluetooth** on the other phone.
