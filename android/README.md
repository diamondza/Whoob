# Whoob for Android

The app shows live heart rate in Today and Monitor. An optional WHOOP account connection adds recovery, strain, sleep, and other records in Today, Vitals, and Trends.

- `:core` contains Kotlin algorithms and Bluetooth packet decoding.
- `:e2ee-lib` implements encrypted sync envelopes compatible with iOS.
- `:app` contains the Android screens, Bluetooth service, and account connection.

## Build and test

Install JDK 17 and Android SDK 35. Set `ANDROID_HOME` or set `sdk.dir` in `android/local.properties`. Run the following commands from the repository root:

```sh
cd android
./gradlew :core:test :e2ee-lib:test :app:testDebugUnitTest :app:assembleDebug
```

The debug APK is at `android/app/build/outputs/apk/debug/app-debug.apk`. Run it on a phone for the strap connection or use **Demo data** on an emulator.

If `:app:mergeDebugJavaResource` reports `VerifyException` on a machine that uses a non-Gregorian calendar, rerun the build with a Gregorian locale for Java:

```sh
JAVA_TOOL_OPTIONS="-Duser.language=en -Duser.country=US -Duser.timezone=UTC" \
  ./gradlew --no-daemon :app:assembleDebug
```

## Connect a WHOOP account in a debug build

1. Set the redirect URI of your WHOOP developer app to `com.tata.whoop://oauth/whoop`.
2. From the repository root, run `zsh whoop-broker/configure.zsh`. The script saves the client ID and secret to `~/.config/geniemax/whoop.env`.
3. With Go 1.22 or newer, run `cd whoop-broker && go run .` in a terminal. Leave the broker running.
4. Connect one Android target through ADB. Run `adb reverse tcp:8791 tcp:8791`. If several targets are connected, add `-s <serial>` after `adb`.
5. Open **Vitals**, tap **Connect WHOOP account**, and approve access in the browser.

The debug app uses the broker on port 8791 by default. A build can use a hosted broker by setting the Gradle property `whoopBrokerUrl` to an HTTPS origin.

## Cross-platform crypto check (JDK only)
An envelope encrypted on iOS decrypts on the JVM — the contract is byte-identical across platforms.

**v1 (HKDF)** — `VerifyInterop.java`:
```
cd android && java VerifyInterop.java
# device-decrypt:   {"hello":"from-ios","hr":72}
# recovery-decrypt: {"hello":"from-ios","hr":72}
```
**v2 (Argon2id)** — `VerifyV2.java` needs libsodium via lazysodium (download the JARs listed in its header from
Maven Central):
```
java -cp "lazysodium-java-5.1.4.jar;jna-5.13.0.jar;jna-platform-5.13.0.jar;resource-loader-2.0.2.jar;slf4j-api-1.7.36.jar;." VerifyV2.java
# v2 device-decrypt:   {"hello":"from-ios-v2","hr":80}
# v2 recovery-decrypt: {"hello":"from-ios-v2","hr":80}
```
`E2EEInteropTest.kt` runs the same checks under JUnit. Argon2id uses the same parameters as iOS
(`E2EESync.argon2idKey`: ops=2, mem=64 MiB, Argon2id13, 16-byte salt).
