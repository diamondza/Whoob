<h1 align="center">GenieMax</h1>

<p align="center">
  <b>An independent, local-first health app for the heart-rate strap you already own.</b><br>
  Recovery, sleep staging, HRV and strain — computed on your phone, from your own data, with no subscription.
</p>

<p align="center">
  <a href="https://github.com/satayutata/geniemax-app/actions/workflows/ci.yml"><img src="https://github.com/satayutata/geniemax-app/actions/workflows/ci.yml/badge.svg" alt="CI"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-MIT-blue.svg" alt="MIT"></a>
  <img src="https://img.shields.io/badge/iOS-16%2B-black.svg" alt="iOS 16+">
  <img src="https://img.shields.io/badge/Android-early-lightgrey.svg" alt="Android: early">
</p>

<p align="center">
  <img src="docs/images/today.png" width="180" alt="Today: recovery and strain">
  <img src="docs/images/sleep.png" width="180" alt="Sleep stages">
  <img src="docs/images/vitals.png" width="180" alt="Vitals">
  <img src="docs/images/chat.png" width="180" alt="AI coach chat">
</p>

> **Not affiliated with WHOOP.** GenieMax is an independent project. It is not affiliated with, endorsed by, or
> connected to WHOOP, Inc. "WHOOP" is a trademark of its owner and is used here only to say which hardware the app
> can read. Use it only with a strap you own.
>
> **Not a medical device.** All metrics, including rhythm screening, are for wellness and education only.

## What it does
GenieMax connects to your strap over Bluetooth, decodes its sensor stream on the phone and turns it into:

- **Recovery, strain and readiness** from heart rate, HRV (RMSSD/SDNN), resting heart rate and respiration, using
  published sports-science models with rolling personal baselines.
- **Sleep** — sleep/wake detection, stages and a hypnogram ([how it works](docs/sleep-wake-detection.md)).
- **Workouts** with heart-rate zones and a Live Activity, **naps**, steps and calories.
- **Optional extras** — Apple Health read/write, meal and body-composition logging, and an **AI coach** that uses
  your own API key (OpenRouter, Anthropic or any OpenAI-compatible endpoint) and only shares what you opt in to.
- **Optional end-to-end-encrypted sync** between devices through a small self-hostable backend that only ever stores
  ciphertext ([design](docs/e2ee-sync.md)).

Everything is computed and stored on the device. Nothing leaves it unless you turn on sync, the AI coach or Apple
Health.

## Compatibility

| | Works today | Not yet |
|---|---|---|
| **Hardware** | WHOOP 5.0 / WHOOP MG straps (Bluetooth) | other wearables |
| **iOS** | iPhone, iOS 16+ | — |
| **Android** | algorithm port, encrypted sync and a diagnostic screen | a full app UI |

## Repository layout

| Path | What's there |
|---|---|
| [`whoop-app/WhoopCore`](whoop-app/WhoopCore) | Swift package: `WhoopCore` (decoding, metrics, scores, E2EE — pure, tested), `WhoopUI` (SwiftUI app + Bluetooth), `WhoopMacCollector` (a macOS command-line developer tool) |
| [`whoop-app/ios-app-template`](whoop-app/ios-app-template) | The iOS app project (XcodeGen), app icons, Live Activity widget |
| [`android`](android) | Kotlin port: `:core` algorithms, `:e2ee-lib`, `:app` |
| [`e2ee-backend`](e2ee-backend) | Zero-knowledge sync backend (Cloudflare Worker + R2 + D1) |
| [`docs`](docs) | Protocol, algorithms, metrics and sync design |

## Quick start

**Run the core test suite (macOS, Xcode 16+):**
```bash
cd whoop-app/WhoopCore
swift test
```

**Build the iOS app** — see [`whoop-app/ios-app-template/README.md`](whoop-app/ios-app-template/README.md)
(XcodeGen; the `WhoopDemo` scheme runs in the Simulator with sample data).

**Android (JDK 17):**
```bash
cd android
./gradlew :core:test
```
More in [`android/README.md`](android/README.md).

**Sync backend (optional)** — see [`e2ee-backend/README.md`](e2ee-backend/README.md) and the
[deploy runbook](e2ee-backend/DEPLOY-RUNBOOK.md).

## Documentation
- [BLE protocol](docs/ble-protocol.md) — frame format, commands and decoding
- [Algorithms](docs/algorithms.md) — the Swift ↔ Kotlin parity contract
- [Metrics spec](docs/metrics-spec.md) and [metrics architecture](docs/metrics-architecture.md)
- [Sleep/wake detection](docs/sleep-wake-detection.md) and [data reliability](docs/data-reliability.md)
- [End-to-end-encrypted sync](docs/e2ee-sync.md)

The analytics engine is also published on its own as [geniemax-core](https://github.com/satayutata/geniemax-core).

## Contributing
Contributions are welcome — please read [CONTRIBUTING.md](CONTRIBUTING.md). Golden-vector tests keep the numbers
reproducible on both platforms, and no personal data may be committed. Report security issues privately as described
in [SECURITY.md](SECURITY.md).

## License
[MIT](LICENSE). Third-party components keep their own licenses — see [THIRD-PARTY-NOTICES.md](THIRD-PARTY-NOTICES.md).
