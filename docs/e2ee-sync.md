# E2EE cross-platform cloud sync — Research + Decision (2026-06-15)

_Goal: scale to **100k–1M users**, support **iOS + Android**, and give users a **privacy guarantee** ("even we
can't read your data"). This decides the storage/sync architecture. Context: app currently stores **per-account
JSON blobs locally** (`whoop_state_<id>.json` + transient files); no real cloud (Firebase is debug-only). The
[[whoop-legal-tos-research]] pivot (drop WHOOP-RE framing → generic BLE) is a PREREQUISITE to mass scale; this doc
is the layer underneath._

## 0. The decision (TL;DR)
**Build End-to-End-Encrypted (zero-knowledge) blob sync on a thin cross-platform backend.** The privacy the user
wants comes from the PATTERN — *the server only ever holds ciphertext* — not from CloudKit. Concretely:
- **Crypto:** libsodium (swift-sodium on iOS, kotlin-multiplatform-libsodium on Android) — **Argon2id** KDF +
  **XChaCha20-Poly1305** (or native AES-256-GCM). Encrypt the JSON snapshot on-device before upload.
- **Backend:** **Cloudflare** (R2 for the encrypted blobs — *zero egress fees*; D1/KV for metadata; Workers for a
  tiny auth+sync API). Alt: **Supabase** (Postgres + Storage + Auth) if you want managed auth/SQL faster.
- **Identity:** email or Sign-in-with-Apple/Google for the ACCOUNT; a **separate passphrase** derives the E2EE key
  (so the OAuth provider/our server can never decrypt).
- **Recovery:** client-generated **recovery phrase** (BIP39-style) wrapping the data key + optional device-keychain
  escrow — the **Apple Advanced Data Protection** model. Hard truth: lose the phrase + all devices ⇒ data is gone
  (that IS the guarantee).
- **Sync/conflict:** per-account encrypted snapshot + a version (Hybrid Logical Clock); **Last-Write-Wins** with our
  existing high-water-mark merge — CRDTs are overkill for a single-user-few-devices model.

## 1. Why NOT the obvious options
| Option | Cross-platform? | Server can read? | Verdict |
|---|---|---|---|
| **CloudKit** (user's earlier idea) | ❌ **iOS/Apple only** | No (good) | **Rejected** — cannot serve Android. The privacy it gives is replicable cross-platform (below). |
| Native per-platform (CloudKit + Google Drive) | ✅ but **iOS↔Android can't share an account** | No | Rejected — fragments into 2 systems; users can't move between platforms. |
| **Plaintext local-first sync engines** (PowerSync / ElectricSQL / Turso / Zero) | ✅ | **YES — they sync to a Postgres/SQLite the server reads** | Rejected for the privacy goal *by default*. Great transport, but NOT zero-knowledge unless YOU encrypt fields first. Can still be the transport layer under E2EE. |
| **⭐ E2EE blob sync on a thin backend** | ✅ all platforms | **No (only ciphertext)** | **CHOSEN** — meets cross-platform + privacy. More engineering; "lost key = lost data". |

Key research fact: the local-first sync engines (PowerSync etc.) replicate **plaintext** to the backend DB — so the
server (and we) can read everything. They do NOT give zero-knowledge on their own; the privacy promise must come
from client-side encryption regardless of which sync engine moves the bytes.

## 2. Architecture (4 layers)
```
┌─ Device (iOS / Android) ───────────────────────────────┐
│ 1. Local-first store  → the JSON we already have (source of truth offline) │
│ 2. Crypto layer       → Argon2id(passphrase)→masterKey ; dataKey (random) wrapped by masterKey │
│                         encrypt(snapshot JSON) = XChaCha20-Poly1305 ciphertext │
│ 3. Sync client        → push/pull ciphertext blob + version(HLC) ; LWW merge │
└──────────────────────────────┬─────────────────────────┘
                               │  (only ciphertext + minimal metadata crosses the wire)
┌─ Thin backend (Cloudflare Workers + R2 + D1) ──────────┐
│ Auth (account id, login)  ·  blob store (R2: encrypted snapshots, versioned)  ·  metadata (D1/KV: │
│ accountId, blobVersion, updatedAt, deviceId)  ·  NO plaintext, NO decryption keys │
└────────────────────────────────────────────────────────┘
```
**Local-first stays the source of truth** — sync is additive (the app already works offline). Cloud = backup +
multi-device.

## 3. Crypto design
- **KDF:** `masterKey = Argon2id(passphrase, salt=accountId, mem≈64MB, iters≈3)` — OWASP-recommended; Bitwarden uses
  Argon2id (was PBKDF2). Salt per-account; never reuse.
- **Key hierarchy (so password change ≠ re-encrypt everything):**
  `passphrase → masterKey → (unwraps) dataKey(random 256-bit) → encrypts the snapshot`.
  Changing the passphrase re-wraps the dataKey only. (Bitwarden's "protected symmetric key" pattern.)
- **Cipher:** **XChaCha20-Poly1305** (libsodium `secretbox`, misuse-resistant nonces) OR **AES-256-GCM** (hardware-
  accelerated on iOS CryptoKit / Android javax.crypto). Either is fine; XChaCha avoids nonce-reuse footguns.
- **What's encrypted:** the whole per-account snapshot blob (profile, history, workouts, sleep, body scans, chat,
  rhythm log…). **What leaks (metadata):** account exists, blob size, updatedAt, device count — minimize + document.
- **At rest device key:** cache `dataKey` in **iOS Keychain / Android Keystore** (hardware-backed, biometric-gated)
  so the user isn't retyping the passphrase each launch.

## 4. Key management & RECOVERY (the hard part)
The whole point: **we never hold the key.** So recovery must be user-held. Model = **Apple Advanced Data Protection**:
- **Recovery phrase:** at signup, generate a client-side BIP39-style phrase (or a 28-char recovery key) that wraps a
  copy of the `dataKey`. User must save it. Lose it + lose all devices ⇒ unrecoverable (Apple/Proton/Bitwarden all
  accept this tradeoff — it's the price of zero-knowledge).
- **Optional escrow (user choice):** stash the wrapped key in iOS Keychain iCloud-sync / Android Block Store so a
  same-platform device restore works without the phrase. Opt-in, clearly labeled.
- **Recovery contacts** (later): a trusted person holds a share (Apple's model) — nice-to-have, not v1.
- **⚠️ Security caveat (ETH Zurich 2024):** in Bitwarden/LastPass/Dashlane, the "zero-knowledge" promise *broke at
  account recovery* because the **server could swap keys** mid-flow. Lesson: **recovery material is generated and
  verified CLIENT-side; the server never mediates a key swap.** Sign the key envelope so a swapped key is detected.
- **Password reset = data loss by design** unless a recovery phrase/escrow exists. Make this LOUD at signup.

## 5. Sync + conflict resolution
- **Unit:** one encrypted snapshot blob per account (start simple). Later: split into a few encrypted "sections"
  (history / workouts / chat) so a small change doesn't re-upload everything.
- **Versioning:** **Hybrid Logical Clock** (timestamp + counter + deviceId) on each blob.
- **Conflict:** **Last-Write-Wins** by HLC — adequate because it's ONE user on a FEW devices (not collaborative
  editing). We already do **high-water-mark merges locally** (live vs record `max()`), which makes LWW safe for the
  accumulator fields. Full **CRDTs are overkill** here (they shine for multi-user concurrent edits).
- **Offline-first:** device works fully offline; sync drains a queue on reconnect. (PowerSync-style, but we own it.)
- **Multi-device race:** rare; on a true concurrent conflict, keep the higher-HLC blob + a one-time "kept the newest
  copy" note. Optionally keep the loser as a recoverable backup blob for N days.

## 6. Backend choice + COST at scale
Encrypted health snapshots are **small and sync infrequently** (a few MB/user, pushed on change / nightly) → cost is
dominated by **storage + egress**, not compute.

| Backend | Fit | ~Cost @100k users | Notes |
|---|---|---|---|
| **⭐ Cloudflare** (R2 + D1 + Workers) | best for blobs | **lowest** — R2 **$0 egress**, $0.015/GB-mo storage; Workers $5 base + cheap/req | Edge, predictable, zero egress = killer for sync. More glue code. |
| **Supabase** (Postgres + Storage + Auth) | fastest to ship | **~$104/mo** (Pro $25 + usage); **no per-request billing** | Managed Auth + SQL metadata + Storage; **EU region** for GDPR; bandwidth overage $0.09/GB is the watch-item. |
| **Firebase** (Firestore + Storage) | works | **~$150–250/mo** @100k (3–5× Supabase on heavy R/W) | Per-op billing → spiky bills; vendor lock-in. |
| **PowerSync + Postgres** | if we want a managed sync engine | mid | Gives offline sync engine; still encrypt blobs ourselves for E2EE. |
| Self-host (Postgres/MinIO) | max control | server + ops + on-call | Only if compliance demands full control. |

**Recommendation:** **Cloudflare R2+D1+Workers** for lowest cost at scale (zero egress is decisive for sync), OR
**Supabase (EU)** if you want managed auth + faster delivery and accept ~$100–300/mo. Both store **only ciphertext**.
Rough storage at 100k×5MB ≈ **500 GB ≈ $7.5/mo on R2**; bandwidth on R2 = **$0**. So the backend is cheap; the cost is
*engineering*, not hosting.

## 7. GDPR / PDPA (health data at scale)
- Health data = **special-category** (GDPR Art 9) → need **explicit consent** + a lawful basis; minimize collection.
- **E2EE is the strongest posture:** we process **only ciphertext** → effectively pseudonymized/unreadable to us.
  Research finding: with E2EE, a server breach has **"no impact on rights" → breach notification generally not
  required** (the ICO/Art 34 risk-based exemption). Huge liability reduction vs holding plaintext for 100k people.
- **Controller/Processor (Art 32):** we're still the controller; encryption is the named safeguard. Sign a **DPA**
  with the backend (Cloudflare/Supabase both offer one). **Host in the EU** (Supabase EU region / R2 jurisdiction).
- **Right to erasure:** trivial — delete the ciphertext blob + metadata; since we can't read it anyway, deletion is
  clean. **Data portability:** export the decrypted JSON on-device (we already have it).
- **Don't leak via metadata:** keep server-side metadata to {accountId, version, updatedAt} — no health fields, no
  plaintext filenames.

## 8. Mapping our LOCAL multi-account model
Today: multiple accounts per phone (a dev convenience for 2 straps). For real users, **1 person = 1 account = 1
cloud identity** → fits cleanly. Decision: the **cloud account = the login identity**; the on-device "multi-account"
becomes either (a) multiple cloud logins on one device, or (b) kept purely local for the strap-switch case. Don't
sync every local sub-account to one iCloud-style silo — bind each to its own login.

## 9. Migration path (phased — low risk, ship value early)
1. **P1 Local-first stays** (already done) — no regression.
2. **P2 Crypto layer** (pure, testable): Argon2id + secretbox; encrypt/decrypt the existing snapshot. No network yet.
3. **P3 Account + recovery UX:** signup (email/OAuth + passphrase), generate recovery phrase, keychain/keystore cache.
4. **P4 Sync client + thin backend:** push/pull one ciphertext blob + HLC; LWW. Cloudflare Worker or Supabase.
5. **P5 Multi-device + conflict polish + section-split** for efficiency.
6. **P6 Android app** reuses the SAME crypto+sync (libsodium KMP) — the payoff of choosing E2EE-backend over CloudKit.
Each phase is shippable; P2 can land before any backend exists.

## 10. Risks & mitigations
- **Lost key = lost data** → loud signup warning + recovery phrase + optional escrow. (Inherent to zero-knowledge.)
- **Recovery key-swap attack (ETH Zurich)** → client-generated recovery, signed key envelopes, never server-mediated.
- **Metadata leakage** → minimize server metadata; pad blob sizes if size-fingerprinting matters.
- **Crypto mistakes** → use libsodium high-level APIs (secretbox/pwhash), not raw primitives; get a review.
- **Backend lock-in** → keep the sync API thin + standard (signed blob PUT/GET) so we can move R2↔S3↔Supabase.
- **Legal/ToS still blocks WHOOP-RE mass scale** → the generic-BLE pivot ([[whoop-legal-tos-research]]) must land first.

## 11. Open questions (need your call)
1. **Identity:** email+passphrase, or Sign-in-with-Apple/Google + separate E2EE passphrase? (Recommend the latter for
   UX, with the passphrase strictly for the key.)
2. **Backend:** Cloudflare (cheapest, more glue) vs Supabase (faster, managed, ~$100–300/mo)?
3. **Recovery default:** force a recovery phrase at signup (safer) vs optional (smoother but data-loss risk)?
4. **Section-level vs whole-blob** encryption in v1 (whole-blob is simpler; section later)?

## Sources
- Bitwarden Security White Paper + KDF (Argon2id, protected symmetric key): bitwarden.com/help/bitwarden-security-white-paper, /help/kdf-algorithms, /resources/zero-knowledge-encryption-white-paper
- ETH Zurich "zero-knowledge broke at recovery" (Bitwarden/LastPass/Dashlane): threatroad.substack.com / arxiv 2510.18614
- Apple Advanced Data Protection (recovery key + contacts, tradeoff): apple.com/legal/privacy/data/en/advanced-data-protection, support.apple.com/en-us/108756 / 102651
- libsodium cross-platform (swift-sodium, kotlin-multiplatform-libsodium): doc.libsodium.org, github.com/jedisct1/swift-sodium
- Backend cost @100k: designrevision.com/blog/supabase-pricing, horizon.dev/blog/supabase-vs-firebase-startups, getdeploying.com/cloudflare-vs-supabase, tech-insider.org/supabase-vs-firebase-2026-2
- Sync engines (plaintext) PowerSync/Electric/Turso: powersync.com/blog/electricsql-vs-powersync, electric-sql.com/docs/reference/alternatives, deepwiki.com/tursodatabase/turso
- Conflict resolution (LWW/HLC/version-vector/CRDT): docs.couchbase.com/sync-gateway conflict-resolution, riak conflict-resolution
- GDPR + encryption (breach exemption, special category, Art 32): corporatecomplianceinsights.com/gdpr-data-protection-using-encryption-pseudonymization, chino.io/post/how-to-encrypt-health-data-for-gdpr-hipaa-compliance, thesslstore.com GDPR/HIPAA encryption
- E2EE cross-platform pattern (AES-256-GCM on CryptoKit/javax.crypto/node): dev.to zero-knowledge-e2ee build writeup
