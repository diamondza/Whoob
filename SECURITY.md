# Security Policy

## Reporting a vulnerability
Please report security issues **privately** — do not open a public issue.

- Use GitHub's **"Report a vulnerability"** (Security → Advisories) on this repository.

Include steps to reproduce and the impact. We aim to acknowledge within a few days.

## Scope notes
- **Local-first.** Health data is computed and stored on the user's device. Nothing leaves the device unless the
  user turns on an optional feature (encrypted sync, the AI coach, Apple Health / export).
- **Encrypted sync is zero-knowledge.** The optional backend (`e2ee-backend/`) stores only end-to-end-encrypted
  blobs and never sees plaintext or keys. The key is derived on the device from the user's recovery phrase
  (Argon2id); losing the phrase means the data is unrecoverable by design (no server-side key escrow).
- **Cryptography** uses standard libsodium primitives (Argon2id, XChaCha20-Poly1305, Ed25519/X25519). Please report
  any misuse of these primitives, nonce reuse, or key-handling issues.
- **AI coach.** Off until the user supplies their own provider API key and accepts a data-sharing disclosure. The key
  is kept in the iOS Keychain; requests go directly from the device to the provider the user chose.
- **Strap commands.** Every BLE write goes through `bleWritePolicy(cmd:intent:)` in
  `whoop-app/WhoopCore/Sources/WhoopUI/WhoopBLE.swift`: a command is sent only for an intent it is explicitly listed
  under, and anything else is blocked. Reports of a path that bypasses this policy or could send an unlisted
  command are in scope.
- Rhythm screening and all metrics are non-diagnostic; medical claims are out of scope.
