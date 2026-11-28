# Whoob

Whoob is an independent Android app for WHOOP straps, based on [GenieMax](https://github.com/satayutata/geniemax-app). Today shows live heart rate over Bluetooth alongside recovery, strain, and sleep data from your WHOOP account.

## App source

| Path | Contents |
|---|---|
| [Android app](android/app) | Today, Monitor, Vitals, Trends, Coach, and Bluetooth diagnostics |
| [Android core](android/core) | Kotlin algorithms and Bluetooth packet decoding |
| [WHOOP OAuth broker](whoop-broker) | Go service that keeps the WHOOP client secret outside the app |
| [iOS app](whoop-app) | Upstream Swift app, demo, and WhoopCore package |

## Build the Android app

Install JDK 17 and Android SDK 35. From the repository root, run:

```sh
cd android
./gradlew :app:assembleDebug
```

Open the `android` directory in Android Studio and run the `:app` configuration. On a phone, open **Monitor** and tap **Connect / Scan** to connect a strap. Use **Demo data** to preview the screens on an emulator. See the [Android guide](android/README.md) for tests and WHOOP account setup.

## Privacy and license

- [Whoob Privacy Policy](https://diamondza.github.io/Whoob/privacy.html)
- [App source license](LICENSE) and [third-party notices](THIRD-PARTY-NOTICES.md)
- [Existing website terms](SITE-LICENSE) cover the website files in the repository root and `assets/`.

WHOOP is a trademark of its owner. Whoob is independent and provides data for wellness and education.
