import Foundation
import WhoopCore

// P4 — the device side of cloud sync: a thin HTTP client for the Cloudflare Worker + a coordinator that runs one
// sync round using the pure `SyncEngine`. The server only ever sees the encrypted `Envelope`; decryption happens
// here with the device secret. No backend is wired in the app yet (needs the deployed Worker URL) — this layer is
// build-verified and ready for P5/P6.

/// Where + how to reach the backend. `authToken` returns the current OAuth id-token + provider for the `Authorization`
/// / `X-Auth-Provider` headers (the Worker verifies it and derives the same account id).
public struct E2EESyncConfig {
  public let baseURL: URL
  public let authToken: () async -> (token: String, provider: String)?
  public init(baseURL: URL, authToken: @escaping () async -> (token: String, provider: String)?) {
    self.baseURL = baseURL; self.authToken = authToken
  }
}

public enum SyncResult: Equatable, Sendable {
  case inSync, pushed, pulled
  case conflictResolved(SyncEngine.Winner)
  case needsRecoveryEnrollment   // this device has no wrap slot in the remote envelope → prompt recovery phrase
  case failed(String)
}

/// Low-level Worker client. Returns decoded wire types; throws on transport errors.
public struct E2EESyncClient {
  let cfg: E2EESyncConfig
  let session: URLSession
  public init(cfg: E2EESyncConfig, session: URLSession = .shared) { self.cfg = cfg; self.session = session }

  struct MetaResponse: Decodable { let version: String; let updatedAt: Double; let deviceId: String }
  struct BlobResponse: Decodable { let version: String; let envelope: E2EESync.Envelope }
  struct PutBody: Encodable { let version: String; let envelope: E2EESync.Envelope }

  public enum PutOutcome { case ok, conflict(serverVersion: HLC?) }

  private func request(_ path: String, method: String, body: Data? = nil) async throws -> (Data, HTTPURLResponse) {
    var req = URLRequest(url: cfg.baseURL.appendingPathComponent(path))
    req.httpMethod = method
    guard let auth = await cfg.authToken() else { throw URLError(.userAuthenticationRequired) }
    req.setValue("Bearer \(auth.token)", forHTTPHeaderField: "Authorization")
    req.setValue(auth.provider, forHTTPHeaderField: "X-Auth-Provider")
    if let body { req.httpBody = body; req.setValue("application/json", forHTTPHeaderField: "Content-Type") }
    let (data, resp) = try await session.data(for: req)
    return (data, resp as? HTTPURLResponse ?? HTTPURLResponse())
  }

  /// Server's current version, or nil if the server has no blob (404).
  public func meta() async throws -> HLC? {
    let (data, resp) = try await request("v1/meta", method: "GET")
    if resp.statusCode == 404 { return nil }
    guard resp.statusCode == 200 else { throw URLError(.badServerResponse) }
    return HLC.parse(try JSONDecoder().decode(MetaResponse.self, from: data).version)
  }

  /// Latest ciphertext + version, or nil if none.
  public func getBlob() async throws -> (version: HLC, envelope: E2EESync.Envelope)? {
    let (data, resp) = try await request("v1/blob", method: "GET")
    if resp.statusCode == 404 { return nil }
    guard resp.statusCode == 200 else { throw URLError(.badServerResponse) }
    let r = try JSONDecoder().decode(BlobResponse.self, from: data)
    guard let v = HLC.parse(r.version) else { throw URLError(.cannotParseResponse) }
    return (v, r.envelope)
  }

  /// Upload ciphertext at `version`. 409 → returns the server's newer version so the caller can pull + retry.
  public func putBlob(version: HLC, envelope: E2EESync.Envelope) async throws -> PutOutcome {
    let body = try JSONEncoder().encode(PutBody(version: version.packed, envelope: envelope))
    let (data, resp) = try await request("v1/blob", method: "PUT", body: body)
    if resp.statusCode == 200 { return .ok }
    if resp.statusCode == 409 {
      let sv = (try? JSONDecoder().decode([String: String].self, from: data))?["serverVersion"]
      return .conflict(serverVersion: sv.flatMap(HLC.parse))
    }
    throw URLError(.badServerResponse)
  }

  public func deleteAccount() async throws {
    _ = try await request("v1/account", method: "DELETE")
  }
}

/// Runs ONE sync round: meta → decide → push / pull / resolve-conflict, persisting the local + last-synced HLC
/// watermarks so the next round is correct. LWW whole-blob (P4); section-merge is P5.
@MainActor
public final class E2EESyncCoordinator: ObservableObject {
  @Published public private(set) var lastResult: SyncResult?
  @Published public private(set) var syncing = false

  private let client: E2EESyncClient
  private let store: FileEnvelopeStore
  private let account: String
  private let deviceId: String
  private let deviceSecret: () -> String?      // cached secret from Keychain
  private let restore: (Data) -> Bool          // apply a decrypted snapshot to local state

  public init(client: E2EESyncClient, store: FileEnvelopeStore, account: String, deviceId: String,
              deviceSecret: @escaping () -> String?, restore: @escaping (Data) -> Bool) {
    self.client = client; self.store = store; self.account = account; self.deviceId = deviceId
    self.deviceSecret = deviceSecret; self.restore = restore
  }

  private func loadMarks() -> E2EEWatermarks.Marks { E2EEWatermarks.load(account) }
  private func saveMarks(_ m: E2EEWatermarks.Marks) { E2EEWatermarks.save(m, account) }

  /// Stamp a new LOCAL version after a local change (call from enroll / resync). Monotonic.
  public func bumpLocalVersion() { E2EEWatermarks.bumpLocal(account: account, deviceId: deviceId) }

  /// One sync round. `retriesLeft` guards the 409-replay so a server race re-evaluates instead of looping.
  public func syncNow(retriesLeft: Int = 1) async {
    syncing = true; defer { syncing = false }
    do { try await runRound(retriesLeft: retriesLeft) } catch { lastResult = .failed("\(error)") }
  }

  private func runRound(retriesLeft: Int) async throws {
    let env = store.loadEnvelope(account: account)
    let m = loadMarks()
    // If we hold an envelope but lost its version watermark, DON'T fabricate origin (that always loses LWW and
    // would discard fresh local data). Fail safe and let the user re-enroll/resync.
    if env != nil && m.local == nil {
      lastResult = .failed("Sync paused: local version unknown — re-enroll to resync safely."); return
    }
    let remoteV = try await client.meta()
    let state = SyncEngine.State(local: m.local, remote: remoteV, lastSynced: m.synced)
    switch SyncEngine.decide(state) {
    case .inSync:            lastResult = .inSync
    case .push:             try await push(env, version: m.local, isConflict: false, retriesLeft: retriesLeft)
    case .conflict(.local): try await push(env, version: m.local, isConflict: true,  retriesLeft: retriesLeft)
    case .pull:             try await pull(localEnv: env, backupLocal: false)
    case .conflict(.remote):try await pull(localEnv: env, backupLocal: true)
    }
  }

  // Local wins (or is simply ahead): upload as-is. By construction local.version > remote.version here, so the
  // server accepts it — NO force-bump (which could let a fast clock push stale local over fresh remote). If the
  // server 409s (a third device raced in), re-run a fresh round to RE-DECIDE rather than blindly discarding local.
  private func push(_ env: E2EESync.Envelope?, version: HLC?, isConflict: Bool, retriesLeft: Int) async throws {
    guard let env, let v = version else { lastResult = .failed("nothing to push"); return }
    switch try await client.putBlob(version: v, envelope: env) {
    case .ok:
      var m = loadMarks(); m.local = v; m.synced = v; saveMarks(m)
      lastResult = isConflict ? .conflictResolved(.local) : .pushed
    case .conflict:
      if retriesLeft > 0 { try await runRound(retriesLeft: retriesLeft - 1) }
      else { lastResult = .failed("Sync conflict — will retry later.") }
    }
  }

  // Remote wins (or we have no local edits): adopt the remote snapshot. On a true conflict, back up the local
  // envelope first (the documented LWW loser-backup). If this device has no wrap slot in the remote envelope,
  // surface `.needsRecoveryEnrollment` (don't advance watermarks) so the UI can run the recovery-phrase enrollment.
  private func pull(localEnv: E2EESync.Envelope?, backupLocal: Bool) async throws {
    guard let remote = try await client.getBlob() else { lastResult = .inSync; return }
    guard let secret = deviceSecret() else { lastResult = .failed("Device key unavailable (locked?). Will retry."); return }
    let data: Data
    do { data = try E2EEVault.unlock(remote.envelope, deviceId: deviceId, deviceSecret: secret) }
    catch E2EESync.CryptoError.missingWrap { lastResult = .needsRecoveryEnrollment; return }
    if backupLocal, let local = localEnv { store.saveEnvelope(local, account: "\(account).backup") }
    guard restore(data) else { lastResult = .failed("Couldn't apply the remote snapshot."); return }
    store.saveEnvelope(remote.envelope, account: account)
    var m = loadMarks(); m.local = remote.version; m.synced = remote.version; saveMarks(m)
    lastResult = backupLocal ? .conflictResolved(.remote) : .pulled
  }
}

/// The local + last-synced HLC watermarks, persisted in a FILE beside the envelope (App Support) so they survive
/// together. BACKEND-INDEPENDENT — enroll/resync stamp the local version here without needing a Worker URL. A lost
/// watermark is NEVER fabricated as origin (which would always lose LWW and silently drop fresh local data); the
/// coordinator fails safe instead.
public enum E2EEWatermarks {
  public struct Marks: Codable { public var local: HLC?; public var synced: HLC?; public init(local: HLC? = nil, synced: HLC? = nil) { self.local = local; self.synced = synced } }
  static func url(_ account: String) -> URL {
    let dir = (try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true))
      ?? FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    return dir.appendingPathComponent("e2ee_sync_\(account).json")
  }
  public static func load(_ account: String) -> Marks {
    (try? Data(contentsOf: url(account))).flatMap { try? JSONDecoder().decode(Marks.self, from: $0) } ?? Marks()
  }
  public static func save(_ m: Marks, _ account: String) {
    if let d = try? JSONEncoder().encode(m) { try? d.write(to: url(account), options: .atomic) }
  }
  /// Monotonically advance the local version (call after a local data change). No backend needed.
  public static func bumpLocal(account: String, deviceId: String) {
    var m = load(account)
    m.local = (m.local ?? HLC.origin(node: deviceId)).tick(physicalMillis: Int64(Date().timeIntervalSince1970 * 1000))
    save(m, account)
  }
}
