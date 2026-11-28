# Third-Party Notices

GenieMax is MIT-licensed (see [LICENSE](LICENSE)). It uses the third-party components below, each under its own
license. Dependencies fetched by a package manager are **not** vendored in this repository; refer to each project
for the authoritative license text.

## Vendored in this repository

### MuscleMap (MIT) — `whoop-app/WhoopCore/Sources/WhoopUI/MMVendor.swift`, `MMFrontPaths.swift`
The SVG path parser/builder, body-part path model and male-front anatomical path data are vendored from
[MuscleMap](https://github.com/melihcolpan/MuscleMap).

```
MIT License

Copyright (c) 2026 Melih Colpan

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

### BIP-39 English wordlist — `whoop-app/WhoopCore/Sources/WhoopCore/BIP39Words.swift`
The standard 2048-word list published with [BIP-0039](https://github.com/bitcoin/bips/blob/master/bip-0039/english.txt).
See BIP-0039 for its terms.

### Gradle Wrapper (Apache-2.0) — `android/gradlew`, `android/gradlew.bat`, `android/gradle/wrapper/`
From the [Gradle](https://github.com/gradle/gradle) project.

## Dependencies (fetched, not vendored)

| Component | Used by | License |
|---|---|---|
| [swift-sodium](https://github.com/jedisct1/swift-sodium) (bundles libsodium) | iOS / macOS (`WhoopCore`) | ISC |
| [lazysodium-java / lazysodium-android](https://github.com/terl/lazysodium-java) | Android (`e2ee-lib`, `app`) | MPL-2.0 |
| [JNA](https://github.com/java-native-access/jna) | Android | Apache-2.0 / LGPL-2.1 (dual) |
| AndroidX (core, activity, lifecycle, credentials), Jetpack Compose | Android `app` | Apache-2.0 |
| Google Identity (`googleid`), `credentials-play-services-auth` | Android `app` (Google sign-in) | Google's terms for these libraries |
| [kotlinx.coroutines](https://github.com/Kotlin/kotlinx.coroutines) | Android | Apache-2.0 |
| [JUnit 4](https://junit.org/junit4/) | Android tests only | EPL-1.0 |
| [JSON-java (org.json)](https://github.com/stleary/JSON-java) | Android tests only | see project (public domain in recent releases) |
| [Wrangler](https://github.com/cloudflare/workers-sdk), `@cloudflare/workers-types` | `e2ee-backend` (dev) | MIT OR Apache-2.0 |
| [TypeScript](https://github.com/microsoft/TypeScript) | `e2ee-backend` (dev) | Apache-2.0 |

> If you believe an attribution is missing or incorrect, please open an issue.
