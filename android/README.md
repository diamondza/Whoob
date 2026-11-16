# GenieMax for Android (early)

Android is behind iOS. What exists today:

- **`:core`** — Kotlin port of the WhoopCore algorithms (frame codec + decoding, HRV, sleep staging, recovery and
  scores, nap detection, AF screening, physiology). Pinned to the Swift implementation by golden-vector parity tests
  (`fixtures/golden/`) — see [`docs/algorithms.md`](../docs/algorithms.md).
- **`:e2ee-lib`** — the end-to-end-encrypted sync envelope and vault, byte-compatible with iOS for both key-derivation
  versions (v1 HKDF, v2 Argon2id). Design: [`docs/e2ee-sync.md`](../docs/e2ee-sync.md).
- **`:app`** — a Bluetooth foreground service, Google sign-in + encrypted sync (`SyncEngine`, same backend as iOS)
  and a diagnostic screen. There is no full app UI yet.

## Build and test
Requires JDK 17.
```bash
cd android
./gradlew :core:test          # algorithm parity tests (JDK only)
./gradlew :app:assembleDebug  # needs the Android SDK (set sdk.dir in local.properties)
```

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

## Still to do
- A full app UI (today: a diagnostic screen).
- Harden the device-secret store with the Android Keystore.
