# Contributing to GenieMax

Thanks for your interest! GenieMax is an independent, local-first BLE health reader (iOS + Android) with an
optional zero-knowledge sync backend. It is MIT-licensed.

## Ground rules
- **Parity is the bar.** The algorithms are deterministic and pinned by golden-vector tests on both platforms. Keep
  `swift test` and `./gradlew :core:test` green — a change that alters a golden value must update the fixture
  *with justification*, never silently, and Swift and Kotlin must stay in parity.
- **No personal data, ever.** Don't commit real health records, captures (`btsnoop*.log`), screenshots with real
  data, API keys, tokens, account ids, device serials or identifiers. Test fixtures must be synthetic or
  time-shifted and de-identified.
- **Strap safety.** On iOS every write to a strap goes through `bleWritePolicy(cmd:intent:)` in `WhoopBLE.swift`;
  a new command needs an explicit (command, intent) entry and a justification in the PR. Never add firmware/DFU,
  erase or other destructive commands on any platform.
- **Interoperability only.** Work only with devices you own. Don't add anything that circumvents payments or
  subscriptions of any service, and don't commit third-party firmware or copyrighted assets.
- **Small, focused PRs.** Match the surrounding style and explain *why* in the description.

## Workflow
1. Fork and branch from `main`.
2. Run the tests for what you touched:
   - iOS / macOS core: `cd whoop-app/WhoopCore && swift test`
   - Android core: `cd android && ./gradlew :core:test`
3. Open a PR. CI runs the Swift suite, the Android core tests and a secret scan.

## Reporting issues
Use GitHub Issues. For anything security-sensitive, follow [SECURITY.md](SECURITY.md) instead of a public issue.
Please follow the [Code of Conduct](CODE_OF_CONDUCT.md).

This is wellness/experimental software, not a medical device. By contributing you agree that your contributions are
licensed under the project's [MIT License](LICENSE).
