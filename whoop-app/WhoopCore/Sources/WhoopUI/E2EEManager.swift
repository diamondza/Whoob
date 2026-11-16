import Foundation
import WhoopCore
#if os(iOS)
import AuthenticationServices
import UIKit
#endif

// On-device E2EE enrollment + recovery (PLAN-E2EE-SYNC.md P3). No backend yet — the encrypted Envelope is written
// to a local file (`FileEnvelopeStore`) to SIMULATE the cloud. P4 swaps in a Cloudflare-backed EnvelopeStore with
// the same interface; the manager and the whole flow are unchanged.

/// EnvelopeStore backed by a protected on-disk JSON file per account (the local stand-in for the cloud blob).
public final class FileEnvelopeStore: EnvelopeStore {
  private let dir: URL
  public init() {
    let fm = FileManager.default
    dir = (try? fm.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true))
      ?? fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
  }
  private func url(_ account: String) -> URL { dir.appendingPathComponent("e2ee_envelope_\(account).json") }
  public func loadEnvelope(account: String) -> E2EESync.Envelope? {
    (try? Data(contentsOf: url(account))).flatMap { try? JSONDecoder().decode(E2EESync.Envelope.self, from: $0) }
  }
  @discardableResult
  public func saveEnvelope(_ env: E2EESync.Envelope, account: String) -> Bool {
    guard let d = try? JSONEncoder().encode(env) else { return false }
    do {
      #if os(iOS)
      try d.write(to: url(account), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
      #else
      try d.write(to: url(account), options: [.atomic])
      #endif
      return true
    } catch { return false }
  }
  public func deleteEnvelope(account: String) { try? FileManager.default.removeItem(at: url(account)) }
}

/// Identity = WHO the user is (login). Separate from the encryption key (the recovery/device secrets).
public struct E2EEAuth: Equatable { public let provider: String; public let subject: String }

@MainActor
public final class E2EEManager: NSObject, ObservableObject {
  public enum Status: Equatable { case signedOut, signedIn, enrolled }

  @Published public private(set) var status: Status = .signedOut
  @Published public private(set) var identity: E2EEVault.Identity? = nil
  @Published public private(set) var recoverySaved: Bool = false
  @Published public private(set) var pendingRecoveryPhrase: String? = nil   // shown ONCE, right after enrollment
  @Published public private(set) var lastError: String? = nil
  @Published public private(set) var lastVerifyOK: Bool? = nil

  // Cloud sync (P4 backend). `workerBaseURL` = the deployed Cloudflare Worker; `idToken` = the OAuth id-token (JWT)
  // the Worker verifies. Sync is only possible with a real OAuth sign-in (not the local-only identity) + a URL.
  /// Default sync backend placeholder. Deployer/self-hosted builds should override it with their own Worker URL.
  /// Not a secret (auth = OAuth + E2EE).
  public static let defaultWorkerURL = "https://your-worker.example.workers.dev"
  @Published public var workerBaseURL: String = UserDefaults.standard.string(forKey: "e2ee_worker_url") ?? E2EEManager.defaultWorkerURL {
    didSet { UserDefaults.standard.set(workerBaseURL, forKey: "e2ee_worker_url") }
  }
  @Published public private(set) var syncResult: SyncResult? = nil
  @Published public private(set) var syncing = false
  private var idToken: String? = nil
  private var refreshContinuation: CheckedContinuation<Bool, Never>? = nil

  /// Is the captured OAuth id-token still valid (not within the refresh skew of expiry)?
  public var tokenFresh: Bool {
    guard let t = idToken else { return false }
    return JWTToken.isFresh(t, now: Date().timeIntervalSince1970)
  }

  private let store: FileEnvelopeStore
  private let snapshot: () -> Data?
  private let restore: (Data) -> Bool
  private let now: () -> Double
  /// Fired AFTER any sign-in or sign-out persists/clears the identity, so the app's data gate (WhoopBLE) can
  /// lock/unlock to match. Wired by the view that owns the WhoopBLE reference.
  public var onGateChange: (() -> Void)? = nil

  /// `snapshot`/`restore` bridge to WhoopBLE (the account's PersistedState JSON). `now` is injected for testability.
  public init(store: FileEnvelopeStore = FileEnvelopeStore(),
              snapshot: @escaping () -> Data?,
              restore: @escaping (Data) -> Bool,
              now: @escaping () -> Double = { Date().timeIntervalSince1970 }) {
    self.store = store; self.snapshot = snapshot; self.restore = restore; self.now = now
    super.init()
    loadPersistedIdentity()
  }

  // MARK: identity

  /// Local-only identity (no external OAuth) — uses the stable device id as the subject. Lets the full E2EE flow
  /// run on-device today without the Sign-in-with-Apple capability (used in Demo / before the entitlement is on).
  public func signInLocal() {
    completeSignIn(E2EEAuth(provider: "device", subject: WhoopBLE.e2eeDeviceID))
  }

  private func completeSignIn(_ auth: E2EEAuth, email: String? = nil) {
    let id = E2EEVault.Identity(accountId: E2EEVault.makeAccountId(provider: auth.provider, subject: auth.subject),
                               provider: auth.provider, deviceId: WhoopBLE.e2eeDeviceID)
    identity = id
    persistIdentity(id)
    if let e = email, !e.isEmpty {                  // remember the sign-in email LOCALLY (never uploaded) so the Device card can show which account owns which strap. Apple only returns it on first sign-in → keep the stored one when nil.
      UserDefaults.standard.set(e, forKey: "app_login_email_\(id.accountId)")
    }
    recoverySaved = UserDefaults.standard.bool(forKey: "e2ee_recovery_saved_\(id.accountId)")
    status = store.loadEnvelope(account: id.accountId) != nil ? .enrolled : .signedIn
    lastError = nil
    onGateChange?()      // identity now persisted → unlock the app's data gate
  }

  // MARK: enrollment / recovery

  /// Generate the data key (wrapped under this device's cached secret + a fresh recovery phrase), encrypt the
  /// current snapshot, and store the envelope. The recovery phrase is surfaced ONCE for the user to write down.
  public func enroll() {
    guard let id = identity else { lastError = "Sign in first."; return }
    guard let snap = snapshot() else { lastError = "No data to protect yet."; return }
    let deviceSecret = E2EEVault.newDeviceSecret()
    let phrase = E2EESync.newRecoveryPhrase(words: 12)
    do {
      let env = try E2EEVault.enroll(snapshot: snap, deviceId: id.deviceId, updatedAt: now(),
                                     deviceSecret: deviceSecret, recoveryPhrase: phrase, v: 2)   // production = Argon2id
      // Cache the device secret FIRST, then store the envelope. Only mark enrolled if the envelope durably saved —
      // otherwise the just-generated key + the shown-once phrase would be lost (silent total data loss).
      Keychain.setSecret(deviceSecret, for: deviceSecretKey(id))
      guard store.saveEnvelope(env, account: id.accountId) else {
        Keychain.clearSecret(deviceSecretKey(id))
        lastError = "Couldn't save your encrypted data — not enrolled. Try again."
        return
      }
      pendingRecoveryPhrase = phrase
      recoverySaved = false
      UserDefaults.standard.set(false, forKey: "e2ee_recovery_saved_\(id.accountId)")
      status = .enrolled
      E2EEWatermarks.bumpLocal(account: id.accountId, deviceId: id.deviceId)   // stamp v0 (backend-independent)
      lastError = nil
    } catch { lastError = "Enrollment failed: \(error)" }
  }

  /// Reset the recovery phrase to a fresh one and show it. The recovery phrase is NEVER stored (so the old one can't
  /// be re-displayed), but as long as THIS device can still decrypt (its cached secret unwraps the data-key) we can
  /// wrap a NEW recovery phrase onto the SAME data-key. This is the "I forgot to write it down" recovery — available
  /// any time while enrolled. The OLD phrase stops working (its wrap is replaced).
  public func regenerateRecoveryPhrase() {
    guard let id = identity, status == .enrolled,
          let prev = store.loadEnvelope(account: id.accountId),
          let secret = Keychain.getSecret(deviceSecretKey(id)) else {
      lastError = "Can't show the recovery phrase right now (this device's key is unavailable)."; return
    }
    let phrase = E2EESync.newRecoveryPhrase(words: 12)
    do {
      let env = try E2EESync.rewrap(prev, unlock: E2EEVault.deviceLabel(id.deviceId), with: secret,
                                    add: E2EEVault.recoveryLabel, secret: E2EEVault.normalizeRecovery(phrase))
      guard store.saveEnvelope(env, account: id.accountId) else { lastError = "Couldn't save. Try again."; return }
      pendingRecoveryPhrase = phrase
      recoverySaved = false                                            // must re-confirm the NEW phrase
      UserDefaults.standard.set(false, forKey: "e2ee_recovery_saved_\(id.accountId)")
      lastError = nil
    } catch { lastError = "Couldn't reset the phrase: \(error)" }
  }

  /// The user confirms they have written down the recovery phrase (gate before we stop showing it).
  public func confirmRecoverySaved() {
    guard let id = identity else { return }
    recoverySaved = true
    pendingRecoveryPhrase = nil
    UserDefaults.standard.set(true, forKey: "e2ee_recovery_saved_\(id.accountId)")
  }

  /// Verify this device can still silently decrypt its envelope (round-trip check).
  public func verifyDeviceUnlock() {
    guard let id = identity, let env = store.loadEnvelope(account: id.accountId),
          let secret = Keychain.getSecret(deviceSecretKey(id)) else { lastVerifyOK = false; return }
    lastVerifyOK = (try? E2EEVault.unlock(env, deviceId: id.deviceId, deviceSecret: secret)) != nil
  }

  /// Simulate a fresh install recovering with ONLY the recovery phrase: decrypt the stored envelope and restore
  /// the snapshot into local state. Proves the phrase is a real, sufficient backup.
  @discardableResult
  public func restoreWithRecovery(phrase: String) -> Bool {
    guard let id = identity, let env = store.loadEnvelope(account: id.accountId) else { lastError = "No envelope."; return false }
    do {
      let data = try E2EEVault.unlockWithRecovery(env, phrase: phrase.trimmingCharacters(in: .whitespacesAndNewlines))
      let ok = restore(data)
      lastVerifyOK = ok
      if !ok { lastError = "Decrypted, but snapshot couldn't be applied." }
      return ok
    } catch { lastError = "Wrong recovery phrase."; lastVerifyOK = false; return false }
  }

  /// Re-encrypt the current snapshot as a new version under the SAME data-key (call after local data changes;
  /// P4 uploads the result). Keeps the device + recovery wraps valid — only the blob changes.
  /// Returns false (and sets `lastError`) on any failure so callers never assume a silent success.
  @discardableResult
  public func resync() -> Bool {
    guard let id = identity, status == .enrolled else { return false }       // not enrolled = nothing to do (no error)
    guard let snap = snapshot(), let prev = store.loadEnvelope(account: id.accountId) else {
      lastError = "Sync skipped: local data or envelope unavailable."; return false
    }
    guard let secret = Keychain.getSecret(deviceSecretKey(id)) else {
      // Don't diverge silently — the device key is temporarily unreadable (locked) or evicted; surface it.
      lastError = "Sync skipped: device key unavailable (device locked?). Will retry."; return false
    }
    do {
      let env = try E2EESync.reseal(prev, unlock: E2EEVault.deviceLabel(id.deviceId), secret: secret,
                                    newSnapshot: snap, updatedAt: now(), device: id.deviceId)
      guard store.saveEnvelope(env, account: id.accountId) else { lastError = "Sync save failed. Will retry."; return false }
      E2EEWatermarks.bumpLocal(account: id.accountId, deviceId: id.deviceId)   // local data changed → new version
      lastError = nil; return true
    } catch { lastError = "Resync failed: \(error)"; return false }
  }

  // MARK: cloud sync (P4)

  /// Enrolled with a REAL provider + a valid https URL. The id-token is NOT required here — it's memory-only and
  /// lost on relaunch; `syncNow` refreshes it (Google = silent via the stored refresh token; Apple = re-auth).
  public var canSync: Bool {
    status == .enrolled && identity?.provider != "device"
      && URL(string: workerBaseURL)?.scheme?.lowercased() == "https"   // never send the bearer token over http
  }
  /// Whether a fresh-sign-in affordance should show (the token is gone/expired and a refresh would need re-auth).
  public var needsReSignIn: Bool { status == .enrolled && identity?.provider != "device" && !tokenFresh }

  private func makeCoordinator() -> E2EESyncCoordinator? {
    guard let id = identity, let url = URL(string: workerBaseURL) else { return nil }
    let provider = id.provider, token = idToken
    let cfg = E2EESyncConfig(baseURL: url, authToken: { token.map { (token: $0, provider: provider) } })
    return E2EESyncCoordinator(client: E2EESyncClient(cfg: cfg), store: store, account: id.accountId, deviceId: id.deviceId,
                               deviceSecret: { [weak self] in self.flatMap { Keychain.getSecret($0.deviceSecretKey(id)) } },
                               restore: restore)
  }

  /// Run one sync round against the deployed Worker. Refreshes the OAuth id-token first if it's expired (re-runs
  /// Sign in with Apple — usually silent if recently authorized). Note: fully-silent BACKGROUND refresh needs the
  /// server-side authorization-code→refresh-token exchange (an Apple .p8 client secret on the Worker) — not done here.
  public func syncNow() async {
    guard status == .enrolled, let id = identity, id.provider != "device" else {
      syncResult = .failed("Sign in (Apple or Google) and protect your data first."); return
    }
    guard URL(string: workerBaseURL)?.scheme?.lowercased() == "https" else {
      syncResult = .failed("Enter your sync server URL above (https://…) first."); return
    }
    syncing = true; defer { syncing = false }
    if !tokenFresh {
      let ok = await refreshCurrentProviderToken()
      guard ok, tokenFresh else {
        syncResult = .failed("Couldn't refresh your sign-in — tap “Sign in again” below, then Sync now."); return
      }
    }
    guard let coord = makeCoordinator() else { syncResult = .failed("Sync setup incomplete."); return }   // built with the FRESH token
    await coord.syncNow()
    syncResult = coord.lastResult
  }

  /// Re-acquire a fresh id-token without re-enrolling (used when the memory-only token was lost on relaunch).
  public func reSignIn() async {
    #if os(iOS)
    switch identity?.provider {
    case "google": await signInWithGoogle()
    case "apple":  signInWithApple()
    default: break
    }
    #endif
  }

  /// Refresh the id-token using whichever provider signed in. Apple = re-run the authorization (may show UI);
  /// Google = a silent refresh-token POST (no UI).
  private func refreshCurrentProviderToken() async -> Bool {
    switch identity?.provider {
    case "apple":  return await refreshAppleToken()
    case "google": return await refreshGoogleToken()
    default:       return false
    }
  }

  /// Silent Google refresh via the stored refresh token (no UI).
  private func refreshGoogleToken() async -> Bool {
    #if os(iOS)
    guard !Self.googleClientID.isEmpty, let rt = Keychain.getSecret("e2ee_google_refresh") else { return false }
    do {
      let t = try await GoogleAuth(clientID: Self.googleClientID).refresh(refreshToken: rt)
      idToken = t.idToken
      if let nrt = t.refreshToken { Keychain.setSecret(nrt, for: "e2ee_google_refresh") }
      return idToken != nil
    } catch { return false }
    #else
    return false
    #endif
  }

  /// Re-run Sign in with Apple to obtain a fresh id-token, bridged to async. Returns whether a token was obtained.
  private func refreshAppleToken() async -> Bool {
    #if os(iOS)
    guard refreshContinuation == nil else { return false }   // a refresh is already in flight — don't orphan it
    return await withCheckedContinuation { cont in refreshContinuation = cont; signInWithApple() }
    #else
    return false
    #endif
  }

  /// L1 sign-out (the login-gate "lock"): drop the app-login identity so the data gate LOCKS and data hides.
  /// KEEPS the encrypted envelope, this device's key, and the account link — so signing back in restores everything
  /// (including cloud backup). Use `signOutAndWipeLocalEnvelope` for a full destructive reset instead.
  public func signOut() {
    identity = nil; status = .signedOut; pendingRecoveryPhrase = nil; lastVerifyOK = nil; idToken = nil
    UserDefaults.standard.removeObject(forKey: "e2ee_identity")
    onGateChange?()      // identity cleared → lock the data gate (hide data); envelope/key/link kept for re-sign-in
  }

  public func signOutAndWipeLocalEnvelope() {
    if let id = identity { store.deleteEnvelope(account: id.accountId); Keychain.clearSecret(deviceSecretKey(id)) }
    identity = nil; status = .signedOut; pendingRecoveryPhrase = nil; lastVerifyOK = nil; idToken = nil
    Keychain.clearSecret("e2ee_google_refresh")
    UserDefaults.standard.removeObject(forKey: "e2ee_identity")
    onGateChange?()      // identity cleared → lock the app's data gate (hide data)
  }

  /// 5.1.1(v) full account deletion: deletes the cloud-stored encrypted blob (best-effort), wipes this device's
  /// envelope + device key + OAuth tokens, and clears the sign-in identity so the data gate locks. The caller also
  /// erases local health data via WhoopBLE.deleteCurrentAccountCompletely().
  public func deleteAccountEverywhere() async {
    if let id = identity, let url = URL(string: workerBaseURL), let token = idToken {
      let provider = id.provider
      let cfg = E2EESyncConfig(baseURL: url, authToken: { (token: token, provider: provider) })
      try? await E2EESyncClient(cfg: cfg).deleteAccount()   // remove cloud ciphertext (network failure must not block local wipe)
    }
    if let id = identity { store.deleteEnvelope(account: id.accountId); Keychain.clearSecret(deviceSecretKey(id)) }
    identity = nil; status = .signedOut; pendingRecoveryPhrase = nil; lastVerifyOK = nil; idToken = nil
    Keychain.clearSecret("e2ee_google_refresh")
    UserDefaults.standard.removeObject(forKey: "e2ee_identity")
    onGateChange?()
  }

  // MARK: persistence helpers
  private func deviceSecretKey(_ id: E2EEVault.Identity) -> String { "e2ee_device_secret_\(id.accountId)" }
  private func persistIdentity(_ id: E2EEVault.Identity) {
    if let d = try? JSONEncoder().encode(id) { UserDefaults.standard.set(d, forKey: "e2ee_identity") }
  }
  private func loadPersistedIdentity() {
    guard let d = UserDefaults.standard.data(forKey: "e2ee_identity"),
          let id = try? JSONDecoder().decode(E2EEVault.Identity.self, from: d) else { return }
    identity = id
    recoverySaved = UserDefaults.standard.bool(forKey: "e2ee_recovery_saved_\(id.accountId)")
    status = store.loadEnvelope(account: id.accountId) != nil ? .enrolled : .signedIn
  }

  // MARK: Sign in with Apple (production identity) — compiles without the entitlement; requires the
  // "Sign in with Apple" capability at RUNTIME. Google sign-in plugs into the same `completeSignIn` seam.
  #if os(iOS)
  public func signInWithApple() {
    let req = ASAuthorizationAppleIDProvider().createRequest()
    req.requestedScopes = [.email]                 // stable `user` id + the email (Apple returns it only on FIRST sign-in) so the Device card can show which account this is
    let ctrl = ASAuthorizationController(authorizationRequests: [req])
    ctrl.delegate = self
    ctrl.presentationContextProvider = self
    ctrl.performRequests()
  }

  /// The app's Google OAuth iOS client id (set ONCE by the app owner in Info.plist `GIDClientID`; end users never
  /// supply it). Empty when not configured → the Google button reports it isn't set up.
  static var googleClientID: String { Bundle.main.object(forInfoDictionaryKey: "GIDClientID") as? String ?? "" }

  /// Sign in with Google (PKCE, no SDK). Stores the refresh token for silent re-auth; derives identity from the
  /// id-token's `sub`.
  public func signInWithGoogle() async {
    guard !Self.googleClientID.isEmpty else {
      lastError = "Google sign-in isn't set up yet (add your GIDClientID — see GOOGLE-SIGNIN-SETUP.md)."; return
    }
    do {
      let t = try await GoogleAuth(clientID: Self.googleClientID).signIn()
      guard let sub = JWTToken.subject(t.idToken) else { lastError = "Google sign-in returned an unreadable token."; return }
      idToken = t.idToken
      if let rt = t.refreshToken { Keychain.setSecret(rt, for: "e2ee_google_refresh") }
      completeSignIn(E2EEAuth(provider: "google", subject: sub), email: JWTToken.email(t.idToken))
    } catch { lastError = "Google sign-in failed: \(error.localizedDescription)" }
  }
  #endif
}

#if os(iOS)
extension E2EEManager: ASAuthorizationControllerDelegate, ASAuthorizationControllerPresentationContextProviding {
  public func authorizationController(controller: ASAuthorizationController,
                                      didCompleteWithAuthorization authorization: ASAuthorization) {
    var gotToken = false
    if let cred = authorization.credential as? ASAuthorizationAppleIDCredential {
      idToken = cred.identityToken.flatMap { String(data: $0, encoding: .utf8) }   // JWT for the Worker
      gotToken = idToken != nil
      completeSignIn(E2EEAuth(provider: "apple", subject: cred.user),
                     email: cred.email ?? cred.identityToken.flatMap { String(data: $0, encoding: .utf8) }.flatMap { JWTToken.email($0) })
    }
    refreshContinuation?.resume(returning: gotToken); refreshContinuation = nil
  }
  public func authorizationController(controller: ASAuthorizationController, didCompleteWithError error: Error) {
    lastError = "Sign in with Apple failed: \(error.localizedDescription)"
    refreshContinuation?.resume(returning: false); refreshContinuation = nil
  }
  public func presentationAnchor(for controller: ASAuthorizationController) -> ASPresentationAnchor {
    UIApplication.shared.connectedScenes
      .compactMap { ($0 as? UIWindowScene)?.keyWindow }.first ?? ASPresentationAnchor()
  }
}
#endif
