import Foundation
import CoreBluetooth
import Combine
import WhoopCore
#if canImport(UIKit)
import UIKit
#endif

/// Observable live state published to SwiftUI.
public struct LiveState: Equatable {
  public var connected = false
  public var deviceName = ""
  public var notifCount = 0
  // device identity / status (which strap + how it's doing) — serial from DIS 0x180A (or adv name), battery 0x180F, fw DIS, RSSI
  public var serial = ""
  public var firmware = ""
  public var hardwareRev = ""        // DIS 0x2A27 (e.g. "WG50_r52") — used for MG/5.0 detection
  public var modelNumber = ""        // DIS 0x2A24
  public var battery = -1            // 0–100; -1 = unknown
  public var rssi = 0                // dBm; 0 = unknown
  public var charging = false        // on the charger (firmware ChargingOn=7 / ChargingOff=8 events)
  // live tier (standard HR 0x180D) + custom HRV
  public var hr: Int?
  public var hrSource: String = ""     // "standard_hr" / "k2_candidate_hr" / "k18_candidate_hr"
  public var rmssd: Double?
  public var hrvSource: String = ""    // "rr" (broadcast) / "ppg" (optical fallback)
  public var hrvQuality: Int?           // PPG fallback quality (% retained PPIs); nil for confirmed RR
  public var sdnn: Double?
  public var sd1: Double?
  public var sd2: Double?
  public var stressSI: Int?
  // full tier (custom service)
  public var tempC: Double?
  public var imuFrames = 0
  public var opticalFrames = 0
  // live-accumulated (I4): day strain + time-in-zone
  public var dayStrain: Double = 0
  public var zoneMinutes: [Double] = [0, 0, 0, 0, 0]
  public var steps: Int = 0          // D6 (IMU step counter)
  public var kcal: Double = 0        // D6 (branched HR calories) — TOTAL tracked (active + resting floor)
  public var activeKcal: Double = 0  // C1: active-only (total − resting floor), the Move-ring-style number
  // D4 — surfaced daily/composite scores (nil until enough history)
  public var readiness: Double?
  public var vo2max: Double?
  public var ctl: Double?, atl: Double?, tsb: Double?
  public var acwr: Double?
  public var alerts: [Alert] = []
  public var peakHR: Int = 0         // D7: highest HR seen this session (for measured-HRmax capture)
  public var sleepDebt: Double = 0   // U4: cumulative need−TST (h)
  public var sri: Double?            // U4: Sleep Regularity Index 0-100
  public var resilience: Double?     // 14-day stress↔recovery balance 0-100
  public var resilienceLevel: String? // Exceptional/Strong/Solid/Adequate/Limited
  public var strainTarget: Double?   // P2: recommended strain from recovery
  public var sleepNeedH: Double?     // P2: dynamic sleep need (h) incl. today's strain
  public var spo2: Double?           // experimental relative SpO₂ trend (k18 RED/IR decode — confirm offsets on device)
  // Monitors (live)
  public var energy: Double = 0      // Body-Battery analog 0-100
  public var stressLevel: Double = 0 // 0-3 (WHOOP-style)
  public var stressLabel: String = "Balanced"
  public var motion: String = "still"  // MotionState raw (still/moving/active) — live movement
  public init() {}
}

/// WhoopBLE — iOS/macOS CoreBluetooth manager. FULL tier via custom service fd4b0001 (uses the OS-level
/// bond the WHOOP app created on this device); LIVE tier via standard HR 0x180D (open, no bond).
/// Decoding reuses WhoopCore (Accum + WhoopDecode + HRV). Ported from WhoopMacCollector.
public final class WhoopBLE: NSObject, ObservableObject, CBCentralManagerDelegate, CBPeripheralDelegate {
  @Published public private(set) var live = LiveState()
  // Settings/config change counter. The per-packet `live` stream republishes ~10×/s via @Published, which forces
  // any `@ObservedObject` view (incl. the Settings sheet) to rebuild and reset its ScrollView mid-scroll. Config
  // setters bump THIS instead of calling `bumpConfig()` directly; because it's @Published it STILL fires
  // objectWillChange for all existing observers, but its dedicated `$configRev` publisher lets SettingsView observe
  // `let ble` (no live-tick rebuilds) and re-render only on config changes via `.onReceive(ble.$configRev)`.
  @Published public var configRev = 0          // public (not private(set)) so SettingsView can observe `$configRev`
  private func bumpConfig() { configRev &+= 1 }
  @Published public private(set) var status = "idle"
  /// WHOOP-style login gate: when LOCKED (no signed-in app identity) the account's data is NOT held in memory —
  /// `state` is empty, BLE ingestion is paused, no files are written — so every screen renders empty until the
  /// user signs in. Source of truth = a PERSISTED app-login identity (`e2ee_identity`), so unlock survives relaunch
  /// (the live OAuth token is only needed for cloud sync, not to unlock). Demo auto-unlocks (see `loadMock`).
  @Published public private(set) var dataUnlocked: Bool = WhoopBLE.hasPersistedIdentity()
  /// Is there a persisted app-login identity? (read statically — independent of any live E2EEManager instance.)
  static func hasPersistedIdentity() -> Bool { UserDefaults.standard.data(forKey: "e2ee_identity") != nil }
  /// Does the active account already have a saved data file ON DISK? Distinguishes an existing user (locked until
  /// sign-in — must NOT be sent through fresh-install onboarding) from a true fresh install. Independent of the
  /// in-memory gate (which is empty while locked, so `historyDays` alone can't tell them apart).
  static func hasStoredAccountData() -> Bool {
    FileManager.default.fileExists(atPath: scopedStateURL(activeAccountID).path)
  }
  /// The persisted app-login identity's account id (provider+sub hash), or nil when signed out.
  static func persistedIdentityAccountId() -> String? {
    guard let d = UserDefaults.standard.data(forKey: "e2ee_identity"),
          let id = try? JSONDecoder().decode(E2EEVault.Identity.self, from: d) else { return nil }
    return id.accountId
  }
  /// The signed-in identity's provider ("apple" | "google" | "device"), or nil when signed out. Drives the Device
  /// account card's backup badge ("Backed up · Apple/Google" vs "This device only · no backup").
  static func persistedIdentityProvider() -> String? {
    guard let d = UserDefaults.standard.data(forKey: "e2ee_identity"),
          let id = try? JSONDecoder().decode(E2EEVault.Identity.self, from: d) else { return nil }
    return id.provider
  }
  /// The sign-in email stored locally for an identity (Google/Apple), or nil. Local-only (never uploaded) — captured
  /// at sign-in so the Device card can show WHICH account a strap belongs to.
  static func emailForIdentity(_ identityAcctId: String) -> String? {
    let e = UserDefaults.standard.string(forKey: "app_login_email_\(identityAcctId)")
    return (e?.isEmpty == false) ? e : nil
  }
  /// The email a local account is signed in with (via its owning identity), or nil for device-only/orphan accounts.
  static func emailForLocalAccount(_ localId: String) -> String? {
    guard let id = identityForLocalAccount(localId) else { return nil }
    return emailForIdentity(id)
  }
  /// Owner/admin emails. The admin sees the deep Settings sections (Lab tools, Local data controls);
  /// regular/public users don't. Set ADMIN_EMAILS in Info.plist to a comma-separated allowlist for Release builds.
  static let adminEmails: Set<String> = {
    guard let raw = Bundle.main.object(forInfoDictionaryKey: "ADMIN_EMAILS") as? String else { return [] }
    return Set(raw.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }.filter { !$0.isEmpty })
  }()
  /// Is the current install/account an admin? TRUE on a Debug/Internal build (the owner's direct-install) OR on a
  /// Release build signed into an allowlisted email. Gates deep/destructive Settings sections away from public users.
  var isAdmin: Bool {
    #if DEBUG
    return true
    #else
    guard let email = WhoopBLE.emailForLocalAccount(WhoopBLE.activeAccountID)?.lowercased() else { return false }
    return WhoopBLE.adminEmails.contains(email)
    #endif
  }
  /// Link map: app-login identity (accountId) → local data-account id. Lets a returning sign-in reopen the right
  /// account, and records which local account an identity adopted on first sign-in (P3, no data loss).
  private static func linkKey(_ identityAcctId: String) -> String { "app_login_link_\(identityAcctId)" }
  static func linkedLocalAccount(_ identityAcctId: String) -> String? {
    guard let id = UserDefaults.standard.string(forKey: linkKey(identityAcctId)),
          loadRegistry().accounts.contains(where: { $0.id == id }) else { return nil }   // ignore a stale/deleted link
    return id
  }
  static func linkIdentity(_ identityAcctId: String, toLocal localId: String) {
    UserDefaults.standard.set(localId, forKey: linkKey(identityAcctId))
  }
  /// Every app-login identity → local-account link on this device (the reverse-lookup source).
  static func allIdentityLinks() -> [String: String] {
    let prefix = "app_login_link_"
    var out: [String: String] = [:]
    for (k, v) in UserDefaults.standard.dictionaryRepresentation() where k.hasPrefix(prefix) {
      if let s = v as? String { out[String(k.dropFirst(prefix.count))] = s }
    }
    return out
  }
  /// Which identity already owns this local account (nil = unlinked: device-only / orphan). Stops a NEW identity
  /// from adopting an account that already belongs to a DIFFERENT identity.
  static func identityForLocalAccount(_ localId: String) -> String? {
    IdentityLink.owner(of: localId, links: allIdentityLinks())
  }
  // multi-strap: every WHOOP this phone has seen + which one the user prefers (connect target). Persisted in UserDefaults.
  @Published public private(set) var knownStraps: [StrapInfo] =
    (UserDefaults.standard.data(forKey: "known_straps").flatMap { try? JSONDecoder().decode([StrapInfo].self, from: $0) }) ?? []
  public private(set) var preferredStrapID: String? = UserDefaults.standard.string(forKey: "preferred_strap")
  private var discoveryMode = false                            // picker scan: collect straps WITHOUT auto-connecting
  public var connectedStrapID: String? { live.connected ? whoop?.identifier.uuidString : nil }
  /// rolling RMSSD trend for charts
  @Published public private(set) var hrvTrend: [HRVPoint] = []
  /// nightly Recovery/Readiness (nil until a sleep night + ≥7-night baseline)
  @Published public private(set) var recovery: RecoveryResult?
  /// Monitors — intraday live series (capped ~180 pts) for the Monitor screens.
  @Published public private(set) var hrSeries: [Double] = []
  @Published public private(set) var stressSeries: [Double] = []
  @Published public private(set) var energySeries: [Double] = []
  /// Live intraday skin-temp / relative-SpO₂ trends (so their charts move in-session, not just daily/overnight).
  @Published public private(set) var tempSeries: [Double] = []
  @Published public private(set) var spo2LiveSeries: [Double] = []
  /// U3 — live workout session
  @Published public private(set) var activeWorkout = false
  @Published public private(set) var workoutPaused = false
  private var workoutPausedAt = 0.0
  @Published public private(set) var workoutElapsed: TimeInterval = 0
  @Published public private(set) var workoutStrain: Double = 0
  @Published public private(set) var workoutLaps: [Lap] = []    // recorded laps/splits (interval rounds + manual Lap)
  private var lapStartTs = 0.0, lapStartDistKm = 0.0, lapStartKcal = 0
  private var lapHRSum = 0, lapHRCount = 0                       // for per-lap avg HR
  public var workouts: [WorkoutSession] { state.workouts }

  // T1b — on-demand Heart Rhythm Check (RR-interval based, NON-diagnostic). See RhythmCheck.swift.
  @Published public private(set) var rhythmCapturing = false
  @Published public private(set) var rhythmBeats = 0                 // clean RR collected this session
  @Published public private(set) var rhythm: RhythmResult?           // last result
  private var rhythmRR: [Double] = []
  private let rhythmTargetBeats = 60                                 // ~45–60 s of beats
  /// Start a fresh rhythm check — collects RR from the live broadcast until `rhythmTargetBeats`.
  public func startRhythmCheck() {
    rhythmRR.removeAll(); rhythmBeats = 0; rhythm = nil; rhythmCapturing = true
  }
  public func cancelRhythmCheck() { rhythmCapturing = false; rhythmRR.removeAll(); rhythmBeats = 0 }

  // MARK: - Passive AFib screening (Apple-IRN-style, NON-diagnostic, opt-in). See AFScreen.swift.
  // Opportunistic background rhythm checks while STILL → per-account log → multi-reading confirmation → one
  // deduped alert. WELLNESS/EXPERIMENTAL only — never a diagnosis; default OFF.
  public struct AFLogEntry: Codable, Equatable { public let ts: Double; public let cat: String; public var meanHR: Int? = nil; public var result: RhythmResult? = nil }
  #if DEBUG
  @Published public var afScreenOptIn = (UserDefaults.standard.object(forKey: "af_screen_optin") as? Bool) ?? true   // Debug/admin: default ON (respected once set)
  #else
  @Published public var afScreenOptIn = (UserDefaults.standard.object(forKey: "af_screen_optin") as? Bool) ?? false  // Release/public: opt-in for the medical-style screen (App-Review-safe; user enables in Settings)
  #endif
  @Published public private(set) var rhythmLog: [AFLogEntry] = []     // recent background checks (active account)
  @Published public private(set) var afOutcome: AFOutcome? = nil      // current screening status (for UI)
  private var lastScreenCheckTS: Double = 0
  private let afScreenMinGapSec: Double = 600                          // ≥10 min between checks (Apple-style cadence)

  public func setAFScreenOptIn(_ on: Bool) {
    afScreenOptIn = on
    UserDefaults.standard.set(on, forKey: "af_screen_optin")
  }

  private var rhythmLogURL: URL {
    FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("rhythmlog_\(WhoopBLE.activeAccountID).json")
  }
  private func saveRhythmLog() {
    guard let d = try? JSONEncoder().encode(rhythmLog) else { return }
    try? d.write(to: rhythmLogURL, options: protectedFileWriteOptions)
  }
  private func loadRhythmLog() {
    guard let d = try? Data(contentsOf: rhythmLogURL), let log = try? JSONDecoder().decode([AFLogEntry].self, from: d) else {
      rhythmLog = []; afOutcome = nil; return
    }
    rhythmLog = log.count > 10 ? Array(log.suffix(10)) : log            // trim any pre-existing oversized log to 10
    recomputeAFOutcome()
  }
  private func recomputeAFOutcome() {
    let irr = RhythmResult.Category.irregular.rawValue
    let valid: Set<String> = [RhythmResult.Category.regular.rawValue,
                              RhythmResult.Category.variable.rawValue, irr]
    let checks = rhythmLog.filter { valid.contains($0.cat) }            // noisy readings are kept in history but NOT counted for AFib
      .map { AFCheck(ts: Date(timeIntervalSince1970: $0.ts), isIrregular: $0.cat == irr) }
    afOutcome = AFScreen.evaluate(checks: checks, now: Date())
  }
  /// Append a completed rhythm reading to the per-account history (incl. noisy, so the user sees every check they ran)
  /// + recompute status. Shared by the background runner and on-demand checks. (Alerts fire only from the runner;
  /// noisy is excluded from the AFib confirmation in `recomputeAFOutcome`.)
  private func recordRhythmCheck(_ r: RhythmResult) {
    guard r.category != .insufficient else { return }                  // an aborted (too-few-beats) reading isn't recorded
    let now = Date().timeIntervalSince1970
    rhythmLog.append(AFLogEntry(ts: now, cat: r.category.rawValue, meanHR: r.meanHR, result: r))
    if rhythmLog.count > 10 { rhythmLog.removeFirst(rhythmLog.count - 10) }   // keep only the 10 newest (drop oldest, FIFO)
    saveRhythmLog()
    recomputeAFOutcome()
  }

  /// P2 — opportunistic passive screening: when opted-in, STILL, RR fresh, ≥60 clean beats, and ≥10 min since
  /// the last check → classify the rolling RR window and append a VALID check to the per-account log, then
  /// re-evaluate the AFib confirmation. Called from onStandardHR as fresh RR arrives. NON-diagnostic.
  private func maybeRunRhythmScreen() {
    guard isAdmin else { return }                  // 1.4.1: rhythm/AFib is admin-only; never run for public/reviewer
    guard afScreenOptIn, live.connected else { return }
    let now = Date().timeIntervalSince1970
    guard now - lastScreenCheckTS >= afScreenMinGapSec else { return }      // cadence (hours of spacing)
    guard Monitors.motionState(motionGSlow) == .still else { return }       // STILL gate — not exercise
    let fresh = lastRRClock.map { now - $0 < 12 } ?? false
    guard fresh, rrBuf.count >= 60 else { return }                          // enough fresh beats
    lastScreenCheckTS = now                                                  // consume the cadence slot (even if noisy → wait, don't spin analyze)
    let r = RhythmCheck.analyze(rr: rrBuf, minBeats: 60)
    // only regular/variable/irregular are valid evidence — discard noisy/insufficient (don't count them)
    guard r.category == .regular || r.category == .variable || r.category == .irregular else { return }
    let prev = afOutcome?.status
    recordRhythmCheck(r)                                                    // append + recompute (shared with on-demand)
    if afOutcome?.status == .flagged, prev != .flagged {                    // fire ONCE on confirmation transition
      let (title, body) = ProactiveInsights.afScreenAlert(irregular: afOutcome?.recentIrregularCount ?? 0,
                                                          total: afOutcome?.validChecksInWindow ?? 0)
      proactiveFire(key: "afscreen-\(WhoopBLE.today())", title: title, body: body)
    }
  }

  /// Detected model of the active strap (serial-prefix primary + DIS hwRev confirmation).
  /// Gates MG-only features (ECG, BP) — see WhoopModel.
  public var activeModel: WhoopModel { WhoopModel.from(serial: live.serial, hwRev: live.hardwareRev) }

  // MARK: - ECG RE probe (lab-only, MG) — blind-probe the k16 ECG enable from our already-bonded iOS session.
  private struct EcgProbeStep { let label: String; let cmd: UInt8?; let data: [UInt8]; let disable: (UInt8, [UInt8])? }
  private let ecgProbeSteps: [EcgProbeStep] = [   // WIDEN round 2 — StartRawData(81) CHANNEL selector hunt (81[1]=optical → try other channels for ECG)
    EcgProbeStep(label: "Passive — touch the clasp, no command", cmd: nil, data: [], disable: nil),
    EcgProbeStep(label: "Start raw ch2 (81 [2])", cmd: 81, data: [2], disable: (82, [2])),
    EcgProbeStep(label: "Start raw ch3 (81 [3])", cmd: 81, data: [3], disable: (82, [3])),
    EcgProbeStep(label: "Start raw ch4 (81 [4])", cmd: 81, data: [4], disable: (82, [4])),
    EcgProbeStep(label: "Start raw [0,1] (81)", cmd: 81, data: [0, 1], disable: (82, [0, 1])),
    EcgProbeStep(label: "Start raw [1,2] (81)", cmd: 81, data: [1, 2], disable: (82, [1, 2])),
    EcgProbeStep(label: "Start raw [2,1] (81)", cmd: 81, data: [2, 1], disable: (82, [2, 1])),
    EcgProbeStep(label: "Start raw ch8 (81 [8])", cmd: 81, data: [8], disable: (82, [8])),
    EcgProbeStep(label: "Research mode 2 (131 [2])", cmd: 131, data: [2], disable: (131, [0])),
    EcgProbeStep(label: "Research mode 3 (131 [3])", cmd: 131, data: [3], disable: (131, [0])),
  ]
  @Published public private(set) var ecgProbeActive = false
  @Published public private(set) var ecgProbeStepIndex = -1
  @Published public private(set) var ecgProbeStatus = ""
  @Published public private(set) var ecgProbeNewDomains: [String] = []   // (pt/k/len) domains not in the idle baseline
  @Published public private(set) var ecgProbeEvents: [Int] = []          // pt=48 event numbers (lead-on/off candidates)
  var seenDomains: Set<String> = []                                      // all (pt/k/len) seen while streaming (baseline source)
  private var ecgBaseline: Set<String> = []
  private(set) var ecgSeen: [String: Int] = [:]
  private(set) var ecgDomainStep: [String: Int] = [:]                   // step at which each NEW domain first appeared (= which cmd)
  private(set) var ecgRaw: [String] = []                                 // short hex of NEW small-domain frames (this step)
  private(set) var ecgK16Raw: [String] = []                              // FULL hex of k16 / large frames (cumulative — the ECG waveform)
  private let ecgProbeStepSeconds = 11                                   // auto-hold per step
  @Published public private(set) var ecgProbeSecondsLeft = 0             // countdown for auto-advance
  @Published public private(set) var ecgProbeDone = false                // results persist after the run finishes
  @Published public private(set) var ecgLiveSamples: [Double] = []       // live-decoded k16 waveform (rolling, for the animation)
  private var ecgTimer: Timer?

  public var ecgProbeStepLabel: String { ecgProbeStepIndex >= 0 && ecgProbeStepIndex < ecgProbeSteps.count ? ecgProbeSteps[ecgProbeStepIndex].label : "" }
  public var ecgProbeStepCount: Int { ecgProbeSteps.count }

  /// Begin the stepped ECG probe. Snapshots the current streaming domains as the baseline so a NEW domain
  /// (the ECG stream) stands out, then enters step 0. Advance with `nextEcgStep()`.
  public func startEcgProbe() {
    guard bleLabMode else { ecgProbeStatus = "Turn on lab mode first"; return }
    guard live.connected else { ecgProbeStatus = "Connect the strap first"; return }   // don't hard-block on isMG: DIS serial may not be read yet
    ecgBaseline = seenDomains
    ecgSeen.removeAll(); ecgRaw.removeAll(); ecgK16Raw.removeAll(); ecgProbeNewDomains = []; ecgProbeEvents = []
    ecgDomainStep.removeAll(); ecgLiveSamples = []; ecgProbeDone = false
    ecgProbeActive = true; ecgProbeStepIndex = -1
    nextEcgStep()                                                        // enter step 0 + start the countdown
    ecgTimer?.invalidate()                                              // AUTO: advance each step on its own — user just holds the clasp
    ecgTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
      guard let self = self, self.ecgProbeActive else { return }
      if self.ecgProbeSecondsLeft <= 1 { self.nextEcgStep() }           // 0 → advance (nextEcgStep resets the countdown / stops at the end)
      else { self.ecgProbeSecondsLeft -= 1 }
    }
  }
  /// Dump the just-finished step, disable its command, advance + send the next candidate.
  public func nextEcgStep() {
    guard ecgProbeActive else { return }
    if ecgProbeStepIndex >= 0, let dis = ecgProbeSteps[ecgProbeStepIndex].disable {
      write(cmd: dis.0, data: dis.1, intent: .ecgProbe)                  // turn the previous candidate back off
    }
    ecgProbeStepIndex += 1
    ecgRaw.removeAll()                                                   // fresh raw-capture budget per step
    guard ecgProbeStepIndex < ecgProbeSteps.count else { stopEcgProbe(); return }
    let step = ecgProbeSteps[ecgProbeStepIndex]
    ecgProbeStatus = step.label
    if let cmd = step.cmd { write(cmd: cmd, data: step.data, intent: .ecgProbe) }
    ecgProbeSecondsLeft = ecgProbeStepSeconds                            // reset the auto-advance countdown for this step
  }
  public func stopEcgProbe() {
    ecgTimer?.invalidate(); ecgTimer = nil
    let wasActive = ecgProbeActive
    if ecgProbeStepIndex >= 0 && ecgProbeStepIndex < ecgProbeSteps.count, let dis = ecgProbeSteps[ecgProbeStepIndex].disable {
      write(cmd: dis.0, data: dis.1, intent: .ecgProbe)
    }
    write(cmd: 82, data: [1], intent: .ecgProbe)                         // belt-and-braces stop raw data
    ecgProbeActive = false; ecgProbeStepIndex = -1; ecgProbeSecondsLeft = 0
    if wasActive {                                                       // keep the result buffers
      ecgProbeDone = true
      ecgProbeStatus = "Done — \(ecgProbeNewDomains.count) new domains, \(ecgK16Raw.count) raw frames"
    }
  }

  private var state = WhoopBLE.bootState()
  /// Read-only daily history for charts/cards (D5).
  public var historyDays: [DailyRecord] { state.history.days }
  /// Daytime naps (Fitbit-style) detected from the all-day per-minute HR/steps ring, excluding the main
  /// night sleep tail + logged workouts. v1 = display only (not folded into recovery/sleep-need).
  public var todayNaps: [Nap] {
    let rows = dayHRLog.filter { Calendar.current.isDateInToday(Date(timeIntervalSince1970: $0.ts)) }
      .map { (ts: $0.ts, hr: Double($0.hr), steps: $0.steps) }
    guard rows.count >= 20 else { return [] }
    let restHR = historyDays.last(where: { $0.rhr != nil })?.rhr ?? hrRest
    var excl: [(start: Double, end: Double)] = state.workouts.map { ($0.start, $0.end) }
    let sod = Calendar.current.startOfDay(for: Date()).timeIntervalSince1970
    if let wk = historyDays.first(where: { $0.date == WhoopBLE.today() })?.wakeMin {
      // morning tail of last night isn't a nap — PLUS a 90-min post-wake refractory: sitting still/groggy
      // right after the main sleep (breakfast, desk) reads as "still + near-resting HR" and was getting
      // flagged as a bogus nap. Real naps essentially never start <90 min after a full night's wake.
      excl.append((sod, sod + (wk + 90) * 60))
    } else {
      // No staged night wake (last night wasn't captured/was incomplete) → the same quiet-after-waking still
      // reads as a bogus nap. Without a real wake anchor, exclude the morning wake region (≈ before 09:30:
      // an assumed ~08:00 wake + the 90-min refractory). Afternoon naps (after 09:30) are unaffected.
      excl.append((sod, sod + (8 * 60 + 90) * 60))
    }
    // minHRDrop:5 + maxHRVolatility:6 — require a real HR dip AND a low, stable pulse (frontier sleep-vs-sedentary
    // signals) to cut "still but awake" false naps (desk / TV / reading). Borderline runs come back .low-confidence.
    let detected = NapDetector.detect(rows, restHR: restHR, minHRDrop: 5, maxHRVolatility: 6, exclude: excl)
    // drop user-dismissed naps ("Not a nap") so they don't keep reappearing on every recompute today
    return detected.filter { n in !dismissedNaps.contains { $0.start < n.end && $0.end > n.start } }
  }

  // MARK: - Dismissed naps ("Not a nap" — a false detection the user removed; persisted per-account, pruned >2 days)
  public struct NapDismissal: Codable, Equatable { public let start: Double; public let end: Double }
  @Published public private(set) var dismissedNaps: [NapDismissal] = []
  private var dismissedNapsURL: URL {
    FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("dismissednaps_\(WhoopBLE.activeAccountID).json")
  }
  /// User marked a detected nap as "Not a nap" → record its window so it's excluded from future recomputes.
  public func dismissNap(_ nap: Nap) {
    dismissedNaps.append(NapDismissal(start: nap.start, end: nap.end))
    saveDismissedNaps()
    bumpConfig()
  }
  private func saveDismissedNaps() {
    let cutoff = Date().timeIntervalSince1970 - 2 * 86400                  // a nap window is only ever "today" → prune old
    dismissedNaps = dismissedNaps.filter { $0.end >= cutoff }
    if let d = try? JSONEncoder().encode(dismissedNaps) { try? d.write(to: dismissedNapsURL, options: protectedFileWriteOptions) }
  }
  private func loadDismissedNaps() {
    guard let d = try? Data(contentsOf: dismissedNapsURL), let list = try? JSONDecoder().decode([NapDismissal].self, from: d) else {
      dismissedNaps = []; return
    }
    let cutoff = Date().timeIntervalSince1970 - 2 * 86400
    dismissedNaps = list.filter { $0.end >= cutoff }
  }
  /// Per-minute HR (bpm) inside a nap's window, from the all-day ring — drives the Nap-detail HR trend.
  public func napHRSeries(_ nap: Nap) -> [(ts: Double, hr: Int)] {
    dayHRLog.filter { $0.ts >= nap.start && $0.ts <= nap.end && $0.hr > 0 }.map { (ts: $0.ts, hr: $0.hr) }
  }
  /// The user's sleeping resting HR (last night's, else the rolling rest estimate) — for the Nap-detail comparison.
  public var restingHRNow: Int { Int((historyDays.last(where: { $0.rhr != nil })?.rhr ?? hrRest).rounded()) }
  /// Minutes of last night's data buffered so far (for the "incomplete night" indicator). Finalize needs ~360.
  public var nightBufferCount: Int { nightBuffer.count }
  /// Set when a finalize attempt found the night was only a gap-truncated fragment (strap stopped streaming
  /// mid-night). The Sleep card shows this instead of a misleading full-night value. Cleared on a clean finalize.
  @Published public var finalizeNote: String?
  /// Result of a user-initiated "Sync from strap" (flash backfill) — shown under the Settings → Device button.
  @Published public var backfillResult: String?
  public var historyStore: DailyHistory { state.history }      // for Analytics (U5)
  public var journal: [JournalEntry] { state.journal }         // U7
  /// Recovery warm-up progress: a Recovery score needs BOTH the HRV and RHR rolling baselines ready (≥7 nights of
  /// overnight HRV/RHR folded in — `RollingBaseline.ready`). The limiting baseline's count is what the recovery
  /// cards show as "N of 7 nights captured" so a sparse-recovery page reads as "building", not "broken".
  public var recoveryNightsCaptured: Int { min(state.hrvBaseline.n, state.rhrBaseline.n) }
  public var recoveryWarmingUp: Bool { recoveryNightsCaptured < 7 }
  /// Theme accent (primary color of icons/lines/rings/tints) as raw RGB — a preset OR a custom shade.
  /// Mirrors `Brand.accentColor`; persisted in UserDefaults. Publishing re-renders the observing view tree
  /// (and keys the `.id(...)` theme rebuild in RootView), which re-reads `Brand.accent` → instant theme switch.
  @Published public var accent: AccentColor = AccentColor.saved
  public func setAccent(_ c: AccentColor) {
    accent = c
    Brand.accentColor = c
    c.persist()
    bumpConfig()
  }
  /// Preset shortcut for the quick-pick swatches.
  public func setAccentTheme(_ t: AccentTheme) { setAccent(t.accentColor) }
  public var candidateMetricPromotionEnabled: Bool {
    let env = ProcessInfo.processInfo.environment["WHOOP_CANDIDATE_METRICS"]?.lowercased()
    return env == "1" || env == "true" || UserDefaults.standard.bool(forKey: "whoop_candidate_metrics")
  }
  public var bleLabModeEnabled: Bool { bleLabMode }
  /// Live-device writes (enable streams / strap alarm / backfill / haptic) require EXPLICIT user authorization —
  /// the user flips this consent toggle in Settings → Lab tools, persisted in UserDefaults. (The launch env flag
  /// `WHOOP_BLE_LAB_MODE=1` also enables it, for headless lab runs.)
  public func setBleLabMode(_ on: Bool) {
    UserDefaults.standard.set(on, forKey: "whoop_ble_lab_mode")     // user-authorized consent (their own strap, personal use)
    status = on ? "Live-device writes enabled (you authorized)" : "Live-device writes locked"
    if on { enableStreams() }                                       // start streaming immediately if a strap is connected
    bumpConfig()
  }
  /// User opt-in to DISPLAY experimental/candidate decodes (skin temp). Sets the flag `candidateMetricPromotionEnabled` reads.
  public func setCandidateMetrics(_ on: Bool) {
    UserDefaults.standard.set(on, forKey: "whoop_candidate_metrics")
    bumpConfig()
  }
  // U7 — AI coach config (opt-in + Keychain key)
  @Published public var aiOptIn = (UserDefaults.standard.object(forKey: "ai_optin") as? Bool) ?? true   // default ON (no data leaves until an API key is set — aiEnabled = aiOptIn && hasAPIKey)
  public var hasAPIKey: Bool { Keychain.get() != nil }
  // 5.1.1/5.1.2 — explicit, revocable consent BEFORE any personal data is sent to a third-party AI provider.
  // Default FALSE: even with an API key set, NO data leaves the device until the user accepts the disclosure
  // (what is sent + which provider). Folded into aiEnabled so every AI send path is gated by it.
  @Published public var aiConsentAccepted = UserDefaults.standard.bool(forKey: "ai_consent_accepted")
  public func setAIConsent(_ v: Bool) { aiConsentAccepted = v; UserDefaults.standard.set(v, forKey: "ai_consent_accepted"); bumpConfig() }
  public var aiEnabled: Bool { aiOptIn && hasAPIKey && aiConsentAccepted }
  /// Public privacy policy (also set as the App Store Privacy Policy URL). Linked from the AI consent card.
  public static let privacyPolicyURL = "https://satayutata.github.io/geniemax/privacy.html"
  /// Human-readable destination for the consent disclosure: the provider the user has configured.
  public var aiProviderName: String {
    let c = llmConfig
    if c.provider == 0 { return "Anthropic (Claude)" }
    let host = URL(string: c.baseURL)?.host ?? ""
    if host.contains("openai.com") { return "OpenAI" }
    if host.contains("openrouter") { return "OpenRouter" }
    if host.isEmpty { return "your configured AI provider" }
    return host
  }
  public func setAPIKey(_ k: String) { Keychain.set(k.trimmingCharacters(in: .whitespacesAndNewlines)); bumpConfig() }
  public func clearAPIKey() { Keychain.clear(); bumpConfig() }
  /// Live round-trip test of the configured AI backend → human-readable result (✓/✗ with the real error).
  /// Gated on consent: no contact with the AI provider (not even a test ping) before the user agrees.
  public func testAI() async -> String {
    guard aiConsentAccepted else { return L("Please accept AI data sharing first (the consent box above).") }
    return await LLMCoach.test(llmConfig)
  }
  /// User "about me / goals" memo injected into the AI coach dossier (frontier "Memory").
  public var coachMemo: String { state.coachMemo }
  public func setCoachMemo(_ s: String) { state.coachMemo = s; saveState(); bumpConfig() }
  /// The user's first name — so the coach can address them warmly (UserDefaults; light, no schema change).
  @Published public var userName = WhoopBLE.loadUserName()
  /// The greeting name for the ACTIVE account (per-account, not global). Falls back to the old global key (migration)
  /// then the account's registry name — so switching accounts shows the right person.
  static func loadUserName() -> String {
    if let s = UserDefaults.standard.string(forKey: "user_name_\(activeAccountID)"), !s.isEmpty { return s }
    return loadRegistry().active?.name ?? ""   // per-account name (the global "user_name" is stale/shared → don't use it)
  }
  public func setUserName(_ s: String) {
    userName = s.trimmingCharacters(in: .whitespacesAndNewlines)
    UserDefaults.standard.set(userName, forKey: "user_name_\(WhoopBLE.activeAccountID)")   // per-account
    UserDefaults.standard.removeObject(forKey: "user_name")                                // drop the stale global so it can't bleed across accounts
    bumpConfig()
  }
  @Published public var coachMemoryOptIn = UserDefaults.standard.bool(forKey: "coach_memory_optin")
  public func setCoachMemoryOptIn(_ enabled: Bool) {
    coachMemoryOptIn = enabled
    UserDefaults.standard.set(enabled, forKey: "coach_memory_optin")
    bumpConfig()
  }
  @Published public var keepBodyScanPhotos = UserDefaults.standard.bool(forKey: "keep_body_scan_photos")
  public func setKeepBodyScanPhotos(_ enabled: Bool) {
    keepBodyScanPhotos = enabled
    UserDefaults.standard.set(enabled, forKey: "keep_body_scan_photos")
    bumpConfig()
  }
  @Published public var visionPhotoUploadOptIn = UserDefaults.standard.bool(forKey: "vision_photo_upload_optin")
  public var aiVisionEnabled: Bool { aiEnabled && visionPhotoUploadOptIn }
  public func setVisionPhotoUploadOptIn(_ enabled: Bool) {
    visionPhotoUploadOptIn = enabled
    UserDefaults.standard.set(enabled, forKey: "vision_photo_upload_optin")
    bumpConfig()
  }
  @Published public var aiShareHistoryOptIn = UserDefaults.standard.bool(forKey: "ai_share_history_optin")
  @Published public var aiShareWorkoutsOptIn = UserDefaults.standard.bool(forKey: "ai_share_workouts_optin")
  @Published public var aiShareFoodOptIn = UserDefaults.standard.bool(forKey: "ai_share_food_optin")
  @Published public var aiShareBodyOptIn = UserDefaults.standard.bool(forKey: "ai_share_body_optin")
  public func setAIShareHistoryOptIn(_ enabled: Bool) {
    aiShareHistoryOptIn = enabled
    UserDefaults.standard.set(enabled, forKey: "ai_share_history_optin")
    bumpConfig()
  }
  public func setAIShareWorkoutsOptIn(_ enabled: Bool) {
    aiShareWorkoutsOptIn = enabled
    UserDefaults.standard.set(enabled, forKey: "ai_share_workouts_optin")
    bumpConfig()
  }
  public func setAIShareFoodOptIn(_ enabled: Bool) {
    aiShareFoodOptIn = enabled
    UserDefaults.standard.set(enabled, forKey: "ai_share_food_optin")
    bumpConfig()
  }
  public func setAIShareBodyOptIn(_ enabled: Bool) {
    aiShareBodyOptIn = enabled
    UserDefaults.standard.set(enabled, forKey: "ai_share_body_optin")
    bumpConfig()
  }

  // MARK: - iCloud auto-export (feed the PC assistant). Writes a photo-stripped copy of the ACTIVE account's
  // PersistedState into the app's iCloud Documents container so iCloud Drive (incl. iCloud for Windows) syncs it
  // to the user's PC, where Omagos reads it. Opt-in (default OFF) → when off the app behaves exactly as before.
  // Account-scoped (only the active/admin account leaves the device) + throttled (≥15 min unless forced).
  static let iCloudContainerID = "iCloud.com.tata.whooplocal"
  @Published public var icloudExportOptIn = UserDefaults.standard.bool(forKey: "icloud_export_optin")
  /// True when the device is signed into iCloud and the app's container is reachable.
  public var iCloudAvailable: Bool {
    FileManager.default.url(forUbiquityContainerIdentifier: WhoopBLE.iCloudContainerID) != nil
  }
  public var lastICloudWrite: Double {
    get { UserDefaults.standard.double(forKey: "icloud_last_write") }
    set { UserDefaults.standard.set(newValue, forKey: "icloud_last_write") }
  }
  public func setICloudExportOptIn(_ on: Bool) {
    icloudExportOptIn = on
    UserDefaults.standard.set(on, forKey: "icloud_export_optin")
    bumpConfig()
    if on { _ = writeICloudSnapshot(force: true) }   // publish immediately on enable (slow IO self-deferred)
  }
  /// The snapshot we publish to iCloud: the full PersistedState with base64 body-scan photos stripped (keeps the
  /// file small for fast sync; the PC assistant doesn't need the images).
  func iCloudSnapshotData() -> Data? {
    var s = state
    s.bodyScans = s.bodyScans.map { var b = $0; b.photoJPEG = nil; return b }
    let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]
    return try? enc.encode(s)
  }
  /// Write the active account's snapshot into the iCloud Documents container. Gated (opt-in + unlocked) + throttled
  /// (≥15 min unless `force`). Encodes on the caller (main) thread, then defers the ubiquity-URL resolve + file
  /// write to a background queue (resolving the container URL can block). Returns whether a write was attempted.
  @discardableResult
  public func writeICloudSnapshot(force: Bool = false) -> Bool {
    guard dataUnlocked, icloudExportOptIn else { return false }
    // DATA-SAFETY: never let a freshly-deleted / empty account overwrite a good iCloud backup. The export filename is
    // keyed by the account id, and a delete+re-sign-in reuses the same id — so an empty re-export would clobber the
    // only off-device copy. Skip the write unless there's real data to back up.
    guard !state.workouts.isEmpty || !state.history.days.isEmpty else { return false }
    let now = Date().timeIntervalSince1970
    guard force || now - lastICloudWrite > 900 else { return false }   // ≥15-min throttle
    guard let data = iCloudSnapshotData() else { return false }
    let acct = WhoopBLE.activeAccountID
    lastICloudWrite = now
    DispatchQueue.global(qos: .utility).async {
      guard let base = FileManager.default.url(forUbiquityContainerIdentifier: WhoopBLE.iCloudContainerID) else { return }
      let docs = base.appendingPathComponent("Documents", isDirectory: true)
      try? FileManager.default.createDirectory(at: docs, withIntermediateDirectories: true)
      let url = docs.appendingPathComponent("whoop_state_\(acct).json")
      try? data.write(to: url, options: .atomic)
    }
    return true
  }

  // MARK: - iCloud RESTORE (recover after an accidental Delete/Reset). The Delete Account / Reset flow purges the
  // LOCAL working state, but the iCloud auto-export copy lives in a SEPARATE container and survives. This reads a
  // chosen snapshot back into the ACTIVE account (overwrites its health data; sign-in identity + strap are unchanged).
  // Admin-only recovery path surfaced in Settings › Local data controls.
  public struct ICloudBackup: Identifiable, Hashable {
    public var id: String { filename }
    public let filename: String
    public let accountSuffix: String
    public let sizeBytes: Int
    public let modified: Date
  }
  /// List `whoop_state_*.json` snapshots currently in the iCloud Documents container, newest first.
  public func listICloudBackups() -> [ICloudBackup] {
    guard let base = FileManager.default.url(forUbiquityContainerIdentifier: WhoopBLE.iCloudContainerID) else { return [] }
    let docs = base.appendingPathComponent("Documents", isDirectory: true)
    let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey]
    let urls = (try? FileManager.default.contentsOfDirectory(at: docs, includingPropertiesForKeys: keys)) ?? []
    return urls.compactMap { u -> ICloudBackup? in
      let name = u.lastPathComponent
      guard name.hasPrefix("whoop_state_"), name.hasSuffix(".json") else { return nil }
      let rv = try? u.resourceValues(forKeys: Set(keys))
      let suffix = String(name.dropFirst("whoop_state_".count).dropLast(".json".count))
      return ICloudBackup(filename: name, accountSuffix: suffix,
                          sizeBytes: rv?.fileSize ?? 0,
                          modified: rv?.contentModificationDate ?? Date(timeIntervalSince1970: 0))
    }.sorted { $0.modified > $1.modified }
  }
  /// Restore a chosen iCloud snapshot INTO THE ACTIVE ACCOUNT (overwrites this account's health data). Requires the
  /// data gate unlocked (signed in). Returns true on success.
  @discardableResult
  public func restoreFromICloudBackup(filename: String) -> Bool {
    guard dataUnlocked else { return false }
    guard let base = FileManager.default.url(forUbiquityContainerIdentifier: WhoopBLE.iCloudContainerID) else { return false }
    let url = base.appendingPathComponent("Documents", isDirectory: true).appendingPathComponent(filename)
    try? FileManager.default.startDownloadingUbiquitousItem(at: url)   // materialize if evicted from local storage
    guard let data = try? Data(contentsOf: url),
          var s = try? JSONDecoder().decode(PersistedState.self, from: data) else { return false }
    // Reject an empty / placeholder snapshot — never overwrite the live account with nothing (a decode can "succeed"
    // on a default-valued PersistedState).
    guard !s.workouts.isEmpty || !s.history.days.isEmpty else { return false }
    s.profile.syncAgeFromBirth(now: Date())
    state = s
    saveState()                       // persist the restored snapshot to the active account's file…
    loadActiveAccountIntoMemory()     // …then full-reload from disk so every derived/UI source refreshes live (no relaunch needed)
    DispatchQueue.main.async { self.bumpConfig() }
    return true
  }

  /// Self-improving coach memory — durable facts the AI extracts about the user across chats (Oura-Advisor "Memory" /
  /// WHOOP "keeps track of what you've shared"). Injected back into every dossier so the coach builds on what it knows.
  public var coachLearnings: [String] { (UserDefaults.standard.array(forKey: "coach_learn") as? [String]) ?? [] }
  public var coachLearningsExport: String {
    let rows = coachLearnings
    guard !rows.isEmpty else { return "GenieMax coach memory: empty" }
    return "# GenieMax coach memory\n\n" + rows.map { "- \($0)" }.joined(separator: "\n")
  }
  public func addCoachLearning(_ s: String) {
    let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
    guard t.count > 3, !t.uppercased().contains("NONE") else { return }
    var a = coachLearnings
    guard !a.contains(where: { $0.caseInsensitiveCompare(t) == .orderedSame }) else { return }
    a.append(t); if a.count > 40 { a.removeFirst(a.count - 40) }
    UserDefaults.standard.set(a, forKey: "coach_learn")
  }
  public func clearCoachLearnings() {
    UserDefaults.standard.removeObject(forKey: "coach_learn")
    bumpConfig()
  }
  public var localDataInventoryExport: String {
    let photoCount = state.bodyScans.filter { $0.photoJPEG != nil }.count
    return """
    # WHOOP Local storage map

    - whoop_state.json (Application Support): protected local health state: history, workouts, journal, profile, meals, favorites, body scans, AI provider settings, coach memo.
    - chatlog.json (Documents): AI coach chat text and local chat attachments; text export omits attachment payloads.
    - active_workout.json (Documents): in-progress workout restart marker.
    - dayhrlog.json (Documents): recent per-minute HR ring for activity reconstruction.
    - liveday.json (Documents): today's rolling strain, calories, steps, stress, and energy series.
    - nightbuffer.json (Documents): overnight sleep samples awaiting finalization.
    - coach_learn (UserDefaults): up to 40 learned coach-memory facts.
    - anthropic_api_key (Keychain): configured AI provider key.

    Current counts:
    - history days: \(state.history.days.count)
    - workouts: \(state.workouts.count)
    - journal days: \(state.journal.count)
    - meal-log days: \(state.intakeEntries.count)
    - body scans: \(state.bodyScans.count)
    - retained body-scan photos: \(photoCount)
    - coach-memory facts: \(coachLearnings.count)
    """
  }
  public var localStateExport: String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    guard let data = try? encoder.encode(state),
          let text = String(data: data, encoding: .utf8) else {
      return "{}"
    }
    return text
  }
  public func resetStoredHealthState() {
    let preservedAIProvider = state.aiProvider
    let preservedAIBaseURL = state.aiBaseURL
    let preservedAIModel = state.aiModel
    discardActiveWorkout()
    state = PersistedState()
    state.aiProvider = preservedAIProvider
    state.aiBaseURL = preservedAIBaseURL
    state.aiModel = preservedAIModel
    WhoopBLE.clearProtectedStateStore()
    saveState()
    clearTransientRestartBuffers()
    dayHRLog.removeAll()
    nightBuffer.removeAll()
    liveDay = WhoopBLE.today()
    trimp = 0
    zoneSec = [Double](repeating: 0, count: 5)
    live.dayStrain = 0
    live.zoneMinutes = [0, 0, 0, 0, 0]
    live.steps = 0
    live.kcal = 0
    live.activeKcal = 0
    live.peakHR = 0
    live.hr = nil
    live.hrSource = ""
    live.rmssd = nil
    live.hrvSource = ""
    live.hrvQuality = nil
    live.sdnn = nil
    live.sd1 = nil
    live.sd2 = nil
    live.stressSI = nil
    live.tempC = nil
    live.imuFrames = 0
    live.opticalFrames = 0
    live.readiness = nil
    live.vo2max = nil
    live.ctl = nil
    live.atl = nil
    live.tsb = nil
    live.acwr = nil
    live.alerts.removeAll()
    live.sleepDebt = 0
    live.sri = nil
    live.resilience = nil
    live.resilienceLevel = nil
    live.strainTarget = nil
    live.sleepNeedH = nil
    live.spo2 = nil
    live.energy = 0
    live.stressLevel = 0
    live.stressLabel = "Balanced"
    live.motion = "still"
    stepCounter = StepCounter()
    lastHRClock = nil
    accelSum = 0
    accelCount = 0
    minKey = nil
    minMotion = 0
    recentMotionG = 0
    lastResp = nil
    lastActiveKcalForHealth = 0
    healthStepsToday = 0
    lastAutoDetectEnd = 0
    hrSeries.removeAll()
    tempSeries.removeAll()
    spo2LiveSeries.removeAll()
    stressSeries.removeAll()
    energySeries.removeAll()
    hrRestBuf.removeAll()
    hrvRestBuf.removeAll()
    tempRestBuf.removeAll()
    rrBuf.removeAll()
    ppgBuf.removeAll()
    spo2Fast = nil
    spo2Slow = nil
    histHead = nil
    histWatermark = nil
    resetGeneration &+= 1
    backfillQuarantineUntil = Date().timeIntervalSince1970 + 30
    backfillBuf.removeAll()
    bfTypes.removeAll()
    bfImu = 0
    bfOptical = 0
    trendCount = 0
    lastRRClock = nil
    lastRMSSD = nil
    lastRMSSDSource = nil
    lastRMSSDQuality = nil
    lastHRVClock = nil
    stressLevelSmooth = -1
    motionG = 0
    motionGSlow = 0
    lastMotionState = .still
    lastMonitorSample = nil
    hrvTrend.removeAll()
    recovery = nil
    refreshDailyMetrics()
    bumpConfig()
  }
  /// Substitute the {{NAME}} placeholder the model emits with the user's name verbatim — so the spelling is always
  /// correct regardless of reply language (the model never transliterates a name it never wrote).
  public func fixName(_ s: String) -> String {
    let name = userName.isEmpty ? "" : userName
    return s.replacingOccurrences(of: "{{NAME}}", with: name)
      .replacingOccurrences(of: "{{ NAME }}", with: name)
      .replacingOccurrences(of: "  ", with: " ")
  }

  // ── Proactive coach (rule-based push insights: morning report / workout summary / stress / move goal) ──
  @Published public var proactiveOptIn = UserDefaults.standard.object(forKey: "proactive_optin") as? Bool ?? true
  public func setProactiveOptIn(_ v: Bool) {
    proactiveOptIn = v
    UserDefaults.standard.set(v, forKey: "proactive_optin")
    if v { Notifier.requestAuth() }
    bumpConfig()
  }
  /// Fire once per dedupe key (persisted) — keeps proactive insights quiet on relaunches/re-triggers.
  private func proactiveFire(key: String, title: String, body: String, route: String = "today") {
    guard proactiveOptIn, UserDefaults.standard.string(forKey: "pn_" + key) == nil else { return }
    UserDefaults.standard.set("1", forKey: "pn_" + key)
    Notifier.fire(id: key, title: title, body: body, route: route)
  }
  private var stressHighSince: Double? = nil                 // sustained-stress tracking (motion-aware)
  private var lastStressNotifyTS: Double = 0

  /// The coach posts a message into the chat itself (unprompted) — proactive anomaly flags appear in the conversation.
  func postCoachChat(_ text: String) {
    DispatchQueue.main.async { ChatStore.shared.messages.append(.init(fromUser: false, text: text)); ChatStore.shared.save() }
  }
  /// Post a proactive flag (push + caring chat line) for a single anomaly, deduped once/day under `keyBase`.
  /// `chatLead` is already fully built (name inserted); this appends the body + standard chips.
  private func fireAnomaly(keyBase: String, title: String, body: String, chatLead: String, chatBody: String, route: String) {
    guard proactiveOptIn else { return }
    let key = "\(keyBase)-\(WhoopBLE.today())"
    guard UserDefaults.standard.string(forKey: "pn_" + key) == nil else { return }
    UserDefaults.standard.set("1", forKey: "pn_" + key)
    Notifier.fire(id: key, title: title, body: body, route: route)
    let chat = chatLead + "\n\n" + chatBody
      + "\n[chips] " + L("Why is my recovery like this?") + " | " + L("What should I train today?")
    postCoachChat(chat)
  }
  /// Nightly anomaly sweep at wake: HRV far below baseline, skin temp elevated, or a run of short nights. Each once/day.
  private func checkNightlyAnomalies(sleep: SleepResult) {
    let n = userName.isEmpty ? "" : " " + userName
    if let h = sleep.sleepHRV, h > 0, state.hrvBaseline.ready, let z = state.hrvBaseline.z(log(h)),
       let a = ProactiveInsights.hrvLowAlert(rmssd: h, z: z) {
      fireAnomaly(keyBase: "hrvlow", title: a.title, body: a.body,
        chatLead: String(format: L("Heads up%@ — your HRV dropped well below your usual last night."), n),
        chatBody: L("That usually means stress, short or poor sleep, alcohol or a bug brewing — keep today easy."), route: "hrv")
    }
    if let t = (historyDays.last?.skinTemp ?? live.tempC), state.tempBaseline.ready {
      let delta = t - state.tempBaseline.mean
      if let a = ProactiveInsights.skinTempHighAlert(deltaC: delta) {
        fireAnomaly(keyBase: "temphigh", title: a.title, body: a.body,
          chatLead: String(format: L("Heads up%@ — your skin temperature ran higher than usual overnight."), n),
          chatBody: L("It's often an early illness or heavy-load signal. Watch how you feel and don't force a hard day."), route: "temp")
      }
    }
    let need = HealthRef.sleepNeed(age: age)
    let recent = historyDays.suffix(5).filter { $0.sleepScore != nil }
    let shorts = recent.reversed().prefix { $0.asleepHours < need - 1 }
    if shorts.count >= 3 {
      let avg = shorts.map(\.asleepHours).reduce(0, +) / Double(shorts.count)
      if let a = ProactiveInsights.sleepStreakAlert(nights: shorts.count, avgH: avg) {
        fireAnomaly(keyBase: "sleepstreak", title: a.title, body: a.body,
          chatLead: String(format: L("Heads up%@ — that's %d short nights in a row."), n, shorts.count),
          chatBody: L("Sleep debt is stacking up and it drags recovery down. Let's protect tonight's sleep."), route: "sleep")
      }
    }
  }
  /// Recovery in the red or a sharp drop vs yesterday → flag it without being asked (push + a chat message). Once/day.
  private func checkRecoveryAnomaly() {
    guard proactiveOptIn, let rec = recovery?.recovery else { return }
    let today = WhoopBLE.today()
    let prev = historyDays.last(where: { $0.date != today })?.recovery
    guard let a = ProactiveInsights.recoveryAlert(today: rec, yesterday: prev) else { return }
    let key = "recalert-\(today)"
    guard UserDefaults.standard.string(forKey: "pn_" + key) == nil else { return }
    UserDefaults.standard.set("1", forKey: "pn_" + key)
    Notifier.fire(id: key, title: a.title, body: a.body, route: "recovery")
    let n = userName.isEmpty ? "" : " " + userName
    let prevStr = prev.map { String(format: L(" (was %d%% yesterday)"), Int($0)) } ?? ""
    let chat = String(format: L("Heads up%@ — recovery came in at %d%%%@."), n, Int(rec), prevStr) + "\n\n"
      + (rec < 34 ? L("That's in the red, so your body is asking for recovery today, not load.")
                  : L("A drop like this means you're a bit under-recovered today.")) + "\n\n"
      + L("Keep it easy, hydrate, and aim for an earlier night.")
      + "\n[chips] " + L("Why is my recovery like this?") + " | " + L("What should I train today?")
    postCoachChat(chat)
  }
  private var hrHighSince: Double? = nil                     // abnormal rest-HR tracking
  private var lastStepsSeen = -1                             // inactivity tracking (steps stagnant while still)
  private var lastStepsChangeTS: Double = 0
  private var lastInactivityNotifyTS: Double = 0
  public func setAIOptIn(_ v: Bool) { aiOptIn = v; UserDefaults.standard.set(v, forKey: "ai_optin") }
  /// Snapshot the day for the coach (offline RuleCoach + optional LLM).
  public func coachContext() -> String {
    CoachContext.build(recovery: recovery?.recovery, readiness: live.readiness, strain: live.dayStrain,
      tsb: live.tsb, sleepScore: historyDays.last?.sleepScore, sleepDebt: live.sleepDebt,
      hrv: live.rmssd, rhr: historyDays.last?.rhr, sri: live.sri,
      behaviorsToday: behaviorsToday(), impacts: behaviorImpacts())
  }

  /// FULL user DOSSIER for the AI coach — profile + derived constants + today (live+durable) + last night + a history
  /// table + recent workouts + body composition + energy balance + journal + a "data readiness" note. Token-bounded
  /// (history ≤14 days, workouts ≤8). The LLM reasons over this with `CoachContext.systemPrompt()` (methodology).
  public func coachDossier() -> String {
    let p = state.profile; let l = live
    func f(_ v: Double, _ d: Int = 0) -> String { String(format: "%.\(d)f", v) }
    func opt(_ v: Double?, _ unit: String, _ d: Int = 0) -> String { v.map { "\(f($0, d))\(unit)" } ?? "—" }
    let hrMax = state.params.hrMax(age: p.ageD)
    var s = "# DOSSIER (the user's real data — \(Self.today()))\n"
    var scopes = ["profile", "today"]
    if aiShareHistoryOptIn { scopes.append("recent health history") }
    if aiShareWorkoutsOptIn { scopes.append("workouts") }
    if aiShareFoodOptIn { scopes.append("food") }
    if aiShareBodyOptIn { scopes.append("body composition") }
    if coachMemoryOptIn { scopes.append("coach memory") }
    if visionPhotoUploadOptIn { scopes.append("photos when attached") }
    s += "\n## AI data scopes\n- Included: \(scopes.joined(separator: ", ")). Optional scopes not listed here were intentionally withheld by Settings consent.\n"

    if !userName.isEmpty { s += "\nUser has a name set. To address them, output the literal token {{NAME}} (the app fills in the spelling). Greet them warmly by {{NAME}}.\n" }
    if !state.coachMemo.isEmpty { s += "\n## About me / goals (user-provided)\n\(state.coachMemo)\n" }
    if coachMemoryOptIn && !coachLearnings.isEmpty {
      s += "\n## What I've learned about you (remember + build on these)\n"
        + coachLearnings.suffix(20).map { "- \($0)" }.joined(separator: "\n") + "\n"
    }

    s += "\n## Profile & derived constants\n"
    s += "- \(p.age)y \(p.male ? "male" : "female"), \(f(p.heightCm))cm, \(f(p.weightKg, 1))kg, BMI \(f(p.bmi, 1))\n"
    if let bf = p.bodyFatPct, bf > 3 { s += "- Body fat \(f(bf, 1))% · lean \(f(p.weightKg * (1 - bf / 100), 1))kg\n" }
    s += "- BMR \(f(p.bmr))kcal (\(p.bmrMethod)) · RMR \(f(p.rmr))kcal · PAL \(f(p.pal, 3)) · TDEE(maintenance) \(f(p.tdee))kcal\n"
    s += "- HRmax \(f(hrMax)) bpm (\(state.params.measuredHRmax != nil ? "measured" : "Tanaka est ±10")) · zones: "
    s += "Z1 \(f(hrMax*0.5))-\(f(hrMax*0.6)) Z2 -\(f(hrMax*0.7)) Z3 -\(f(hrMax*0.8)) Z4 -\(f(hrMax*0.9)) Z5 -\(f(hrMax)) bpm\n"
    s += "- Calorie goal target: \(f(calorieTargetKcal))kcal/day · Move goal \(moveGoal)kcal\n"

    s += "\n## Today — live + durable (display = max(live, durable record))\n"
    s += "- Recovery: \(opt(recovery?.recovery, "/100")) · Readiness: \(opt(l.readiness, "/100"))\n"
    s += "- Day strain: \(f(todayStrain, 1))/21 (target \(opt(l.strainTarget, "")))\n"
    if let t = l.tsb { s += "- Form/TSB: \(f(t, 1)) (CTL \(opt(l.ctl, "")) − ATL \(opt(l.atl, ""))) · ACWR \(opt(l.acwr, "", 2))\n" }
    s += "- HRV RMSSD \(opt(l.rmssd, " ms")) · SDNN \(opt(l.sdnn, " ms")) · HR now \(l.hr.map { "\($0) bpm" } ?? "—")\n"
    s += "- Stress \(f(l.stressLevel, 1))/3 (\(l.stressLabel)) · Energy(Body-Battery) \(f(l.energy))/100 · Skin-temp \(opt(l.tempC, "°C", 1)) · SpO₂idx \(opt(l.spo2, "%"))\n"
    s += "- Steps \(todaySteps) · Calories BURNED today (energy OUT — NOT food eaten): \(f(burnedToday)) total = resting \(f(max(0, burnedToday - activeBurnToday))) + active \(f(activeBurnToday)) (+EPOC \(f(epocToday)))\n"
    let hrSrc = l.hrSource.isEmpty ? "unknown" : l.hrSource
    let hrvSrc = l.hrvSource.isEmpty ? "unknown" : l.hrvSource
    let hrvQ = l.hrvQuality.map { " quality \($0)%" } ?? ""
    s += "- Signal sources: HR \(hrSrc), HRV \(hrvSrc)\(hrvQ)\n"
    s += "- Field provenance: HR standard_hr=confirmed_standard; k2/k18 HR=candidate_enabled and excluded from normal cloud export. HRV rr=confirmed_standard; ppg=ppg_fallback. Strain/calories/stress/recovery/readiness can be derived_from_candidate_hr when candidate HR is the current HR source; otherwise derived_formula. Sleep-need=derived_formula. VO2max=estimated_model. Sleep stages=heuristic_sleep_stage. SpO2=relative_index. Skin temperature remains candidate/debug unless promoted by validation.\n"
    let zm = todayZoneMinutes; s += "- Zone minutes Z1-5: \(zm.map { f($0) }.joined(separator: "/"))\n"
    s += "- Sleep need \(opt(l.sleepNeedH, " h", 1)) · sleep debt(7d) \(f(l.sleepDebt, 1)) h · SRI \(opt(l.sri, "/100"))\n"

    if aiShareHistoryOptIn, let n = historyDays.last, n.sleepScore != nil {
      s += "\n## Last night sleep\n- Score \(opt(n.sleepScore, "/100")) · stages min: deep \(n.deep ?? 0) / rem \(n.rem ?? 0) / light \(n.light ?? 0) / awake \(n.wake ?? 0)"
      if let o = n.onsetMin, let w = n.wakeMin { s += " · \(clockMin(o))→\(clockMin(w))" }
      if let eff = n.effRefined { s += " · efficiency \(eff)%" }
      s += "\n"
    }

    let hist = historyDays.suffix(14)
    if aiShareHistoryOptIn, hist.count >= 2 {
      s += "\n## History (last \(hist.count) days) — date | recov | strain | sleep | RMSSD | RHR | steps | kcalBURNED | wt\n"
      for d in hist {
        let hq = d.hrvQuality.map { " q\($0)%" } ?? ""
        s += "- sources \(d.date): RMSSD \(d.hrvSource ?? "unknown")\(hq), RHR \(d.rhrSource ?? "unknown")\n"
        let rmssd = d.lnRMSSD.map { "\(Int(exp($0)))" } ?? "—"
        s += "- \(d.date) | \(d.recovery.map { "\(Int($0))" } ?? "—") | \(f(d.dayStrain, 1)) | \(d.sleepScore.map { "\(Int($0))" } ?? "—") | \(rmssd) | \(d.rhr.map { "\(Int($0))" } ?? "—") | \(d.steps.map(String.init) ?? "—") | \(d.kcal.map { "\(Int($0))" } ?? "—") | \(d.weight.map { f($0, 1) } ?? "—")\n"
      }
    }

    let recentW = state.workouts.suffix(8).reversed()
    if aiShareWorkoutsOptIn, !recentW.isEmpty {
      s += "\n## Recent workouts (newest first)\n"
      for w in recentW {
        s += "- \(Self.ymd(w.start)) \(w.type) · \(Int(w.durationSec/60))min · strain \(f(w.strain, 1)) · \(Int(w.kcal))kcal(\(w.kcalMethod)) · HR avg \(w.hrAvg)/peak \(w.hrMax)"
        if w.distanceKm > 0 { s += " · \(f(w.distanceKm, 2))km" }
        s += "\n"
      }
    }

    if aiShareBodyOptIn, let b = latestBodyScan {
      s += "\n## Body composition — latest InBody scan (\(Self.ymd(b.ts)))\n"
      s += "- weight \(opt(b.weightKg, "kg", 1)) · fat \(opt(b.bodyFatPct, "%", 1)) · lean \(opt(b.leanKg, "kg", 1)) · SMM \(opt(b.smmKg, "kg", 1)) · visceral \(opt(b.visceralFat, "")) · BMR \(opt(b.bmr, "kcal")) · score \(opt(b.inbodyScore, ""))\n"
      if let prev = state.bodyScans.filter({ $0.ts < b.ts }).max(by: { $0.ts < $1.ts }) {
        let dw = (b.weightKg ?? 0) - (prev.weightKg ?? 0); let df = (b.bodyFatPct ?? 0) - (prev.bodyFatPct ?? 0)
        s += "- vs previous scan: weight \(f(dw, 1))kg, fat \(f(df, 1))%\n"
      }
    }

    if aiShareFoodOptIn {
    s += "\n## Food intake today (energy IN — only what the user logged)\n"
    if let intake = intakeToday {
      s += "- Logged intake \(f(intake))kcal · budget \(f(calorieTargetKcal))kcal · burned \(f(burnedToday))kcal · net \(f(intake - burnedToday))kcal\n"
      let entries = intakeEntriesToday()
      if !entries.isEmpty { s += "- Meals: " + entries.map { "\($0.name) \(Int($0.kcal))" }.joined(separator: ", ") + "\n" }
    } else {
      s += "- NOT LOGGED. The user has entered no food/meals today, so calorie INTAKE is UNKNOWN. Never state or estimate how many calories they ate or their energy balance/net — if asked, tell them they haven't logged any meals yet and offer to help. (The 'Calories burned' number above is energy OUT, not food.)\n"
    }
    }

    if aiShareHistoryOptIn {
    let beh = behaviorsToday()
    if !beh.isEmpty {
      let lvls = state.journal.first { $0.date == WhoopBLE.today() }?.levels ?? [:]
      let formatted = beh.map { b -> String in
        if let lv = lvls[b], let lbl = BehaviorLevels.label(b, lv) { return "\(b) (\(lbl))" }
        return b
      }
      s += "\n## Logged behaviors today\n- \(formatted.joined(separator: ", "))\n"
    }
    let imp = behaviorImpacts().prefix(4).filter { abs($0.d) >= 0.2 }
    if !imp.isEmpty { s += "\n## Behavior→recovery patterns\n" + imp.map { "- '\($0.behavior)' → \($0.label)" }.joined(separator: "\n") + "\n" }
    }

    if aiShareHistoryOptIn || aiShareWorkoutsOptIn {
      s += "\n## Data readiness\n- History: \(historyDays.count) days, \(historyDays.filter { $0.sleepScore != nil }.count) nights with sleep, \(state.workouts.count) workouts. (Recovery/HRV-RHR baselines need ~7 nights; CTL/TSB/resilience ~14 days; ACWR ~28 days — treat anything below as warming-up.)\n"
    } else {
      s += "\n## Data readiness\n- Recent history and workout counts are withheld because those AI data scopes are off in Settings.\n"
    }
    return s
  }
  /// U7 — manual body weight for today (→ BMR/VO₂max context + Body trend).
  public func setWeight(_ kg: Double) {
    state.profile.weightKg = kg                              // body weight drives BMR/kcal/BMI
    let day = WhoopBLE.today()
    if let i = state.history.days.firstIndex(where: { $0.date == day }) {
      var r = state.history.days[i]; r.weight = kg; state.history.upsert(r)
    } else { state.history.upsert(DailyRecord(date: day, weight: kg)) }
    if healthShareBodyOptIn { HealthBridge.shared.writeBodyMass(kg) }                     // sync weight → Apple Health
    saveState(); bumpConfig()
  }
  /// The user's body profile (drives every personalized norm).
  public var profile: Profile { state.profile }
  public func setProfile(_ p: Profile) { var p = p; p.syncAgeFromBirth(now: Date()); state.profile = p; saveState(); refreshDailyMetrics(); bumpConfig() }
  /// Set the typical sleep window (24h local hours) that bounds main-sleep detection (anti "fake sleep"; night-shift
  /// friendly). Persists on the per-account profile so each account keeps its own schedule.
  public func setSleepWindow(startHour: Int, endHour: Int) {
    state.profile.sleepWinStartHour = min(23, max(0, startHour))
    state.profile.sleepWinEndHour = min(23, max(0, endHour))
    saveState(); bumpConfig()
  }
  /// C4/E3/F1 — food intake (kcal) for a day: sum of meal entries if any, else the manual single-number log.
  public func intakeFor(_ ymd: String) -> Double? {
    if let e = state.intakeEntries[ymd], !e.isEmpty { return e.reduce(0) { $0 + $1.kcal } }
    return state.intakeLog[ymd]
  }
  public var intakeToday: Double? { intakeFor(WhoopBLE.today()) }
  /// Manual single-number override (the quick total field). Cleared if entries exist for the day.
  public func setIntakeToday(_ kcal: Double?) {
    guard dataUnlocked else { return }     // login gate: don't log food into a locked (empty) account
    let today = WhoopBLE.today()
    if let k = kcal, k > 0 { state.intakeLog[today] = k } else { state.intakeLog[today] = nil }
    state.intakeKcal = kcal; state.intakeDate = kcal == nil ? nil : today      // keep legacy field in sync
    saveState(); bumpConfig()
  }

  // MARK: - F1: meal/entry-based intake (low-friction logging)
  public func intakeEntries(_ ymd: String) -> [IntakeEntry] {
    (state.intakeEntries[ymd] ?? []).sorted { $0.ts < $1.ts }
  }
  public func intakeEntriesToday() -> [IntakeEntry] { intakeEntries(WhoopBLE.today()) }
  public func addIntakeEntry(meal: String, name: String, kcal: Double) {
    guard dataUnlocked else { return }     // login gate: don't log food into a locked (empty) account
    guard kcal > 0, !name.isEmpty else { return }
    let today = WhoopBLE.today()
    let e = IntakeEntry(id: "\(Int(Date().timeIntervalSince1970 * 1000))-\(name)", meal: meal, name: name,
                        kcal: kcal, ts: Date().timeIntervalSince1970)
    state.intakeEntries[today, default: []].append(e)
    state.intakeLog[today] = (state.intakeEntries[today] ?? []).reduce(0) { $0 + $1.kcal }   // keep the day total in sync
    saveState(); bumpConfig()
  }
  public func removeIntakeEntry(_ id: String) {
    let today = WhoopBLE.today()
    state.intakeEntries[today]?.removeAll { $0.id == id }
    let sum = (state.intakeEntries[today] ?? []).reduce(0) { $0 + $1.kcal }
    state.intakeLog[today] = sum > 0 ? sum : nil
    saveState(); bumpConfig()
  }
  /// Distinct recent foods (most-recent first) across the last ~30 days, for one-tap re-add.
  public func recentFoods(limit: Int = 8) -> [IntakeEntry] {
    let all = (0..<30).flatMap { intakeEntries(WhoopBLE.ymd(daysAgo: $0)) }.sorted { $0.ts > $1.ts }
    var seen = Set<String>(); var out: [IntakeEntry] = []
    for e in all where !seen.contains(e.name.lowercased()) { seen.insert(e.name.lowercased()); out.append(e); if out.count >= limit { break } }
    return out
  }
  public var favoriteFoods: [IntakeEntry] { state.favoriteFoods }
  public func isFavorite(_ name: String) -> Bool { state.favoriteFoods.contains { $0.name.lowercased() == name.lowercased() } }
  public func toggleFavorite(name: String, kcal: Double) {
    if let i = state.favoriteFoods.firstIndex(where: { $0.name.lowercased() == name.lowercased() }) {
      state.favoriteFoods.remove(at: i)
    } else {
      state.favoriteFoods.append(IntakeEntry(id: "fav-\(name)", meal: "Snack", name: name, kcal: kcal, ts: 0))
    }
    saveState(); bumpConfig()
  }

  // F2 — barcode → Open Food Facts (free, no key). Returns a full nutrition breakdown (kcal + macros) per serving
  // (falls back to per-100g) or nil. The database carries protein/carbs/fat/sugar/fiber/sodium, so a scanned item
  // logs with the same macro detail as an AI photo estimate.
  public func lookupBarcode(_ code: String) async -> MealEstimate? {
    guard let url = URL(string: "https://world.openfoodfacts.org/api/v2/product/\(code).json?fields=product_name,nutriments") else { return nil }
    guard let (data, _) = try? await URLSession.shared.data(from: url),
          let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let product = obj["product"] as? [String: Any] else { return nil }
    let name = (product["product_name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "Scanned item"
    let nutr = product["nutriments"] as? [String: Any] ?? [:]
    func num(_ a: Any?) -> Double? { (a as? Double) ?? (a as? Int).map(Double.init) ?? (a as? String).flatMap(Double.init) }
    let perServing = nutr["energy-kcal_serving"] != nil           // prefer per-serving values; else per-100g
    func val(_ base: String) -> Double? { num(nutr["\(base)_serving"]) ?? (perServing ? nil : num(nutr["\(base)_100g"])) }
    guard let k = val("energy-kcal"), k > 0 else { return nil }
    return .single(name: name, kcal: k, proteinG: val("proteins"), carbsG: val("carbohydrates"), fatG: val("fat"),
                   sugarG: val("sugars"), fiberG: val("fiber"), satFatG: val("saturated-fat"),
                   sodiumMg: val("sodium").map { $0 * 1000 })     // OFF sodium is grams → mg
  }

  /// AI backend config (provider/baseURL/model + Keychain key). provider 0 Anthropic, 1 OpenAI-compatible (OpenRouter…).
  public var llmConfig: LLMConfig {
    LLMConfig(provider: state.aiProvider, baseURL: state.aiBaseURL, model: state.aiModel, apiKey: Keychain.get() ?? "")
  }
  public var aiProvider: Int { state.aiProvider }
  public var aiBaseURL: String { state.aiBaseURL }
  public var aiModel: String { state.aiModel }
  public func setAIBackend(provider: Int, baseURL: String, model: String) {
    state.aiProvider = provider; state.aiBaseURL = baseURL; state.aiModel = model; saveState(); bumpConfig()
  }
  // F3 — photo → vision nutrition-breakdown estimate (opt-in + key only). Returns a full MealEstimate or nil.
  public func estimateMealPhoto(jpegBase64: String) async -> MealEstimate? {
    guard aiVisionEnabled, llmConfig.hasKey else { return nil }
    return await LLMCoach.estimateMeal(llmConfig, jpegBase64: jpegBase64)
  }
  // Quick Meal — free-text/voice description → nutrition-breakdown estimate (opt-in + key only).
  public func estimateMealText(_ description: String) async -> MealEstimate? {
    guard aiEnabled, llmConfig.hasKey, !description.isEmpty else { return nil }
    return await LLMCoach.estimateMeal(llmConfig, description: description)
  }
  /// Log a full AI meal estimate (per-item breakdown + macros + health score + tags) as one IntakeEntry.
  public func addIntakeEntry(_ est: MealEstimate, meal: String) {
    guard dataUnlocked else { return }
    let kcal = est.nutrition.kcal
    guard kcal > 0, !est.name.isEmpty else { return }
    let today = WhoopBLE.today()
    let e = IntakeEntry(id: "\(Int(Date().timeIntervalSince1970 * 1000))-\(est.name)", meal: meal, name: est.name,
                        kcal: kcal, ts: Date().timeIntervalSince1970,
                        items: est.items.isEmpty ? nil : est.items, nutrition: est.nutrition,
                        healthScore: est.healthScore, tags: est.tags.isEmpty ? nil : est.tags)
    state.intakeEntries[today, default: []].append(e)
    state.intakeLog[today] = (state.intakeEntries[today] ?? []).reduce(0) { $0 + $1.kcal }
    saveState(); bumpConfig()
  }
  /// Today's macro totals (summed across logged entries that carry a nutrition breakdown) + the user's targets.
  public var todayMacros: (consumed: NutritionFacts, target: MacroTargets) {
    let facts = intakeEntriesToday().compactMap { $0.nutrition }
    func sum(_ k: (NutritionFacts) -> Double?) -> Double? { let v = facts.compactMap(k); return v.isEmpty ? nil : v.reduce(0,+) }
    let consumed = NutritionFacts(kcal: facts.reduce(0) { $0 + $1.kcal },
      proteinG: sum { $0.proteinG }, carbsG: sum { $0.carbsG }, fatG: sum { $0.fatG },
      sugarG: sum { $0.sugarG }, fiberG: sum { $0.fiberG }, satFatG: sum { $0.satFatG }, sodiumMg: sum { $0.sodiumMg })
    return (consumed, MacroTargets.from(targetKcal: calorieTargetKcal, weightKg: state.profile.weightKg))
  }

  /// Phase C (hybrid) — a single night-SPECIFIC sleep tip on top of the rule-based keep/improve. Grounds the LLM in
  /// tonight's actual stages/timing + the user's data so the advice isn't generic. Opt-in + key only → nil otherwise.
  public func sleepTip(deep: Int, rem: Int, light: Int, wake: Int, cycles: Int, awakenings: Int, tstH: Double) async -> String? {
    guard aiEnabled, aiShareHistoryOptIn, llmConfig.hasKey else { return nil }
    let need = live.sleepNeedH ?? 8
    let sys = "You are a concise sleep coach. Given ONE night's data, give a SINGLE most-impactful, specific, "
      + "actionable tip for tonight (≤2 sentences, no markdown, no emoji, answer-first). Use the numbers; don't restate them all."
    let u = String(format: "Last night: %.1fh asleep (need %.1fh), %d cycles, %d awakenings. Stages — deep %dm, REM %dm, light %dm, wake %dm. Age %d.",
                   tstH, need, cycles, awakenings, deep, rem, light, wake, Int(profile.ageD))
    return await LLMCoach.complete(llmConfig, system: sys, userText: u, maxTokens: 120, temperature: 0.4)
  }

  // Body composition — upload an InBody photo → AI extracts all values → logs a scan + updates the profile.
  public var bodyScans: [BodyScan] { state.bodyScans }
  public var latestBodyScan: BodyScan? { state.bodyScans.max { $0.ts < $1.ts } }
  @discardableResult public func addBodyScan(jpegBase64: String) async -> Bool {
    guard dataUnlocked else { return false }     // login gate: don't write a scan into a locked (empty) account
    guard aiVisionEnabled, llmConfig.hasKey else { return false }
    guard var scan = await LLMCoach.estimateBodyScan(llmConfig, jpegBase64: jpegBase64, ts: Date().timeIntervalSince1970)
    else { return false }
    if keepBodyScanPhotos { scan.photoJPEG = jpegBase64 }          // optional progress overlay retention
    state.bodyScans.append(scan); state.bodyScans.sort { $0.ts < $1.ts }
    if let w = scan.weightKg, w > 20, w < 400 { setWeight(w) }              // logs history + writes Apple Health
    if let bf = scan.bodyFatPct, bf > 3, bf < 60 { state.profile.bodyFatPct = bf }
    if let bmr = scan.bmr, bmr > 500 { state.profile.measuredBMR = bmr }     // measured BMR → most accurate TDEE
    if let lean = scan.leanKg, lean > 10 { leanMassKg = lean }
    saveState(); bumpConfig()
    return true
  }
  public func deleteBodyScan(_ id: String) { state.bodyScans.removeAll { $0.id == id }; saveState(); bumpConfig() }
  public func deleteAllBodyScans() { state.bodyScans.removeAll(); saveState(); bumpConfig() }
  public func deleteBodyScanPhoto(_ id: String) {
    guard let i = state.bodyScans.firstIndex(where: { $0.id == id }) else { return }
    state.bodyScans[i].photoJPEG = nil
    saveState(); bumpConfig()
  }

  /// Calorie goal: 0 lose / 1 maintain / 2 gain → daily INTAKE target = TDEE + offset (a budget to stay under, not a
  /// number to "reach"). Lose = −500 (≈0.5 kg/wk), gain = +300.
  public var calorieGoal: Int { state.calorieGoal }
  public func setCalorieGoal(_ g: Int) { state.calorieGoal = min(2, max(0, g)); saveState(); bumpConfig() }
  public var calorieTargetKcal: Double { state.profile.tdee + [-500.0, 0, 300][min(2, max(0, state.calorieGoal))] }

  // Data-readiness — how much history exists, for the 🔒 "available in N nights/days" gates on warm-up metrics.
  public var nightsCount: Int { state.history.days.filter { $0.sleepScore != nil }.count }
  public var daysCount: Int { state.history.days.count }
  public var activitiesCount: Int { state.workouts.count }
  public func lockRemaining(_ m: ReadyMetric) -> Int {
    DataReadiness.remaining(m, nights: nightsCount, days: daysCount, activities: activitiesCount)
  }
  public func isLocked(_ m: ReadyMetric) -> Bool { lockRemaining(m) > 0 }

  /// Active energy burned today (motion/HR above rest + EPOC afterburn) — the "calories out" you control. Durable.
  public var activeBurnToday: Double { todayActiveKcal + epocToday }
  /// Apple-style daily Move goal (active kcal), independent of eating.
  public var moveGoal: Int { state.moveGoal }
  public func setMoveGoal(_ g: Int) { state.moveGoal = min(2000, max(100, g)); saveState(); bumpConfig() }
  /// Burn-to-balance: how much MORE you must burn today so intake doesn't exceed your food budget (no double-count —
  /// the budget already bakes in your goal deficit, so this only kicks in when you eat OVER budget).
  /// Returns (overBudget kcal, alreadyBurned active kcal, stillNeeded kcal).
  public func burnToBalance() -> (over: Double, done: Double, need: Double) {
    let over = max(0, (intakeToday ?? 0) - calorieTargetKcal)
    let done = activeBurnToday
    return (over, done, max(0, over - done))
  }

  /// Auto-assign the meal bucket by local time (so Quick Meal needs zero extra taps).
  public func mealByTime() -> String {
    switch Calendar.current.component(.hour, from: Date()) {
    case 4..<11: return "Breakfast"; case 11..<15: return "Lunch"; case 15..<18: return "Snack"
    default: return "Dinner"
    }
  }
  /// E2/E4 — best estimate of energy BURNED on a day. Today = resting-so-far + active + EPOC; past = stored daily kcal.
  public func burnedFor(_ ymd: String) -> Double {
    if ymd == WhoopBLE.today() {
      let mins = Date().timeIntervalSince(Calendar.current.startOfDay(for: Date())) / 60
      return state.profile.bmr / 1440 * mins + todayActiveKcal + epocToday    // durable active (survives relaunch)
    }
    return state.history.days.first { $0.date == ymd }?.kcal ?? 0
  }
  public var burnedToday: Double { burnedFor(WhoopBLE.today()) }
  public func intakeYesterday() -> Double? { intakeFor(WhoopBLE.ymd(daysAgo: 1)) }
  public func burnedYesterday() -> Double { burnedFor(WhoopBLE.ymd(daysAgo: 1)) }
  /// C2 — today's EPOC ("afterburn") kcal summed across today's logged sessions.
  public var epocToday: Double {
    workouts.filter { Calendar.current.isDateInToday(Date(timeIntervalSince1970: $0.start)) }
      .reduce(0) { $0 + Physiology.epocKcal(strain: $1.strain, activeKcal: $1.kcal) }
  }
  /// Live, personalized analysis of a metric/score for its summary card.
  /// Recompute live metrics and notify observers (used by the per-card Refresh button).
  public func refreshMetrics() { refreshDailyMetrics(); bumpConfig() }
  /// Manual "pull latest" for Today's Load: high-water-banks the live totals AND any just-finished workout's
  /// zone minutes / strain / kcal into today's record (`bankLiveIntoToday`), recomputes daily metrics, republishes.
  /// Fixes the lag where Time-in-Zone / Training Effect don't reflect a workout until the next per-minute sample.
  public func refreshLoadNow() {
    if bankLiveIntoToday() { saveState() }
    refreshDailyMetrics()
    bumpConfig()
  }

  /// Oura-style decomposition of Recovery into weighted contributors (HRV/RHR/Resp/Sleep) for "what's driving it".
  public func recoveryContributors() -> [RecoveryContributor]? {
    guard let r = state.history.last else { return nil }
    return RecoveryEngine.contributors(r, state: state)
  }

  public func analysis(_ key: String) -> SummaryCard {
    let h = state.history; let p = state.profile; let th = Loc.shared.lang == .th
    // condition #4 — exclude confounder-tagged nights from the rolling baseline (a contaminated night shouldn't
    // set your "normal" range). Covers the new Journal negatives too so they feed baseline-exclusion + the
    // "Today's X may affect this" annotation, not just the Impacts/AI dossier.
    let confounders: Set<String> = ["alcohol", "travel", "late_meal", "stress",
                                    "sick", "caffeine_late", "nicotine", "high_sugar", "heavy_dinner"]
    let badDates = Set(state.journal.filter { !Set($0.behaviors).isDisjoint(with: confounders) }.map { $0.date })
    let clean = h.days.filter { !badDates.contains($0.date) }
    func stats(_ a: [Double]) -> (Double?, Double?) {
      guard a.count >= 7 else { return (nil, nil) }
      let m = a.reduce(0, +) / Double(a.count)
      let sd = (a.map { ($0 - m) * ($0 - m) }.reduce(0, +) / Double(a.count)).squareRoot()
      return (m, sd)
    }
    // Night-domain metrics: if LAST NIGHT didn't finalize (today's record has no sleep), don't analyze a stale older
    // night — say so plainly (mirrors the Sleep card's "incomplete night" indicator). HRV still has a live daytime value.
    let lastNightDone = (todayRecord?.sleepScore != nil)
    if !lastNightDone, key == "recovery" || key == "sleep" {
      let mins = nightBufferCount
      let detail = mins >= 45
        ? String(format: L("Last night didn't finish capturing — only %.1f h. Keep the strap connected overnight (close any other app using your strap) or tap Sync from strap in Settings › Device."), Double(mins) / 60)
        : L("This updates after your sleep is recorded for the night.")
      return SummaryCard(.info, L("Waiting for last night's data"), detail, confidence: .low)
    }
    let card: SummaryCard
    switch key {
    case "hrv": let (m, s) = stats(clean.rmssd); card = Analysis.summary(key, value: live.rmssd, profile: p, baselineMean: m, baselineSD: s, thai: th)
    case "rhr": let (m, s) = stats(clean.compactMap { $0.rhr }); card = Analysis.summary(key, value: h.last?.rhr, profile: p, baselineMean: m, baselineSD: s, thai: th)
    case "temp": let (m, s) = stats(clean.compactMap { $0.skinTemp }); card = Analysis.summary(key, value: live.tempC, profile: p, baselineMean: m, baselineSD: s, thai: th)
    case "resp": let (m, s) = stats(clean.compactMap { $0.resp }); card = Analysis.summary(key, value: h.last?.resp, profile: p, baselineMean: m, baselineSD: s, thai: th)
    case "recovery": card = Analysis.summary(key, value: recovery?.recovery, profile: p, thai: th)
    case "readiness": card = Analysis.summary(key, value: live.readiness, profile: p, thai: th)
    case "strain": card = Analysis.summary(key, value: todayStrain, profile: p, thai: th)   // durable (matches the headline)
    case "sleep": card = Analysis.summary(key, value: h.last?.sleepScore, profile: p, thai: th)
    case "vo2": card = Analysis.summary(key, value: live.vo2max, profile: p, thai: th)
    case "stress": card = Analysis.summary(key, value: live.stressLevel, profile: p, thai: th)
    case "energy": card = Analysis.summary(key, value: live.energy, profile: p, thai: th)
    case "kcal": card = Analysis.summary(key, value: burnedToday > 0 ? burnedToday : nil, profile: p, thai: th)   // durable (survives relaunch / not-streaming), matches the headline
    case "steps": card = Analysis.summary(key, value: todaySteps > 0 ? Double(todaySteps) : nil, profile: p, thai: th)
    case "tsb": card = Analysis.summary(key, value: live.tsb, profile: p, thai: th)
    case "sri": card = Analysis.summary(key, value: live.sri, profile: p, thai: th)
    case "weight": card = Analysis.summary(key, value: h.days.compactMap { $0.weight }.last, profile: p, thai: th)
    case "spo2": card = Analysis.summary(key, value: live.spo2, profile: p, thai: th)
    case "hr": card = Analysis.summary(key, value: live.hr.map(Double.init), profile: p, thai: th)
    default: card = Analysis.summary(key, value: nil, profile: p, thai: th)
    }
    var note = card.note
    // P5 — activity-aware context (strain target remaining / tonight's sleep need / yesterday's load)
    let aNote = activityNote(key, th: th)
    if !aNote.isEmpty { note = note.isEmpty ? aNote : note + " " + aNote }
    if key == "hrv", live.hrvSource == "ppg" {
      let q = live.hrvQuality.map { " (quality \($0)%)" } ?? ""
      let extra = th ? "HRV เธเธตเนเธกเธฒเธเธฒเธ PPG fallback; เธขเธทเธเธขเธฑเธเธ”เนเธงเธขเน€เธ—เธฃเธเธ”เน/RR" : "This HRV is from the PPG fallback; confirm with trend/RR data."
      let extraWithQuality = q.isEmpty ? extra : extra + q
      note = note.isEmpty ? extraWithQuality : note + " " + extraWithQuality
    }
    // annotate when today carries a confounder tag (condition #4).
    let todayTags = Set(state.journal.first { $0.date == WhoopBLE.today() }?.behaviors ?? []).intersection(confounders)
    if let tag = todayTags.sorted().first, ["hrv", "rhr", "temp", "resp", "recovery", "sleep", "stress"].contains(key) {
      let pretty = tag.replacingOccurrences(of: "_", with: " ")   // "caffeine_late" → "caffeine late"
      let extra = th ? "วันนี้มี \(pretty) อาจมีผลต่อค่านี้" : "Today's \(pretty) may affect this."
      note = note.isEmpty ? extra : note + " " + extra
    }
    return SummaryCard(card.status, card.headline, card.detail, card.action, confidence: card.confidence, note: note)
  }

  /// P5 — activity-aware addendum: how today's load shifts the verdict (rule-based).
  private func activityNote(_ key: String, th: Bool) -> String {
    switch key {
    case "strain":
      guard let t = live.strainTarget else { return "" }
      let remain = t - todayStrain
      if remain <= 0.5 { return th ? "ถึงเป้า strain แล้ว — เบาได้" : "You've hit your strain target — ease off." }
      return th ? "เป้าวันนี้ ~\(Int(t)) · เหลืออีก ~\(String(format: "%.1f", remain))"
                : "Target ~\(Int(t)) · ~\(String(format: "%.1f", remain)) to go."
    case "sleep":
      guard let n = live.sleepNeedH else { return "" }
      return th ? "คืนนี้ตั้งเป้านอน ~\(String(format: "%.1f", n)) ชม. (รวม strain วันนี้)"
                : "Aim ~\(String(format: "%.1f", n)) h tonight (incl. today's strain)."
    case "recovery":
      let prior = state.history.days.dropLast().last?.dayStrain ?? 0
      if prior >= 12 { return th ? "ภาระเมื่อวาน (strain \(String(format: "%.0f", prior))) มีส่วนต่อค่านี้"
                                 : "Yesterday's load (strain \(String(format: "%.0f", prior))) factored in." }
      return ""
    default: return ""
    }
  }
  public func behaviorImpacts() -> [BehaviorImpact] { JournalEngine.allImpacts(journal: state.journal, history: state.history) }
  /// U7 — toggle a behavior on today's journal entry. Leveled behaviors default to level 1 when logged
  /// and have their level cleared when un-logged (phase 2).
  public func toggleBehavior(_ b: String) {
    let day = WhoopBLE.today()
    if let i = state.journal.firstIndex(where: { $0.date == day }) {
      if let j = state.journal[i].behaviors.firstIndex(of: b) {
        state.journal[i].behaviors.remove(at: j); state.journal[i].levels[b] = nil
      } else {
        state.journal[i].behaviors.append(b)
        if BehaviorLevels.hasLevels(b) { state.journal[i].levels[b] = 1 }
      }
    } else {
      var lvl: [String: Int] = [:]; if BehaviorLevels.hasLevels(b) { lvl[b] = 1 }
      state.journal.append(JournalEntry(date: day, behaviors: [b], levels: lvl))
    }
    saveState(); bumpConfig()
  }
  /// Phase 2 — set the amount/level for a (leveled) behavior on today, logging it if not already.
  public func setBehaviorLevel(_ b: String, _ level: Int) {
    let day = WhoopBLE.today()
    if let i = state.journal.firstIndex(where: { $0.date == day }) {
      if !state.journal[i].behaviors.contains(b) { state.journal[i].behaviors.append(b) }
      state.journal[i].levels[b] = level
    } else {
      state.journal.append(JournalEntry(date: day, behaviors: [b], levels: [b: level]))
    }
    saveState(); bumpConfig()
  }
  public func behaviorLevelToday(_ b: String) -> Int? { state.journal.first { $0.date == WhoopBLE.today() }?.levels[b] }
  public func behaviorsToday() -> [String] { state.journal.first { $0.date == WhoopBLE.today() }?.behaviors ?? [] }
  /// Distinct days with ≥1 logged behavior — drives the Journal card's progress footer / Impacts unlock.
  public var journaledDays: Int { state.journal.filter { !$0.behaviors.isEmpty }.count }
  // MARK: - Account-scoped storage (multi-account, LOCAL only). Each account = `whoop_state_<id>.json`.
  private static var appSupportDir: URL {
    let fm = FileManager.default
    let dir = (try? fm.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true))
      ?? fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
    var isDir: ObjCBool = false
    if !fm.fileExists(atPath: dir.path, isDirectory: &isDir) {
      try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    var v = URLResourceValues(); v.isExcludedFromBackup = true
    var mdir = dir; try? mdir.setResourceValues(v)
    return dir
  }
  private static var docsDir: URL { FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0] }
  /// Active account id — set by migration (in loadState); mirrored to UserDefaults for cheap path reads.
  static var activeAccountID: String { UserDefaults.standard.string(forKey: "active_account") ?? "default" }
  private static func scopedStateURL(_ id: String) -> URL { appSupportDir.appendingPathComponent("whoop_state_\(id).json") }
  private static var accountsURL: URL { appSupportDir.appendingPathComponent("accounts.json") }
  private static var backupStateURL: URL { appSupportDir.appendingPathComponent("whoop_state.backup.json") }
  private static var legacyStateURL: URL { appSupportDir.appendingPathComponent("whoop_state.json") }  // pre-account single file
  private static var protectedStateURL: URL { scopedStateURL(activeAccountID) }
  private static var protectedStateWriteOptions: Data.WritingOptions {
    #if os(iOS)
    return [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
    #else
    return [.atomic]
    #endif
  }
  private static func writeProtected(_ data: Data, to url: URL) throws {
    try data.write(to: url, options: protectedStateWriteOptions)
    var v = URLResourceValues(); v.isExcludedFromBackup = true
    var m = url; try? m.setResourceValues(v)
  }
  private static func writeProtectedStateData(_ data: Data) throws { try writeProtected(data, to: protectedStateURL) }
  private static func clearProtectedStateStore() { try? FileManager.default.removeItem(at: protectedStateURL) }

  static func loadRegistry() -> AccountRegistry {
    (try? Data(contentsOf: accountsURL)).flatMap { try? JSONDecoder().decode(AccountRegistry.self, from: $0) }
      ?? AccountRegistry()
  }
  static func saveRegistry(_ reg: AccountRegistry) {
    if let d = try? JSONEncoder().encode(reg) { try? writeProtected(d, to: accountsURL) }
    UserDefaults.standard.set(reg.activeID, forKey: "active_account")
  }
  /// One-time, NON-DESTRUCTIVE migration: the pre-account single `whoop_state.json` (or legacy UserDefaults blob)
  /// becomes "Account 1". Backs up the old file and only removes it AFTER the scoped copy is written. Idempotent.
  static func ensureMigratedActiveID() -> String {
    let reg = loadRegistry()
    if let a = reg.activeID, reg.accounts.contains(where: { $0.id == a }) {
      UserDefaults.standard.set(a, forKey: "active_account"); return a
    }
    let id = UUID().uuidString
    let now = Date().timeIntervalSince1970
    let scoped = scopedStateURL(id)
    // 1) recover old data (protected single file OR legacy UserDefaults) → backup, then write to the scoped path
    if let d = try? Data(contentsOf: legacyStateURL) {
      try? writeProtected(d, to: backupStateURL)
      if (try? writeProtected(d, to: scoped)) != nil { try? FileManager.default.removeItem(at: legacyStateURL) }
    } else if let d = UserDefaults.standard.data(forKey: "whoop_state") {
      try? writeProtected(d, to: backupStateURL)
      if (try? writeProtected(d, to: scoped)) != nil { UserDefaults.standard.removeObject(forKey: "whoop_state") }
    }
    // 2) move pre-account transient files under this account
    for (legacy, scopedName) in [("active_workout.json", "active_workout_\(id).json"),
                                 ("dayhrlog.json", "dayhrlog_\(id).json"),
                                 ("liveday.json", "liveday_\(id).json"),
                                 ("nightbuffer.json", "nightbuffer_\(id).json")] {
      let from = docsDir.appendingPathComponent(legacy); let to = docsDir.appendingPathComponent(scopedName)
      if FileManager.default.fileExists(atPath: from.path), !FileManager.default.fileExists(atPath: to.path) {
        try? FileManager.default.moveItem(at: from, to: to)
      }
    }
    // 3) bind the current strap + name "Account 1" from existing settings
    let strap = UserDefaults.standard.string(forKey: "preferred_strap")
    let nm = UserDefaults.standard.string(forKey: "user_name").flatMap { $0.isEmpty ? nil : $0 } ?? "Account 1"
    let out = AccountStore.bootstrap(id: id, name: nm, strapID: strap, now: now)
    saveRegistry(out)
    return id
  }
  /// Guarantee unique WorkoutSession ids. id = start-timestamp, so a manual log overlapping an auto-detected
  /// session can collide; duplicate ids crash the Activities list (SwiftUI ForEach over duplicate IDs). Heal any
  /// already-persisted duplicates on load (keep first), so a crash-looping install recovers after this update.
  static func dedupWorkouts(_ w: [WorkoutSession]) -> [WorkoutSession] {
    var seen = Set<String>(); return w.filter { seen.insert($0.id).inserted }
  }
  static func loadState() -> PersistedState {
    let id = ensureMigratedActiveID()
    migrateAccountScopedResources(id)
    if let d = try? Data(contentsOf: scopedStateURL(id)),
       var s = try? JSONDecoder().decode(PersistedState.self, from: d) { s.profile.syncAgeFromBirth(now: Date()); s.workouts = dedupWorkouts(s.workouts); return s }
    return PersistedState()
  }
  /// Launch-time state for the login gate: ALWAYS run the (non-destructive) account migration so the registry
  /// exists, but only LOAD the account's data into memory when UNLOCKED. Locked (no persisted identity) → empty,
  /// so every screen renders blank until sign-in. (Demo never hits this — it uses its own instance + `loadMock`.)
  static func bootState() -> PersistedState {
    let id = ensureMigratedActiveID()
    migrateAccountScopedResources(id)
    guard hasPersistedIdentity() else { return PersistedState() }
    if let d = try? Data(contentsOf: scopedStateURL(id)),
       var s = try? JSONDecoder().decode(PersistedState.self, from: d) { s.profile.syncAgeFromBirth(now: Date()); s.workouts = dedupWorkouts(s.workouts); return s }
    return PersistedState()
  }
  /// One-time: fold the pre-account GLOBAL theme / AI key / chat log into the active account (Account 1). Idempotent.
  private static func migrateAccountScopedResources(_ id: String) {
    let flag = "acct_resources_migrated_v1"
    guard !UserDefaults.standard.bool(forKey: flag) else { return }
    if UserDefaults.standard.string(forKey: "theme_accent_rgb_\(id)") == nil,
       let g = UserDefaults.standard.string(forKey: "theme_accent_rgb") {
      UserDefaults.standard.set(g, forKey: "theme_accent_rgb_\(id)")
    }
    Keychain.migrateGlobalToAccount(id)
    let from = docsDir.appendingPathComponent("chatlog.json")
    let to = docsDir.appendingPathComponent("chatlog_\(id).json")
    if FileManager.default.fileExists(atPath: from.path), !FileManager.default.fileExists(atPath: to.path) {
      try? FileManager.default.moveItem(at: from, to: to)
    }
    UserDefaults.standard.set(true, forKey: flag)
  }
  /// True while the App-Review "Preview with sample data" demo mode is active — blocks ALL disk writes so the
  /// transient mock never overwrites a real account's saved state. Reset by signing in / relaunch.
  public var demoPreviewActive = false
  private func saveState() {
    guard !demoPreviewActive else { return }   // demo preview is transient — never persist mock data
    guard dataUnlocked else { return }     // locked → `state` is empty; never clobber the account's saved file
    if let d = try? JSONEncoder().encode(state) { try? WhoopBLE.writeProtectedStateData(d) }
  }

  // MARK: - E2EE sync hooks (PLAN-E2EE-SYNC.md). The snapshot encrypted on-device = the active account's
  // PersistedState JSON (exactly what `saveState()` writes). Restore decodes + persists + re-publishes.
  /// A stable per-INSTALL device id (random UUID, kept in the Keychain so it survives app deletion of files).
  public static var e2eeDeviceID: String {
    Keychain.secretOrCreate("e2ee_device_id", make: { UUID().uuidString })
  }
  /// The current account snapshot to encrypt + sync.
  public func e2eeSnapshot() -> Data? { try? JSONEncoder().encode(state) }
  /// Replace local state from a decrypted snapshot (post-sync / recovery restore). Re-publishes on the main actor.
  @discardableResult
  public func e2eeRestore(_ data: Data) -> Bool {
    guard var s = try? JSONDecoder().decode(PersistedState.self, from: data) else { return false }
    s.workouts = WhoopBLE.dedupWorkouts(s.workouts)   // a snapshot saved while corrupted (dup WorkoutSession.id) must heal on restore too — loadState/bootState already do this
    state = s; saveState()
    DispatchQueue.main.async { self.bumpConfig() }
    return true
  }
  public func clearTransientRestartBuffers() {
    clearActiveWorkout()
    try? FileManager.default.removeItem(at: dayHRLogURL)
    try? FileManager.default.removeItem(at: liveDayURL)
    clearNightBuffer()
  }
  private var protectedFileWriteOptions: Data.WritingOptions {
    #if os(iOS)
    return [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
    #else
    return [.atomic]
    #endif
  }
  /// U6 — strap-native alarm (SetAlarmTime=66, openwhoop frame): fires haptic at `time` phone-independently.
  @discardableResult
  public func setStrapAlarm(at time: Date) -> Bool {
    let t = UInt32(time.timeIntervalSince1970)
    let le: [UInt8] = [UInt8(t & 0xFF), UInt8((t >> 8) & 0xFF), UInt8((t >> 16) & 0xFF), UInt8((t >> 24) & 0xFF)]
    return write(cmd: 66, data: [0x04, 0x01] + le + [0, 0, 0x2f, 0x98, 0, 0, 0, 0, 0, 0, 0, 0, 0x07, 0x1e, 0],
                 intent: .strapAlarm)
  }
  /// Fire the strap's haptic NOW (openwhoop pattern 0x982f — RunHapticPatternMaverick=19). Also the alarm buzz.
  public func buzz() { write(cmd: 19, data: [0x01, 0x2f, 0x98, 0, 0, 0, 0, 0, 0, 0, 0, 0x01, 0x00], intent: .haptic) }
  /// Clear the on-strap alarm (DisableAlarm=69).
  public func disableStrapAlarm() { write(cmd: 69, data: [], intent: .strapAlarm) }

  // ── Smart haptic alarm (WHOOP-style): native strap alarm at the target (fires even if the phone is away) +
  //    an opportunistic EARLY haptic wake during light sleep within the 30-min window before it. ──
  @Published public var alarmEnabled = UserDefaults.standard.bool(forKey: "alarm_on")
  @Published public var alarmMinute = UserDefaults.standard.object(forKey: "alarm_min") as? Int ?? 390   // 06:30
  @Published public var alarmSmart = UserDefaults.standard.object(forKey: "alarm_smart") as? Bool ?? true
  private var alarmArmedUnix: UInt32 = 0                     // last target written to the strap (re-arms when it changes)
  var recentMotionG = 0.0                                    // last completed minute's max |accel|−1g (light-sleep signal)
  public func setAlarm(enabled: Bool, minute: Int, smart: Bool) {
    alarmEnabled = enabled; alarmMinute = min(1439, max(0, minute)); alarmSmart = smart
    UserDefaults.standard.set(enabled, forKey: "alarm_on")
    UserDefaults.standard.set(alarmMinute, forKey: "alarm_min")
    UserDefaults.standard.set(smart, forKey: "alarm_smart")
    if !enabled { disableStrapAlarm(); alarmArmedUnix = 0; Notifier.cancelAlarm() }
    else { Notifier.requestAuth(); alarmTick(); Notifier.scheduleAlarm(minuteOfDay: alarmMinute) }   // ask for notif permission + strap haptic + phone fallback
    bumpConfig()
  }
  /// The next alarm occurrence (today if still ahead, else tomorrow).
  public var alarmTarget: Date? {
    guard alarmEnabled else { return nil }
    var c = Calendar.current.dateComponents([.year, .month, .day], from: Date())
    c.hour = alarmMinute / 60; c.minute = alarmMinute % 60; c.second = 0
    guard var t = Calendar.current.date(from: c) else { return nil }
    if t <= Date() { t = t.addingTimeInterval(86400) }
    return t
  }
  /// Called per minute (BLE-notification-driven, so it works in the background) + on the 3 s tick.
  func alarmTick() {
    guard alarmEnabled, live.connected, let target = alarmTarget else { return }
    let unix = UInt32(target.timeIntervalSince1970)
    if alarmArmedUnix != unix, setStrapAlarm(at: target) { alarmArmedUnix = unix }   // arm / daily re-arm (one-shot payload)
    // Smart early wake: ≤30 min before target, clearly asleep (≥1 h of night buffer), and MOVING a little (light sleep).
    let untilSec = target.timeIntervalSinceNow
    let firedKey = "alarm_fired_" + WhoopBLE.today()
    if alarmSmart, untilSec > 0, untilSec <= 1800, nightBuffer.count >= 60, recentMotionG > 0.04,
       UserDefaults.standard.string(forKey: firedKey) == nil {
      UserDefaults.standard.set("1", forKey: firedKey)
      buzz()                                                  // triple buzz, spaced — gentle light-sleep wake
      DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in self?.buzz() }
      DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) { [weak self] in self?.buzz() }
      disableStrapAlarm(); alarmArmedUnix = 0                 // don't double-fire at the target (re-arms tomorrow)
      let hm = String(format: "%02d:%02d", alarmMinute / 60, alarmMinute % 60)
      Notifier.fire(id: "smartalarm-\(WhoopBLE.today())", title: "Smart alarm — light-sleep wake",
                    body: "Buzzed you \(Int(untilSec / 60)) min before your \(hm) alarm during light sleep.")
    }
  }
  // ── Bedtime alarm (2nd alarm): a wrist buzz + phone reminder at a set bedtime to wind down. The strap's ONE native
  //    alarm slot (cmd66) is used by the WAKE alarm, so bedtime buzzes app-side (cmd19) when connected — fine because
  //    in the evening the user is awake and the strap is connected. A daily phone notification backs it up. ──
  @Published public var bedtimeAlarmEnabled = UserDefaults.standard.bool(forKey: "bedtime_alarm_on")
  @Published public var bedtimeMinute = UserDefaults.standard.object(forKey: "bedtime_alarm_min") as? Int ?? 1320   // 22:00
  public func setBedtimeAlarm(enabled: Bool, minute: Int) {
    bedtimeAlarmEnabled = enabled; bedtimeMinute = min(1439, max(0, minute))
    UserDefaults.standard.set(enabled, forKey: "bedtime_alarm_on")
    UserDefaults.standard.set(bedtimeMinute, forKey: "bedtime_alarm_min")
    if enabled { Notifier.requestAuth(); Notifier.scheduleBedtime(minuteOfDay: bedtimeMinute) } else { Notifier.cancelBedtime() }
    bumpConfig()
  }
  /// Next bedtime occurrence (today if still ahead, else tomorrow) — for the UI footer.
  public var bedtimeTarget: Date? {
    guard bedtimeAlarmEnabled else { return nil }
    var c = Calendar.current.dateComponents([.year, .month, .day], from: Date())
    c.hour = bedtimeMinute / 60; c.minute = bedtimeMinute % 60; c.second = 0
    guard var t = Calendar.current.date(from: c) else { return nil }
    if t <= Date() { t = t.addingTimeInterval(86400) }
    return t
  }
  /// Per-minute (BLE-driven → works in background) + on connect: buzz the wrist once when the bedtime minute arrives.
  func bedtimeTick() {
    guard bedtimeAlarmEnabled, live.connected else { return }
    let mins = Calendar.current.component(.hour, from: Date()) * 60 + Calendar.current.component(.minute, from: Date())
    let firedKey = "bedtime_fired_" + WhoopBLE.today()
    guard mins >= bedtimeMinute, mins <= bedtimeMinute + 5,                 // small catch-up window for a missed tick
          UserDefaults.standard.string(forKey: firedKey) == nil else { return }
    UserDefaults.standard.set("1", forKey: firedKey)
    buzz()                                                                  // triple buzz, spaced — same feel as the wake alarm
    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in self?.buzz() }
    DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) { [weak self] in self?.buzz() }
    let hm = String(format: "%02d:%02d", bedtimeMinute / 60, bedtimeMinute % 60)
    Notifier.fire(id: "bedtime-\(WhoopBLE.today())", title: "Bedtime", body: "It's \(hm) — time to wind down for sleep.")
  }
  /// U6 — device control (verify on device): reboot a hung strap, request extended custom battery info.
  public func rebootStrap() { write(cmd: 29, data: [], intent: .reboot) }
  public func requestBattery() { write(cmd: 98, data: [], intent: .deviceStatus) }

  /// U3 — start a workout session: accumulate per-session strain/HR/zones/kcal + run an elapsed timer.
  @Published public var activeWorkoutType = "Cardio"          // chosen in WorkoutActiveView
  // Apple Health connection (Settings button).
  // default ON (the app-side intent). iOS STILL requires the user to grant HealthKit permission in the system dialog
  // (tap "Connect" / first use) — these flags ON alone do not move any data without that grant.
  @Published public var healthShareVitalsOptIn = (UserDefaults.standard.object(forKey: "health_share_vitals_optin") as? Bool) ?? true
  @Published public var healthShareSleepOptIn = (UserDefaults.standard.object(forKey: "health_share_sleep_optin") as? Bool) ?? true
  @Published public var healthShareActivityOptIn = (UserDefaults.standard.object(forKey: "health_share_activity_optin") as? Bool) ?? true
  @Published public var healthShareBodyOptIn = (UserDefaults.standard.object(forKey: "health_share_body_optin") as? Bool) ?? true
  @Published public var healthReadStepsOptIn = (UserDefaults.standard.object(forKey: "health_read_steps_optin") as? Bool) ?? true
  public func setHealthShareVitalsOptIn(_ enabled: Bool) {
    healthShareVitalsOptIn = enabled; UserDefaults.standard.set(enabled, forKey: "health_share_vitals_optin"); bumpConfig()
  }
  public func setHealthShareSleepOptIn(_ enabled: Bool) {
    healthShareSleepOptIn = enabled; UserDefaults.standard.set(enabled, forKey: "health_share_sleep_optin"); bumpConfig()
  }
  public func setHealthShareActivityOptIn(_ enabled: Bool) {
    healthShareActivityOptIn = enabled; UserDefaults.standard.set(enabled, forKey: "health_share_activity_optin"); bumpConfig()
  }
  public func setHealthShareBodyOptIn(_ enabled: Bool) {
    healthShareBodyOptIn = enabled; UserDefaults.standard.set(enabled, forKey: "health_share_body_optin"); bumpConfig()
  }
  public func setHealthReadStepsOptIn(_ enabled: Bool) {
    healthReadStepsOptIn = enabled; UserDefaults.standard.set(enabled, forKey: "health_read_steps_optin"); bumpConfig()
  }
  public var healthAnyScopeEnabled: Bool {
    healthShareVitalsOptIn || healthShareSleepOptIn || healthShareActivityOptIn || healthShareBodyOptIn
      || healthReadStepsOptIn
  }
  public var healthAvailable: Bool { HealthBridge.shared.isAvailable }
  public var healthConnected: Bool { HealthBridge.shared.shareAuthorized() }
  public var healthWriteOK: Int { HealthBridge.shared.writeOK }
  public var healthWriteFail: Int { HealthBridge.shared.writeFail }
  public var healthLastError: String? { HealthBridge.shared.lastError }
  public var healthLastWriteTS: Double { HealthBridge.shared.lastWriteTS }
  public func connectHealth() {
    guard healthAnyScopeEnabled else { bumpConfig(); return }
    HealthBridge.shared.requestAuth(shareVitals: healthShareVitalsOptIn, shareSleep: healthShareSleepOptIn,
      shareActivity: healthShareActivityOptIn, shareBody: healthShareBodyOptIn,
      readBody: false, readSteps: healthReadStepsOptIn) { [weak self] in
        self?.bumpConfig(); self?.importFromHealth()
      }
  }

  /// Read back from Apple Health: today's step total (iPhone pedometer) → supplements our strap steps (fills gaps
  /// when the strap is off).
  @Published public private(set) var healthStepsToday = 0
  @Published public private(set) var leanMassKg = 0.0          // latest lean body mass from a body scan (InBody photo OCR)
  // Apple Health → body-composition import is REMOVED (per product decision): body comp is photo-OCR ONLY — we never
  // read weight/body-fat/lean from Apple Health. Only iPhone steps are read back here.
  public func importFromHealth() {
    if healthReadStepsOptIn {
      HealthBridge.shared.readTodaySteps { [weak self] n in
        if n > (self?.healthStepsToday ?? 0) { self?.healthStepsToday = n; self?.bumpConfig() }
      }
    }
  }

  /// Remove a logged workout (e.g. a phantom auto-detected one). Day high-water marks aren't lowered, but it leaves
  /// the Activity list + per-type rollups; recomputes history-derived metrics.
  public func deleteWorkout(_ id: String) {
    state.workouts.removeAll { $0.id == id }
    saveState(); refreshDailyMetrics(); bumpConfig()
  }

  // Live workout metrics (real-time, while a session is active) — drive the Start-Workout timer screen.
  public var workoutKcal: Double { workoutAcc?.kcalLive ?? 0 }
  public var workoutAvgHR: Int { workoutAcc?.avgHRLive ?? 0 }
  public var workoutPeakHR: Int { workoutAcc?.peakHRLive ?? 0 }
  public var workoutSteps: Int { max(0, live.steps - workoutStartSteps) }
  public var workoutDistanceKm: Double { Double(workoutSteps) * (heightCm * 0.414 / 100) / 1000 }   // stride ≈ 0.414×height
  /// P4 — pause/resume the session (lock-screen button OR in-app). Time, calories, strain and the interval all freeze;
  /// on resume the starts shift forward by the paused duration so nothing jumps.
  public func toggleWorkoutPause() {
    guard activeWorkout else { return }
    let now = Date().timeIntervalSince1970
    if workoutPaused {
      let gap = now - workoutPausedAt
      workoutStart += gap; if intervalRoundStart > 0 { intervalRoundStart += gap }   // shift past the pause
      workoutPaused = false; rescheduleIntervals()
    } else {
      workoutPausedAt = now; workoutPaused = true; Notifier.cancelIntervals()
    }
    buzz()
    #if os(iOS)
    if #available(iOS 16.2, *) { pushLiveActivity(force: true) }
    #endif
  }
  /// Record a lap/split — the segment since the last lap. Used at interval-round completions AND by a manual Lap press
  /// during a continuous workout. The dur guard ignores accidental double-presses / 0-length segments.
  public func recordLap() {
    guard activeWorkout, let acc = workoutAcc else { return }
    let now = Date().timeIntervalSince1970, dur = now - lapStartTs
    guard dur > 1.5 else { return }
    let avg = lapHRCount > 0 ? Int(Double(lapHRSum) / Double(lapHRCount)) : (live.hr ?? 0)
    workoutLaps.append(Lap(index: workoutLaps.count + 1, durationSec: dur,
                           distanceKm: max(0, workoutDistanceKm - lapStartDistKm),
                           avgHR: avg, kcal: max(0, Int(acc.kcalLive) - lapStartKcal)))
    lapStartTs = now; lapStartDistKm = workoutDistanceKm; lapStartKcal = Int(acc.kcalLive); lapHRSum = 0; lapHRCount = 0
  }
  /// Context-aware "Lap" action (lock-screen + app): interval workout → advance the round (rounds auto-lap at
  /// completion); continuous workout → record a manual lap split.
  public func lapButton() { if intervalSec > 0 { startIntervalRound() } else { recordLap() } }
  /// Toggle a TEST workout Live Activity (Settings button) to preview the card without a real session.
  public func toggleTestLiveActivity() {
    #if os(iOS)
    if #available(iOS 16.2, *) {
      if LiveActivityManager.isActive { LiveActivityManager.end() }
      else { LiveActivityManager.start(type: activeWorkoutType, state: liveActivityState()) }
    }
    #endif
  }
  private var lastActivityPush = 0.0
  private var lastActivityDisc = ""
  private var lastPushedHR = 0
  /// HR → zone band 0…5 (0 = none) for the Live Activity HR colour.
  private func hrZoneIndex(_ hr: Int) -> Int {
    guard hrMaxNow > 0, hr > 0 else { return 0 }
    let pct = Double(hr) / hrMaxNow
    if pct < 0.6 { return 1 }; if pct < 0.7 { return 2 }; if pct < 0.8 { return 3 }; if pct < 0.9 { return 4 }; return 5
  }
  /// Adaptive 3rd Live Activity metric: locomotion workouts → distance/steps; everything else → strain.
  private func workoutThirdMetric() -> (text: String, label: String, symbol: String) {
    switch activeWorkoutType {
    case "Run", "Hike", "Bike": return (String(format: "%.2f", workoutDistanceKm), "km", "location.fill")
    case "Walk": return ("\(workoutSteps)", "steps", "figure.walk")
    default: return (String(format: "%.1f", workoutStrain), "strain", "bolt.fill")
    }
  }
  #if os(iOS)
  /// Snapshot live + workout + interval state into the Live Activity content.
  @available(iOS 16.2, *)
  private func liveActivityState() -> WorkoutActivityAttributes.ContentState {
    let hr = live.hr ?? 0, m = workoutThirdMetric()
    return .init(hr: hr, hrZone: hrZoneIndex(hr), kcal: Int(workoutKcal > 0 ? workoutKcal : live.kcal),
                 startedAt: Date(timeIntervalSince1970: workoutStart > 0 ? workoutStart : Date().timeIntervalSince1970),
                 paused: workoutPaused, metricText: m.text, metricLabel: m.label, metricSymbol: m.symbol,
                 round: intervalRoundNum, mode: intervalSec > 0 ? (intervalRepeat ? 1 : 2) : 0, waiting: intervalWaiting,
                 roundStartedAt: (intervalSec > 0 && intervalRoundStart > 0 && !intervalWaiting)
                   ? Date(timeIntervalSince1970: intervalRoundStart) : nil,
                 roundEndsAt: (intervalSec > 0 && intervalRoundStart > 0 && !intervalWaiting)
                   ? Date(timeIntervalSince1970: intervalRoundStart + Double(intervalSec)) : nil)
  }
  /// Push an update — immediately on a discrete change (round/waiting/mode), else throttled to ~5 s (ActivityKit budget).
  @available(iOS 16.2, *)
  private func pushLiveActivity(force: Bool = false) {
    guard LiveActivityManager.isActive else { return }
    let now = Date().timeIntervalSince1970
    let disc = "\(intervalRoundNum)|\(intervalWaiting)|\(workoutPaused)|\(intervalSec > 0 ? (intervalRepeat ? 1 : 2) : 0)"
    let hr = live.hr ?? 0, hrMoved = abs(hr - lastPushedHR) >= 2
    // discrete change → now; HR moved ≥2 → ~3 s (smooth, needs NSSupportsLiveActivitiesFrequentUpdates); else 8 s heartbeat
    guard force || disc != lastActivityDisc || (hrMoved && now - lastActivityPush >= 3) || now - lastActivityPush >= 8 else { return }
    lastActivityPush = now; lastActivityDisc = disc; lastPushedHR = hr
    LiveActivityManager.update(liveActivityState())
  }
  #endif
  public func startWorkout(type: String = "Cardio") {
    guard dataUnlocked else { return }     // login gate: can't record into a locked (empty) account
    activeWorkoutType = type
    let now = Date().timeIntervalSince1970
    workoutStart = now; workoutHrvPre = live.rmssd; workoutStartSteps = live.steps   // G2: session step baseline
    workoutAcc = WorkoutAccumulator(startTs: now, hrMax: hrMaxNow, hrRest: hrRest, tau: strainTau,
                                    weightKg: weightKg, age: age, heightCm: heightCm, male: male)
    activeWorkout = true; workoutElapsed = 0; workoutStrain = 0
    workoutLaps = []; lapStartTs = now; lapStartDistKm = 0; lapStartKcal = 0; lapHRSum = 0; lapHRCount = 0   // lap window
    armInterval()                                             // interval timer: arm from the top of the session
    startElapsedTimer()
    saveActiveWorkout()                                       // persist so the session stays "locked in" across app-kill
    #if os(iOS)
    if #available(iOS 16.2, *) { LiveActivityManager.start(type: type, state: liveActivityState()) }   // Lock-Screen card
    #endif
  }
  private func startElapsedTimer() {
    workoutTimer?.invalidate()
    workoutTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
      guard let self = self, self.activeWorkout else { return }
      if !self.workoutPaused {                                   // frozen while paused
        self.workoutElapsed = Date().timeIntervalSince1970 - self.workoutStart
        self.tickInterval()                                      // interval timer: fire when a round completes
      }
      #if os(iOS)
      if #available(iOS 16.2, *) { self.pushLiveActivity() }     // refresh the Lock-Screen card (throttled ~5 s)
      #endif
    }
  }

  // MARK: - Interval timer (HIIT / run intervals). Round-based with two modes — Repeat (auto-restart every N s)
  // and Once (one round, then wait for a Start tap OR a double-knock on the strap). Strap + phone buzz 3× at each
  // round; background alerts are pre-scheduled notifications (the foreground 1 s timer drives haptics + knock).
  @Published public var intervalSec = UserDefaults.standard.integer(forKey: "workout_interval")   // round length, 0 = off
  @Published public var intervalRepeat = (UserDefaults.standard.object(forKey: "workout_interval_repeat") as? Bool) ?? true
  @Published public var intervalWaiting = false                 // Once mode: a round finished, awaiting Start/knock
  @Published public private(set) var intervalRoundNum = 0       // round counter (0 = not started) — for the Live Activity badge
  private var intervalRoundStart = 0.0                          // ts the current round began (0 = not counting)
  public var intervalCounting: Bool { activeWorkout && intervalSec > 0 && intervalRoundStart > 0 }
  public var intervalRemaining: Double {                        // seconds to the next beep (0 when not counting)
    intervalCounting ? max(0, Double(intervalSec) - (Date().timeIntervalSince1970 - intervalRoundStart)) : 0
  }
  public func setWorkoutInterval(_ sec: Int) {
    intervalSec = max(0, sec); UserDefaults.standard.set(intervalSec, forKey: "workout_interval"); armInterval()
  }
  public func setIntervalRepeat(_ on: Bool) {
    intervalRepeat = on; UserDefaults.standard.set(on, forKey: "workout_interval_repeat"); armInterval()
  }
  /// (Re)arm after a settings/session change: Repeat starts counting immediately; Once waits for a Start tap.
  private func armInterval() {
    intervalWaiting = false
    intervalRoundStart = (intervalSec > 0 && intervalRepeat && activeWorkout) ? Date().timeIntervalSince1970 : 0
    intervalRoundNum = intervalRoundStart > 0 ? 1 : 0
    rescheduleIntervals()
  }
  /// Begin (or restart) a round — the Once-mode Start button AND the double-knock both call this.
  public func startIntervalRound() {
    guard activeWorkout, intervalSec > 0 else { return }
    if intervalRoundStart > 0 { recordLap() }                 // manual skip → lap the round being ended (waiting state = 0 → no dup)
    intervalRoundStart = Date().timeIntervalSince1970; intervalWaiting = false; intervalRoundNum += 1
    buzz()                                                       // single confirm buzz
    #if os(iOS)
    UINotificationFeedbackGenerator().notificationOccurred(.success)
    #endif
    rescheduleIntervals()
    #if os(iOS)
    if #available(iOS 16.2, *) { pushLiveActivity(force: true) }   // knock/Start → reflect the new round at once
    #endif
  }
  private func rescheduleIntervals() {
    Notifier.cancelIntervals()
    guard activeWorkout, intervalSec > 0, intervalRoundStart > 0 else { return }
    let roundElapsed = Date().timeIntervalSince1970 - intervalRoundStart
    Notifier.scheduleIntervals(everySec: intervalSec, roundElapsed: roundElapsed,
                               rounds: intervalRepeat ? 40 : 1, label: L(activeWorkoutType))
  }
  /// Called each second from the elapsed timer: fire when the current round completes.
  private func tickInterval() {
    guard intervalCounting else { return }
    if Date().timeIntervalSince1970 - intervalRoundStart >= Double(intervalSec) {
      tripleBuzz()
      recordLap()                                              // a round completed → lap it
      if intervalRepeat { intervalRoundStart = Date().timeIntervalSince1970; intervalRoundNum += 1; rescheduleIntervals() }
      else { intervalRoundStart = 0; intervalWaiting = true      // Once: wait for Start / firmware double-tap
             knockArmAt = Date().timeIntervalSince1970 + 2.5 }   // ignore the round-end buzz vibration first
    }
  }
  /// Three spaced buzzes on the strap + phone (a single buzz was easy to miss mid-effort).
  private func tripleBuzz() {
    for i in 0..<3 {
      DispatchQueue.main.asyncAfter(deadline: .now() + Double(i) * 0.28) { [weak self] in
        self?.buzz()
        #if os(iOS)
        UIImpactFeedbackGenerator(style: .heavy).impactOccurred()
        #endif
      }
    }
  }
  private var knockArmAt = 0.0                                 // ignore taps until this time — lets our own round-end buzz settle
  // Knock-to-continue (Once mode) now rides the FIRMWARE DoubleTap event (RE 2026-06-11) — far more precise than the old
  // IMU peak/mean heuristic, which fired on light incidental motion. ONE real double-tap (the strap flashes green)
  // advances the round. eventsArmAt skips the connect-time buffered-event replay burst; knockArmAt skips our own
  // round-end buzz vibration; the 1.2 s debounce collapses one physical tap's event burst (echoed on fd4b0004+0005).
  private var eventsArmAt = 0.0
  private var lastTapClock = 0.0
  private func onDoubleTap() {
    let now = Date().timeIntervalSince1970
    if now < eventsArmAt { return }                            // connect-time buffered-event replay → ignore
    let isNewTap = now - lastTapClock > 1.2                    // debounce: one physical tap fires a burst (echoed on fd4b0004+0005) → collapse to one
    lastTapClock = now
    guard isNewTap else { return }
    guard intervalWaiting, now >= knockArmAt else { return }    // only act when a round is waiting (and past the round-end buzz)
    startIntervalRound()                                       // firmware-precise: one double-tap = next round
  }
  /// U3 — finish the active session → single ingest path.
  public func stopWorkout() {
    guard let acc = workoutAcc else { return }
    if !workoutLaps.isEmpty { recordLap() }                    // capture the final partial lap (only if laps were used)
    var s = acc.session(end: Date().timeIntervalSince1970, hrvPre: workoutHrvPre, hrvPost: live.rmssd)
    s.type = activeWorkoutType
    s.laps = workoutLaps
    s.steps = max(0, live.steps - workoutStartSteps)                                          // G2: session steps
    if ["Walk", "Run"].contains(s.type), s.steps > 0 {                                        // G2: stride → distance
      s.distanceKm = Double(s.steps) * (heightCm / 100 * 0.414) / 1000
    }
    let avgHRR = max(0, (Double(s.hrAvg) - hrRest) / max(1, hrMaxNow - hrRest))               // G1/D2 type-aware HR-gate
    let r = Physiology.reconcileSessionKcal(hrKcal: s.kcal, type: s.type, weightKg: weightKg,
                                            minutes: s.durationSec / 60, avgHRR: avgHRR)
    s.kcal = r.kcal; s.kcalMethod = r.method
    workoutAcc = nil; activeWorkout = false; workoutTimer?.invalidate(); workoutTimer = nil
    intervalRoundStart = 0; intervalWaiting = false; intervalRoundNum = 0; workoutPaused = false; Notifier.cancelIntervals()   // interval timer: clear state + scheduled alerts
    #if os(iOS)
    if #available(iOS 16.2, *) { LiveActivityManager.end() }                      // dismiss the Lock-Screen card
    #endif
    clearActiveWorkout()
    ingestActivity(s)
  }

  // MARK: - Active-session persistence (an in-progress workout survives leaving the screen AND an app-kill,
  // so the UI can keep the user locked into the activity instead of silently dropping it).
  private struct ActiveBlob: Codable { let type: String; let start: Double }
  private var activeWorkoutURL: URL {
    FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("active_workout_\(WhoopBLE.activeAccountID).json")
  }
  private func saveActiveWorkout() {
    guard let d = try? JSONEncoder().encode(ActiveBlob(type: activeWorkoutType, start: workoutStart)) else { return }
    try? d.write(to: activeWorkoutURL, options: protectedFileWriteOptions)
  }
  private func clearActiveWorkout() { try? FileManager.default.removeItem(at: activeWorkoutURL) }
  private func discardActiveWorkout() {
    workoutAcc = nil
    activeWorkout = false
    workoutPaused = false
    workoutPausedAt = 0
    workoutElapsed = 0
    workoutStrain = 0
    workoutLaps.removeAll()
    workoutStart = 0
    workoutHrvPre = nil
    workoutStartSteps = live.steps
    lapStartTs = 0
    lapStartDistKm = 0
    lapStartKcal = 0
    lapHRSum = 0
    lapHRCount = 0
    workoutTimer?.invalidate()
    workoutTimer = nil
    intervalRoundStart = 0
    intervalWaiting = false
    intervalRoundNum = 0
    knockArmAt = 0
    Notifier.cancelIntervals()
    #if os(iOS)
    if #available(iOS 16.2, *) { LiveActivityManager.end() }
    #endif
    clearActiveWorkout()
  }
  /// Called at launch (after the HR ring is loaded): if a session was in progress, resume it — rebuild the
  /// accumulator from the all-day HR ring over [start, now] so strain/elapsed continue seamlessly.
  private func restoreActiveWorkout() {
    guard let d = try? Data(contentsOf: activeWorkoutURL),
          let b = try? JSONDecoder().decode(ActiveBlob.self, from: d) else { return }
    let now = Date().timeIntervalSince1970
    guard now - b.start < 12 * 3600 else { clearActiveWorkout(); return }   // discard absurdly stale
    activeWorkoutType = b.type; workoutStart = b.start; workoutHrvPre = nil; workoutStartSteps = live.steps
    var acc = WorkoutAccumulator(startTs: b.start, hrMax: hrMaxNow, hrRest: hrRest, tau: strainTau,
                                 weightKg: weightKg, age: age, heightCm: heightCm, male: male, maxGapSec: 90)
    for s in dayHRLog where s.ts >= b.start { acc.feed(ts: s.ts, hr: s.hr) }
    workoutAcc = acc; workoutStrain = acc.strain
    workoutElapsed = now - b.start; activeWorkout = true
    armInterval()                                             // interval timer: re-arm (Repeat resumes; Once waits for Start)
    startElapsedTimer()
  }

  // MARK: - P1: single Activity ingest path (live / auto-detect / manual-log all converge here)
  private var dayHRLog: [HRMin] = []                           // P1/P4: ~25h per-minute HR ring (persisted)
  private var lastAutoDetectEnd: Double = 0                    // P3: de-dup auto-detected blocks

  /// Persist an activity + run the recompute cascade so every dependent metric/insight updates immediately.
  public func ingestActivity(_ s: WorkoutSession, healthKit: Bool = true) {
    // WorkoutSession.id is the start-timestamp; a manual log overlapping an auto-detected session can collide.
    // Duplicate ids crash the Activities list (SwiftUI ForEach over duplicate IDs). Upsert so ids stay unique.
    state.workouts.removeAll { $0.id == s.id }
    state.workouts.append(s)
    if healthKit, healthShareActivityOptIn {
      HealthBridge.shared.writeWorkout(type: s.type, start: Date(timeIntervalSince1970: s.start),
                                       end: Date(timeIntervalSince1970: s.end), kcal: s.kcal, distanceKm: s.distanceKm)
    }
    onActivityLogged()
    let w = ProactiveInsights.workoutSummary(type: s.type, minutes: Int(s.durationSec / 60), kcal: Int(s.kcal),
      kcalMethod: s.kcalMethod, avgHR: s.hrAvg, peakHR: s.hrMax, hrMax: hrMaxNow, strain: s.strain,
      moveDone: Int(activeBurnToday), moveGoal: moveGoal)
    proactiveFire(key: "workout-\(s.id)", title: w.title, body: w.body, route: "activity")
    saveState()
  }

  /// P1 cascade — reflect today's accumulated load into today's history record so CTL/ATL/TSB/ACWR/Resilience/
  /// Strain-Target/Sleep-need all recompute NOW (not only at the nightly rollup), then notify the UI.
  private func onActivityLogged() {
    bankLiveIntoToday()
    refreshDailyMetrics()
    bumpConfig()
  }

  /// Keep today's history record as a HIGH-WATER MARK of the live day totals (+ today's hardest session) so the
  /// displayed "Today's Load / Move / steps / calories" never DROPS on an app relaunch or a dropped BLE link.
  /// Called each minute and on every logged activity. Returns true if it raised the record (→ caller saves).
  @discardableResult private func bankLiveIntoToday() -> Bool {
    let today = WhoopBLE.today()
    var r = state.history.days.first { $0.date == today } ?? DailyRecord(date: today)
    let todaySessions = state.workouts.filter { Calendar.current.isDateInToday(Date(timeIntervalSince1970: $0.start)) }
    let maxSessionStrain = todaySessions.map { $0.strain }.max() ?? 0            // workout floors the day (max, no double-count)
    let sessionKcal = todaySessions.reduce(0) { $0 + $1.kcal }
    var sessionZone = [Double](repeating: 0, count: 5)
    for w in todaySessions { for (i, sec) in w.zoneSec.enumerated() where i < 5 { sessionZone[i] += sec / 60 } }
    let lz = live.zoneMinutes; let rz = r.zoneMinutes ?? []
    let newStrain = max(r.dayStrain, live.dayStrain, maxSessionStrain)
    let newSteps = max(r.steps ?? 0, live.steps)
    let newKcal = max(r.kcal ?? 0, live.kcal)
    let newActive = max(r.activeKcal ?? 0, live.activeKcal, sessionKcal)
    let newZones = (0..<5).map { max(rz.count > $0 ? rz[$0] : 0, lz.count > $0 ? lz[$0] : 0, sessionZone[$0]) }
    let changed = r.dayStrain < newStrain || (r.steps ?? 0) < newSteps || (r.kcal ?? 0) < newKcal
      || (r.activeKcal ?? 0) < newActive || (r.zoneMinutes ?? []) != newZones
    guard changed else { return false }
    r.dayStrain = newStrain; r.steps = newSteps; r.kcal = newKcal; r.activeKcal = newActive; r.zoneMinutes = newZones
    state.history.upsert(r)
    return true
  }

  // Display accessors — durable "Today" figures (never below what's been banked into today's record; includes workouts).
  private var todayRecord: DailyRecord? { state.history.days.first { $0.date == WhoopBLE.today() } }
  public var todayStrain: Double { max(live.dayStrain, todayRecord?.dayStrain ?? 0) }
  public var todaySteps: Int { max(live.steps, todayRecord?.steps ?? 0, healthStepsToday) }   // incl iPhone-counted steps
  public var todayActiveKcal: Double { max(live.activeKcal, todayRecord?.activeKcal ?? 0) }
  public var todayZoneMinutes: [Double] {
    let r = todayRecord?.zoneMinutes ?? []; let l = live.zoneMinutes
    return (0..<5).map { max(l.count > $0 ? l[$0] : 0, r.count > $0 ? r[$0] : 0) }
  }
  /// Derived "fitness age" for the Monitor page — nil until VO₂max exists (needs a workout / measured HRmax).
  /// Composition modifiers prefer a MEASURED InBody scan (body-fat % + skeletal-muscle index) over the profile
  /// estimate — the scan's BIA values are far more accurate.
  public var fitnessAge: Double? { fitnessAgeInfo?.fitnessAge }
  /// Full fitness-age decomposition (inputs + per-term year contributions) for the Cardio Age detail page.
  public var fitnessAgeInfo: Physiology.FitnessAgeBreakdown? {
    guard let v = live.vo2max else { return nil }
    let scan = latestBodyScan
    let bf = scan?.bodyFatPct ?? state.profile.bodyFatPct
    let hM = heightCm / 100
    let smi: Double? = (scan?.smmKg).flatMap { hM > 0 ? $0 / (hM * hM) : nil }   // SMM ÷ height² (kg/m²)
    return Physiology.fitnessAgeBreakdown(vo2max: v, rhr: historyDays.compactMap { $0.rhr }.last,
                                          bodyFatPct: bf, smi: smi, measured: fitnessAgeUsesScan, age: age, male: male)
  }
  /// True when the fitness-age composition inputs came from a real InBody scan (not the profile estimate) — drives
  /// the card's "measured" caption.
  public var fitnessAgeUsesScan: Bool { latestBodyScan?.bodyFatPct != nil || latestBodyScan?.smmKg != nil }

  /// P3 — passive auto-detection: when a completed elevated-HR block (≥15 min) with strain ≥8 appears in the
  /// all-day HR ring and isn't already logged, build + ingest it (type "Auto"). Skipped during a manual session.
  private func maybeAutoDetect() {
    guard !activeWorkout, dayHRLog.count >= 18 else { return }
    let hr = dayHRLog.map { Double($0.hr) }
    guard let win = AutoDetect.scan(hr: hr, hrRest: hrRest, hrMax: hrMaxNow) else { return }
    let slice = dayHRLog[win.start...win.end].map { (ts: $0.ts, hr: $0.hr) }
    guard let startTs = slice.first?.ts, let endTs = slice.last?.ts, endTs > lastAutoDetectEnd else { return }
    if state.workouts.contains(where: { $0.end >= startTs && $0.start <= endTs }) { lastAutoDetectEnd = endTs; return }
    guard var s = WorkoutAccumulator.build(samples: slice, hrMax: hrMaxNow, hrRest: hrRest, tau: strainTau,
            weightKg: weightKg, age: age, heightCm: heightCm, male: male, type: "Auto"), s.strain >= 8 else { return }
    // G3 — classify the type from cadence (steps/min over the block) + intensity, instead of a generic "Auto".
    let block = Array(dayHRLog[win.start...win.end])
    let mins = max(1, (endTs - startTs) / 60)
    let cadence = max(0, Double((block.last?.steps ?? 0) - (block.first?.steps ?? 0))) / mins
    let avgHRR = max(0, (Double(s.hrAvg) - hrRest) / max(1, hrMaxNow - hrRest))
    // Anti-phantom gate: a real workout has movement (cadence) OR is clearly vigorous. A still block with only
    // moderate HR is almost always sleep arousal / stress / an optical artifact (strap shifting on the wrist at
    // night) — NOT exercise. Skip it so the night doesn't spawn phantom workouts. (Stationary HARD efforts —
    // spin/row, HRR ≥ 0.55 — still pass; low-intensity stationary work can be manual-logged.)
    if cadence < 5 && avgHRR < 0.55 { lastAutoDetectEnd = endTs; return }
    s.type = ActivityClassifier.classify(cadenceSPM: cadence, avgHRR: avgHRR)
    s.steps = max(0, (block.last?.steps ?? 0) - (block.first?.steps ?? 0))
    if ["Walk", "Run"].contains(s.type), s.steps > 0 { s.distanceKm = Double(s.steps) * (heightCm / 100 * 0.414) / 1000 }
    lastAutoDetectEnd = endTs
    ingestActivity(s, healthKit: false)
  }

  /// P4 — manual log: reconstruct an activity from the persisted all-day HR ring over [start,end]. Returns false
  /// if there's no HR data in that window (e.g. the strap wasn't worn/connected then).
  public func logActivity(type: String, start: Date, end: Date) -> Bool {
    let s0 = start.timeIntervalSince1970, e0 = end.timeIntervalSince1970
    guard e0 > s0 else { return false }
    let samples = dayHRLog.filter { $0.ts >= s0 && $0.ts <= e0 }.map { (ts: $0.ts, hr: $0.hr) }
    guard let s = WorkoutAccumulator.build(samples: samples, hrMax: hrMaxNow, hrRest: hrRest, tau: strainTau,
            weightKg: weightKg, age: age, heightCm: heightCm, male: male, type: type) else { return false }
    ingestActivity(s)
    return true
  }
  private var dayHRLogURL: URL {
    FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("dayhrlog_\(WhoopBLE.activeAccountID).json")
  }
  private struct DayLogBlob: Codable { let saved: Double; let log: [HRMin] }
  private func saveDayHRLog() {
    guard let d = try? JSONEncoder().encode(DayLogBlob(saved: Date().timeIntervalSince1970, log: dayHRLog)) else { return }
    try? d.write(to: dayHRLogURL, options: protectedFileWriteOptions)
  }
  private func loadDayHRLog() {
    guard let d = try? Data(contentsOf: dayHRLogURL), let b = try? JSONDecoder().decode(DayLogBlob.self, from: d),
          Date().timeIntervalSince1970 - b.saved < 26 * 3600 else { return }     // discard stale (>26h)
    dayHRLog = b.log
  }

  // MARK: - Daily reset — "Today" accumulators reset at LOCAL MIDNIGHT (Garmin/Apple model), not on app-launch.
  // Persisted so a relaunch mid-day restores today's running totals instead of zeroing them.
  private var liveDay = WhoopBLE.today()
  private var liveDayURL: URL {
    FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("liveday_\(WhoopBLE.activeAccountID).json")
  }
  private struct LiveDayBlob: Codable {
    let day: String; let dayStrain: Double; let trimp: Double; let zoneSec: [Double]
    let kcal: Double; let activeKcal: Double; let steps: Int; let peakHR: Int
    let energy: Double?                                  // Body-Battery level (cumulative state — must persist)
    let stressSeries: [Double]?; let energySeries: [Double]?   // intraday trend graphs
  }
  private func saveLiveDay() {
    let blob = LiveDayBlob(day: liveDay, dayStrain: live.dayStrain, trimp: trimp, zoneSec: zoneSec,
                           kcal: live.kcal, activeKcal: live.activeKcal, steps: live.steps, peakHR: live.peakHR,
                           energy: live.energy, stressSeries: stressSeries, energySeries: energySeries)
    if let d = try? JSONEncoder().encode(blob) { try? d.write(to: liveDayURL, options: protectedFileWriteOptions) }
  }
  /// On launch: restore the persisted day totals + the day they belong to. If that day is TODAY, the totals carry
  /// over (relaunch doesn't zero "Today"); if it's a past day, `rollOverIfNewDay()` (called right after) banks them
  /// into history and resets. No blob → fresh today.
  private func loadLiveDay() {
    guard let d = try? Data(contentsOf: liveDayURL), let b = try? JSONDecoder().decode(LiveDayBlob.self, from: d) else {
      liveDay = WhoopBLE.today(); return
    }
    liveDay = b.day
    live.dayStrain = b.dayStrain; trimp = b.trimp; zoneSec = b.zoneSec
    live.kcal = b.kcal; live.activeKcal = b.activeKcal; live.steps = b.steps; live.peakHR = b.peakHR
    live.zoneMinutes = b.zoneSec.map { $0 / 60 }
    if let e = b.energy, e > 0 { live.energy = e }       // Body Battery is cumulative — carry it across relaunch
    if let s = b.stressSeries { stressSeries = s }
    if let es = b.energySeries { energySeries = es }
    lastActiveKcalForHealth = live.activeKcal            // don't re-write energy already sent before the relaunch
  }
  /// Called on each tick: when the local date rolls over, bank yesterday's totals into history and zero the
  /// day accumulators. Recovery/Readiness are NOT reset here — they're recomputed at wake (finalizeNight).
  private func rollOverIfNewDay() {
    guard dataUnlocked else { return }     // locked → live/state are empty; never bank zeros over yesterday or write liveday
    let today = WhoopBLE.today()
    guard today != liveDay else { return }
    var r = state.history.days.first { $0.date == liveDay } ?? DailyRecord(date: liveDay)   // bank yesterday (full)
    let yz = r.zoneMinutes ?? []
    r.dayStrain = max(r.dayStrain, live.dayStrain)
    r.steps = max(r.steps ?? 0, live.steps)
    r.kcal = max(r.kcal ?? 0, live.kcal)
    r.activeKcal = max(r.activeKcal ?? 0, live.activeKcal)
    r.zoneMinutes = (0..<5).map { max(yz.count > $0 ? yz[$0] : 0, live.zoneMinutes.count > $0 ? live.zoneMinutes[$0] : 0) }
    state.history.upsert(r)
    let endOfDay = Calendar.current.startOfDay(for: Date())       // completed day → write its step total to Apple Health
    if healthShareActivityOptIn {
      HealthBridge.shared.writeDailySteps(live.steps, start: endOfDay.addingTimeInterval(-86400), end: endOfDay)
    }
    trimp = 0; zoneSec = [0, 0, 0, 0, 0]; accelSum = 0; accelCount = 0; stepCounter = StepCounter()
    live.dayStrain = 0; live.kcal = 0; live.activeKcal = 0; live.steps = 0
    live.zoneMinutes = [0, 0, 0, 0, 0]; live.peakHR = 0
    live.energy = 0; stressSeries = []; energySeries = []; hrSeries = []   // new day → Body Battery re-seeds, trends clear
    lastActiveKcalForHealth = 0                                  // new day → active-energy delta restarts
    healthStepsToday = 0                                         // new day → re-read iPhone steps for the new day
    liveDay = today
    saveLiveDay(); saveState(); refreshDailyMetrics(); bumpConfig()
  }

  /// D7 — lock in the session's peak HR as the measured HRmax (overrides Tanaka → better zones + VO₂max).
  /// Call after an all-out effort. No-op below a plausible floor.
  public func recordMeasuredHRmax() {
    guard live.peakHR >= 150 else { return }
    state.params.measuredHRmax = Double(live.peakHR)
    saveState(); refreshDailyMetrics()
  }

  /// Call at wake-time with the night's sleep-window vitals → updates Recovery + persists baselines.
  public func processNight(hrv: Double, rhr: Double, resp: Double?, sleepScore: Double?) {
    recovery = RecoveryEngine.process(hrv: hrv, rhr: rhr, resp: resp, sleepScore: sleepScore, state: &state)
    saveState()
  }

  /// Accumulate one SleepSample per minute (motion = max |accel|−1g over the minute) for overnight staging.
  private func sampleMinute() {
    guard dataUnlocked else { return }     // locked → don't append empty samples / overwrite nightbuffer·liveday·dayhrlog
    let k = Int(Date().timeIntervalSince1970 / 60)
    if minKey == nil { minKey = k; minMotion = 0; return }
    if k != minKey! {
      // HRV for the night buffer: keep the most recent RR-derived RMSSD if RR flowed within ~5 min
      // (the live display clears at 30s, but sleep staging needs HRV retained across intermittent broadcast).
      let freshHRV = (lastHRVClock.map { Date().timeIntervalSince1970 - $0 < 300 } ?? false) ? lastRMSSD : nil
      let freshHRVSource = freshHRV == nil ? nil : lastRMSSDSource
      let freshHRVQuality = freshHRV == nil ? nil : lastRMSSDQuality
      nightBuffer.append(SleepSample(ts: Double(minKey!) * 60, hr: live.hr.map(Double.init),
        hrv: freshHRV, motion: minMotion, resp: lastResp, temp: live.tempC, spo2: live.spo2,
        hrSource: live.hrSource.isEmpty ? nil : live.hrSource, hrvSource: freshHRVSource, hrvQuality: freshHRVQuality))
      if nightBuffer.count > 1000 { nightBuffer.removeFirst(nightBuffer.count - 1000) }   // ~16h cap
      if let hr = live.hr {                                      // P1: all-day per-minute HR ring (manual-log/auto-detect)
        dayHRLog.append(HRMin(ts: Double(minKey!) * 60, hr: hr, steps: live.steps))   // G3: cumulative steps → cadence
        if dayHRLog.count > 1500 { dayHRLog.removeFirst(dayHRLog.count - 1500) }   // ~25h
        saveDayHRLog()                                           // P4: persist for manual-log after app-kill
        maybeAutoDetect()                                        // P3
        if healthShareVitalsOptIn { HealthBridge.shared.writeHR(hr, source: live.hrSource) }
        maybeAutoBackfill()                                      // morning: reconstruct last night's sleep from flash
        let mStart = Date(timeIntervalSince1970: Double(minKey!) * 60)   // per-minute energy → Move ring + Resting Energy
        if healthShareActivityOptIn {
          HealthBridge.shared.writeEnergy(active: max(0, live.activeKcal - lastActiveKcalForHealth),
            basal: state.profile.bmr / 1440, start: mStart, end: mStart.addingTimeInterval(60),
            hrSource: live.hrSource)
        }
        lastActiveKcalForHealth = live.activeKcal
      }
      recentMotionG = minMotion                                  // light-sleep signal for the smart alarm
      alarmTick()                                                // BLE-driven → smart alarm works in the background
      bedtimeTick()                                              // 2nd alarm: wrist buzz at bedtime
      minKey = k; minMotion = 0
      saveNightBuffer()                                          // persist so an overnight app-kill doesn't lose it
      saveLiveDay()                                              // persist today's running totals (relaunch-safe + midnight reset)
      if bankLiveIntoToday() { saveState() }                     // high-water mark → Today's Load never drops on relaunch/drop
      maybeFinalizeNight()
    }
  }

  /// Auto-finalize once/12h when a long sleep block ends and the user has CONFIRMED woken (a sustained morning
  /// wake — see `confirmedGetUp` — not a brief mid-night arousal). Heuristic thresholds, tuned on real data.
  private func maybeFinalizeNight() {
    let now = Date().timeIntervalSince1970
    if let last = lastFinalizeClock, now - last < 12 * 3600 { return }
    // Coverage gate: the buffer must SPAN a real night (≥5h wall-clock) and carry enough HR to
    // stage — NOT count>=360, which overnight BLE gaps almost never reach (a 7h night with churn
    // yields ~150-250 minute-samples, never 360). SleepStaging's own `ok` flag (≥120 HR samples,
    // ≥60 epochs) is the real quality judge; a premature attempt that fails returns harmlessly
    // (it doesn't arm lastFinalizeClock or clear the buffer).
    guard let f = nightBuffer.first, let l = nightBuffer.last,
          l.ts - f.ts >= 5 * 3600,
          nightBuffer.filter({ $0.hr != nil }).count >= 120 else { return }
    // A real wake happens near the END of the user's sleep window — gate BOTH triggers to that morning window so a
    // long DAYTIME rest (sitting still / sick day) can't auto-finalize as a "night". Derived from the configurable
    // schedule: [sleepEnd−7h … sleepEnd+2h] (default 04:00–13:00, reproducing the old hard-coded 4–13 gate).
    let hour = Calendar.current.component(.hour, from: Date())
    let we = state.profile.sleepEndHour
    let morningWindow = Profile.hourInCyclicRange(hour, start: (we + 17) % 24, end: (we + 2) % 24)
    guard morningWindow else { return }
    // ⭐ s#7 p14c — anti PREMATURE-finalize: seal the night only on a CONFIRMED get-up (a SUSTAINED morning wake),
    // NOT on the first transient arousal. The old motion-spike / 15-min-HR triggers fired on a brief ~4-am stir (a
    // bathroom trip) → finalizeNight committed a truncated ~4-h night and CLEARED the buffer, orphaning the 3+ h the
    // user then slept (12h-lock prevented recovery). Because finalizeNight is the ONLY thing that clears the buffer,
    // deferring the seal to the real wake means that single finalize stages the WHOLE retained night → one full
    // multi-round night (a mid-night awakening shows as a Wake band, not the end of the night). No recovery/rollup
    // refactor needed — the buffer keeps the night (incl. its overnight HRV) until the genuine get-up.
    guard confirmedGetUp() else { return }
    finalizeNight()
  }

  /// A CONFIRMED morning get-up vs a transient mid-night arousal — the "seal" gate above. A real wake holds HR
  /// clearly off the sleeping floor for most of the last ~25 min (a brief bathroom trip returns to the floor within
  /// minutes → not confirmed), OR — once past the scheduled wake hour — shows fresh movement (a calm straight-to-
  /// activity wake that barely lifts HR). The sustained-HR decision is the pure, unit-tested `SleepStaging.isSustainedWake`.
  private func confirmedGetUp() -> Bool {
    let recentHR = nightBuffer.suffix(25).compactMap { $0.hr }
    let hrSorted = nightBuffer.compactMap { $0.hr }.sorted()
    guard !hrSorted.isEmpty else { return false }
    let floor = hrSorted[max(0, hrSorted.count / 10)]
    if SleepStaging.isSustainedWake(recentHR: recentHR, floor: floor) { return true }
    let hour = Calendar.current.component(.hour, from: Date())
    if !state.profile.isSleepHour(hour), (nightBuffer.suffix(10).map { $0.motion }.max() ?? 0) > 0.05 { return true }
    return false
  }

  /// Foreground hook (Fix 1): the live `maybeFinalizeNight` runs only on a BLE minute-tick. When the user wakes
  /// calmly and opens the app, give the night an immediate chance to finalize instead of waiting for the next
  /// tick — opening the app is itself a strong "awake" signal. No-ops unless the same gates pass.
  public func finalizeOnForeground() { maybeFinalizeNight() }

  /// Stage the buffered night → save the SLEEP record (stages/score/RHR) whenever staging succeeds, and
  /// compute Recovery on top only when there's enough to (HRV + ≥7-night baseline). Decoupled so a night
  /// with no overnight HRV still shows sleep. Call at wake (auto or manual). Clears the buffer on success.
  public func finalizeNight() {
    // A manually-corrected night is FINAL — a later auto-finalize must not overwrite the user's edit (it would
    // re-commit the very detection the user just fixed; this was the "edited wake time reverts" tester bug).
    // Seal the night instead: arm the 12h lock + clear the buffer, exactly as a successful finalize would.
    if state.history.days.first(where: { $0.date == WhoopBLE.today() })?.sleepEdited == true {
      lastFinalizeClock = Date().timeIntervalSince1970
      nightBuffer.removeAll(); clearNightBuffer()
      return
    }
    // Bound the night by the NapDetector bout window (matches the Nap card). The rolling nightBuffer's actigraphy
    // over-extends onset (a calm pre-sleep settle) and wake (a still morning lie-in) → inflated duration/efficiency.
    // Stage WITHIN the clamped window so stages/TST/efficiency are right; keep the buffer's HRV for recovery.
    let win = boutNightWindow()
    let clamped: [SleepSample]? = win.flatMap { w in
      let b = nightBuffer.filter { $0.ts >= w.start && $0.ts < w.end }
      return b.count >= 120 ? b : nil
    }
    let staged = clamped ?? nightBuffer                     // fall back to the full buffer if the clamp left too little
    let useWin = clamped != nil ? win : nil                 // only override onset/wake when we actually staged the clamp
    // Circadian guard (anti "fake sleep"): the window's midpoint must fall inside the user's sleep schedule. This is
    // the authoritative gate that closes BOTH daytime holes — (a) boutNightWindow()==nil → we stage the raw rolling
    // buffer with no time bound, and (b) SleepWindow falling back to a daytime bout when no night bout exists. A long
    // DAYTIME rest is therefore never committed as a night here; it stays for the Nap card. Default 20:00–11:00.
    let guardStart = useWin?.start ?? staged.first?.ts
    let guardEnd = useWin?.end ?? staged.last?.ts
    if let s = guardStart, let e = guardEnd {
      let midHour = Calendar.current.component(.hour, from: Date(timeIntervalSince1970: (s + e) / 2))
      guard state.profile.isSleepHour(midHour) else { return }
    }
    let sleep = SleepStaging.stage(staged, wasoMergeMin: 60)   // p14c: keep a ≤60-min mid-night awakening as a Wake band (one night, multiple rounds) instead of truncating
    guard sleep.ok else { return }                          // truly unusable night (too little data)
    // Coverage gate: the night was truncated by a mid-stream data gap → only a fragment. Don't commit it as a
    // confident full night (the onset/duration would mislead) and DON'T clear the buffer — a later Backfill or
    // resumed stream can finalize it properly. Just surface a warning so the user knows to recover the gap.
    if sleep.partial {
      finalizeNote = String(format: L("Last night's data has a gap — only about %.1f h was captured before the strap stopped streaming. Tap Sync from strap in Settings › Device to recover the rest."), sleep.tibH)
      return
    }
    finalizeNote = nil
    let r = RecoveryEngine.processNight(sleep, state: &state)   // may be nil (no HRV / still warming up)
    if let r = r { recovery = r }
    rollupDay(sleep: sleep, rec: r,                         // D1: persist sleep + (optional) recovery
              onsetMin: useWin.map { WhoopBLE.minuteOfDay($0.start) },   // onset/wake = the bout window (Nap-card-accurate)
              wakeMin: useWin.map { WhoopBLE.minuteOfDay($0.end) })
    fireMorningReport(sleep: sleep, rec: r)                 // proactive morning report (full, deduped per day)
    checkNightlyAnomalies(sleep: sleep)                     // HRV-low / skin-temp-high / short-sleep-streak flags
    if healthShareVitalsOptIn {
      HealthBridge.shared.writeNightly(hrvSDNN: live.sdnn, rhr: sleep.rhr, resp: sleep.sleepResp, tempC: live.tempC,
        hrvSource: HealthExportPolicy.healthKitSDNNSource(liveHRVSource: live.hrvSource, hasSDNN: live.sdnn != nil),
        rhrSource: sleep.rhrSource)
    }
    if let f = staged.first, let l = staged.last {              // back up the night's sleep stages to Apple Health
      if healthShareSleepOptIn {
        HealthBridge.shared.writeSleep(deepMin: sleep.deep, remMin: sleep.rem, lightMin: sleep.light, awakeMin: sleep.wake,
                                       start: Date(timeIntervalSince1970: f.ts), end: Date(timeIntervalSince1970: l.ts))
      }
    }
    if healthShareActivityOptIn, let v = live.vo2max { HealthBridge.shared.writeVO2max(v) }   // VO₂max → Apple Health
    saveState()
    lastFinalizeClock = Date().timeIntervalSince1970
    nightBuffer.removeAll(); clearNightBuffer()
  }

  /// User-initiated recovery: today's sleep record is wrong (a gap-truncated / pre-fix bogus finalize) → discard
  /// JUST its sleep fields (keep day strain/steps/kcal), then rebuild the night. Clearing the record is what
  /// unblocks recovery: `finishBackfill`/`maybeAutoBackfill` both skip a day that already has a sleepScore.
  /// Tries the ALL-DAY HR ring first (`dayHRLog` often survives even when the staging `nightBuffer` was cleared by
  /// an earlier finalize or lost hours to BLE churn — it's already on the phone, no BLE needed); only if that
  /// can't produce a clean night does it fall back to pulling strap flash.
  public func reprocessLastNight() {
    let today = WhoopBLE.today()
    if var r = state.history.days.first(where: { $0.date == today }) {
      r.sleepScore = nil; r.recovery = nil; r.readiness = nil
      r.deep = nil; r.rem = nil; r.light = nil; r.wake = nil
      r.onsetMin = nil; r.wakeMin = nil; r.autoOnsetMin = nil; r.autoWakeMin = nil
      r.tstRefinedH = nil; r.effRefined = nil; r.hypnogram = nil; r.hypnoHR = nil
      r.recoveryIndexH = nil; r.recoveryIndexScore = nil
      r.sleepEdited = nil; r.creditedLightMin = nil       // explicit rebuild → the manual-edit lock is lifted too
      state.history.upsert(r); saveState(); refreshDailyMetrics()
    }
    finalizeNote = nil
    lastFinalizeClock = nil                                   // let the live finalize re-fire too
    if reconstructNightFromDayLog() { return }               // local rebuild succeeded — no BLE needed
    runBackfill()                                             // else pull flash → finishBackfill now passes the no-sleep guard
  }

  /// The accurate night window (onset, wake) from the all-day HR/steps ring via the PROVEN `NapDetector` quiet-run
  /// logic (steps + HR-level, tight gaps) — this is exactly what the Nap card shows. The rolling staging
  /// `nightBuffer`'s actigraphy over-extends BOTH ends (a calm pre-sleep settle reads as onset early; a still
  /// morning lie-in reads as wake late), so BOTH `finalizeNight` and `reconstructNightFromDayLog` bound the night
  /// by THIS window instead of the raw buffer edges.
  /// P3 — the LAST circadian night as an absolute ts range [≈ prev 20:00 → 11:00 of the reference day]. Shared by
  /// BOTH the flash path (`circadianNightRows`) and the dayHRLog path (`boutNightWindow`) so they bound the same night.
  private func lastNightWindow(endingNear ts: Double) -> (start: Double, end: Double) {
    // End anchored at the user's "latest wake" hour (configurable for night-shift); covers a morning lie-in. The
    // 15h span back from there reaches the typical bedtime. Default 11:00 reproduces the old behavior.
    let end = Calendar.current.date(bySettingHour: state.profile.sleepEndHour, minute: 0, second: 0, of: Date(timeIntervalSince1970: ts))?
      .timeIntervalSince1970 ?? ts
    return (end - 15 * 3600, end)
  }
  private func boutNightWindow() -> (start: Double, end: Double)? {
    guard dayHRLog.count >= 120 else { return nil }
    // P3 — restrict to the last circadian night BEFORE bout detection (the dayHRLog ring is ~25h; an evening rest
    // or a previous-morning block must not be a candidate). Same window the flash path uses.
    let nw = lastNightWindow(endingNear: dayHRLog.last?.ts ?? Date().timeIntervalSince1970)
    let rows = dayHRLog.filter { $0.ts >= nw.start && $0.ts <= nw.end }.map { (ts: $0.ts, hr: Double($0.hr), steps: $0.steps) }
    guard rows.count >= 120 else { return nil }
    let restHR = historyDays.last(where: { $0.rhr != nil })?.rhr ?? hrRest
    // minMin: 20 to MATCH the Nap card (default floor) — a higher floor (was 45) drops the short WASO-split
    // fragments (e.g. 29/33 min), opening a >20-min gap the onset-merge can't bridge, so onset got stuck on the
    // main bout's start (e.g. 03:41 instead of the true 01:26). The ≤20-min gap cap still keeps real pre-sleep naps out.
    // hrMargin: 22 (vs the nap default 10) — the NIGHT spans the higher-HR early-sleep period, which sits ~15-25 bpm
    // above the pre-dawn HR trough (≈ restHR). The tight nap margin (right for brief near-trough daytime dips) clips a
    // low-RHR sleeper's onset to mid-night: a 46-bpm athlete falling asleep at ~63 bpm had onset stuck at 04:30 (when
    // HR finally fell under restHR+10), losing ~4 h of real sleep + clearing the buffer. 22 captures onset→wake; the
    // circadian last-night window + still-gate (steps ≤ 3) + the midpoint sleep-hour guard keep daytime FPs out.
    let bouts = NapDetector.detect(rows, restHR: restHR, minMin: 20, hrMargin: 22, exclude: [])
    // The bout-merge rules (night anchor · comparable-wake merge · 120-min WASO onset cap that fixed the 97-min
    // mid-night awakening leaving onset stuck on a late bout) live in the pure, unit-tested `SleepWindow.nightWindow`
    // (WhoopCore). `nightMid` (local 20:00–11:00) is the only timezone-bound part — kept here, injected as the anchor.
    return SleepWindow.nightWindow(bouts: bouts) { s, e in
      let h = Calendar.current.component(.hour, from: Date(timeIntervalSince1970: (s + e) / 2)); return self.state.profile.isSleepHour(h)
    }
  }

  /// Rebuild last night's sleep from the all-day HR/steps ring (`dayHRLog`) using the `boutNightWindow` (matches the
  /// Nap card). The chosen window bounds onset/wake; staging runs WITHIN it for stages/score. MERGES into today's
  /// record WITHOUT `rollupDay` (which would reset the live day accumulators).
  @discardableResult
  private func reconstructNightFromDayLog() -> Bool {
    guard let w = boutNightWindow() else { return false }
    let startTs = w.start, endTs = w.end
    // stage WITHIN the main window for stages/score (motion from step movement)
    let win = dayHRLog.filter { $0.ts >= startTs && $0.ts < endTs }
    guard win.count >= 120 else { return false }
    var samples = [SleepSample](); var prevSteps: Int? = nil
    for m in win {
      let dSteps = prevSteps.map { max(0, m.steps - $0) } ?? 0; prevSteps = m.steps
      samples.append(SleepSample(ts: m.ts, hr: Double(m.hr), hrv: nil, motion: Double(dSteps) * 0.05,
                                 resp: nil, temp: nil, hrSource: "daylog"))
    }
    let sleep = SleepStaging.stage(samples, wasoMergeMin: 60)   // p14c: multi-round night — ≤60-min awakenings stay in-night as Wake
    guard sleep.ok else { return false }
    let rec = RecoveryEngine.processNight(sleep, state: &state)   // recovery nil w/o HRV (dayLog has none) — sleep still saves
    if let rec = rec { recovery = rec }
    let today = WhoopBLE.today()
    var r = state.history.days.first { $0.date == today } ?? DailyRecord(date: today, dayStrain: live.dayStrain)
    r.sleepScore = sleep.sleepScore
    r.deep = sleep.deep; r.rem = sleep.rem; r.light = sleep.light; r.wake = sleep.wake
    r.rhr = sleep.rhr; r.rhrSource = sleep.rhrSource
    r.lnRMSSD = sleep.sleepHRV.map { log(max($0, 1)) }
    r.hrvSource = sleep.sleepHRVSource; r.hrvQuality = sleep.sleepHRVQuality
    r.resp = sleep.sleepResp
    r.recovery = rec?.recovery; r.readiness = rec?.readiness
    r.tstRefinedH = sleep.tstRefinedH; r.effRefined = sleep.effRefined
    r.hypnogram = sleep.hypnogram.isEmpty ? nil : sleep.hypnogram
    r.hypnoHR = sleep.hrTrack.isEmpty ? nil : sleep.hrTrack
    r.hypnoStartMin = WhoopBLE.minuteOfDay(startTs)
    r.hypnoEpochMin = sleep.hypnoEpochSec / 60
    r.onsetMin = WhoopBLE.minuteOfDay(startTs)        // night window from the bout detector → matches the Nap card
    r.wakeMin = WhoopBLE.minuteOfDay(endTs)
    r.autoOnsetMin = r.onsetMin; r.autoWakeMin = r.wakeMin
    if let ri = SleepStaging.recoveryIndex(samples) {     // Oura-style HR-stabilization → "Recovery speed" card (dayLog has HR)
      r.recoveryIndexH = ri.h; r.recoveryIndexScore = ri.score
    }
    state.history.upsert(r)
    fireMorningReport(sleep: sleep, rec: rec)
    saveState(); refreshDailyMetrics()
    return true
  }


  /// Proactive morning report (WHOOP Daily-Outlook / Garmin Morning-Report style) — fired at wake from either the live
  /// finalize or the flash backfill, once per day. Cites sleep vs need, recovery, HRV/RHR vs personal baseline, strain target.
  private func fireMorningReport(sleep: SleepResult, rec: RecoveryResult?) {
    let hrvBase = state.hrvBaseline.ready ? exp(state.hrvBaseline.mean) : nil
    let rhrBase = state.rhrBaseline.ready ? state.rhrBaseline.mean : nil
    let target = rec?.recovery.map { _ in InsightEngine.strainTarget(recovery: rec?.recovery) }
    let m = ProactiveInsights.morningReport(sleepScore: sleep.sleepScore, tstH: sleep.tstH, needH: live.sleepNeedH,
      deepMin: sleep.deep, remMin: sleep.rem, recovery: rec?.recovery,
      hrvMs: sleep.sleepHRV, hrvBaseMs: hrvBase, rhr: sleep.rhr, rhrBase: rhrBase,
      strainLo: target?.lowerBound, strainHi: target?.upperBound)
    proactiveFire(key: "morning-\(WhoopBLE.today())", title: m.title, body: m.body, route: "sleep")
  }

  /// Manual correction of a night's sleep window. We can't re-stage (raw night samples are cleared at wake), so we
  /// keep the DETECTED stages for the captured span and CREDIT time the user adds BEYOND what the sensor captured
  /// as light sleep (WHOOP/Oura-style edit crediting — the sensor simply wasn't streaming then), then recompute
  /// duration / efficiency / sleep score so the edit is actually reflected in the numbers. The night is marked
  /// `sleepEdited` so the auto pipelines (finalize / backfill) never overwrite the user's correction.
  public func setSleepWindow(date: String, onsetMin: Double, wakeMin: Double) {
    guard var r = state.history.days.first(where: { $0.date == date }) else { return }
    var tib = wakeMin - onsetMin; if tib < 0 { tib += 1440 }          // window crosses midnight
    // Sensor-captured span = the auto-detected window; time the edit adds OUTSIDE it was never measured.
    // Re-edits stay idempotent: previous credit is backed out via `creditedLightMin` before re-crediting.
    let baseLight = max(0, (r.light ?? 0) - (r.creditedLightMin ?? 0))
    let baseAsleep = (r.deep ?? 0) + (r.rem ?? 0) + baseLight
    var credit = 0
    if let ao = r.autoOnsetMin, let aw = r.autoWakeMin {
      var cap = aw - ao; if cap < 0 { cap += 1440 }
      cap = max(cap, Double(baseAsleep))                              // captured span is never below the staged asleep total
      credit = max(0, Int((tib - cap).rounded()))
    }
    r.light = baseLight + credit
    r.creditedLightMin = credit > 0 ? credit : nil
    let asleep = baseAsleep + credit
    r.onsetMin = onsetMin; r.wakeMin = wakeMin
    r.wake = max(0, Int(tib.rounded()) - asleep)                       // remaining in-bed time = awake
    // Recompute the derived figures so the card/score move with the edit.
    r.sleepScore = SleepStaging.compositeScore(deepMin: r.deep ?? 0, remMin: r.rem ?? 0,
                                               lightMin: r.light ?? 0, wakeMin: r.wake ?? 0)
    r.tstRefinedH = Double(asleep) / 60
    r.effRefined = tib > 0 ? Int((Double(asleep) / tib * 100).rounded()) : nil
    r.sleepEdited = true                                               // user correction is FINAL for this night
    state.history.upsert(r)
    saveState(); refreshDailyMetrics(); bumpConfig()
  }

  static func today() -> String {
    let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"
    return f.string(from: Date())
  }
  static func ymd(daysAgo: Int) -> String {
    let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"
    let d = Calendar.current.date(byAdding: .day, value: -daysAgo, to: Date()) ?? Date()
    return f.string(from: d)
  }
  static func ymd(_ ts: Double) -> String {
    let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"
    return f.string(from: Date(timeIntervalSince1970: ts))
  }
  static func minuteOfDay(_ ts: TimeInterval) -> Double {
    let c = Calendar.current.dateComponents([.hour, .minute], from: Date(timeIntervalSince1970: ts))
    return Double((c.hour ?? 0) * 60 + (c.minute ?? 0))
  }

  /// D1 — append/replace today's DailyRecord from the day accumulators + tonight's sleep/recovery,
  /// then reset the day-strain/zone accumulators for the new day.
  private func rollupDay(sleep: SleepResult, rec: RecoveryResult?, onsetMin: Double? = nil, wakeMin: Double? = nil,
                         recoveryIndexSamples: [SleepSample]? = nil) {
    let spo2Series = nightBuffer.compactMap { $0.spo2 }              // overnight relative-SpO₂ trend
    let spo2Down: [Double]? = spo2Series.count > 1 ? {
      let step = max(1, (spo2Series.count + 119) / 120)
      return stride(from: 0, to: spo2Series.count, by: step).map { spo2Series[$0] }
    }() : nil
    // Oura-style HR-stabilization timing — from the night's HR samples. Defaults to the live nightBuffer, but the
    // backfill/reconstruct paths inject their own staged samples (the rolling buffer is empty during those) so the
    // Recovery-Index / "Recovery speed & resilience" card populates on flash- and dayLog-rebuilt nights too.
    let recIdx = SleepStaging.recoveryIndex(recoveryIndexSamples ?? nightBuffer)
    // Bedtime→wake = the TIME-IN-BED window (actigraphy block edges) so the displayed clock agrees with "Xh asleep"
    // (refined onsetTs/wakeTs trim still-but-awake edges → a tighter window that can read shorter than the asleep
    // total). Ground-truth guard: a logged workout that ENDED inside this night's span means sleep can't have begun
    // before it — clamp onset to the latest such workout's end (prevents labelling a pre-sleep workout as sleep).
    var onTs = sleep.winStartTs ?? sleep.onsetTs
    if onsetMin == nil, let f = nightBuffer.first?.ts, let l = nightBuffer.last?.ts, let o = onTs {
      let ends = state.workouts.map { $0.end }.filter { $0 > f && $0 < l && $0 > o }
      if let latestEnd = ends.max() { onTs = latestEnd }
    }
    let autoOnsetMin = onsetMin ?? onTs.map { WhoopBLE.minuteOfDay($0) }
    let autoWakeMin = wakeMin ?? (sleep.winEndTs ?? sleep.wakeTs).map { WhoopBLE.minuteOfDay($0) }
    let r = DailyRecord(date: WhoopBLE.today(), dayStrain: live.dayStrain,
      rhr: sleep.rhr, lnRMSSD: sleep.sleepHRV.map { log(max($0, 1)) },
      rhrSource: sleep.rhrSource,
      hrvSource: sleep.sleepHRVSource,
      hrvQuality: sleep.sleepHRVQuality,
      sdnn: live.sdnn, resp: sleep.sleepResp, skinTemp: live.tempC, sleepScore: sleep.sleepScore,
      recovery: rec?.recovery, readiness: rec?.readiness,
      deep: sleep.deep, rem: sleep.rem, light: sleep.light, wake: sleep.wake,
      steps: live.steps > 0 ? live.steps : nil, kcal: live.kcal > 0 ? live.kcal : nil,
      // HR-refined true onset/wake (S1/S4) from absolute ts + workout-clamp (computed above)
      onsetMin: autoOnsetMin,
      wakeMin: autoWakeMin,
      hypnogram: sleep.hypnogram.isEmpty ? nil : sleep.hypnogram,
      hypnoHR: sleep.hrTrack.isEmpty ? nil : sleep.hrTrack,
      hypnoStartMin: sleep.hypnoStartTs.map { ts in
        let c = Calendar.current.dateComponents([.hour, .minute], from: Date(timeIntervalSince1970: ts))
        return Double((c.hour ?? 0) * 60 + (c.minute ?? 0)) },
      hypnoEpochMin: sleep.hypnoEpochSec / 60,
      tstRefinedH: sleep.tstRefinedH, effRefined: sleep.effRefined, spo2Trend: spo2Down,
      recoveryIndexH: recIdx?.h, recoveryIndexScore: recIdx?.score)
    state.history.upsert(r)
    refreshDailyMetrics()                   // D2/D3/D4 recompute from the updated history
    trimp = 0; zoneSec = [Double](repeating: 0, count: 5)   // reset for the new day
    stepCounter = StepCounter()
    live.dayStrain = 0; live.zoneMinutes = [0, 0, 0, 0, 0]; live.steps = 0; live.kcal = 0
    live.energy = Monitors.startEnergy(recovery: rec?.recovery, sleepScore: sleep.sleepScore)  // Monitors: recharge overnight
    hrSeries = []; stressSeries = []; energySeries = []; lastMonitorSample = nil
  }

  /// Auto-run flash backfill once each morning so last night's SLEEP appears without the user tapping anything.
  /// Fires when: connected, in the morning window, and today has no sleep record yet. Once per day (the sleepScore
  /// guard also prevents clobbering a sleep we already reconstructed). Recovery still needs live overnight HRV — flash
  /// has none — so this fills sleep/stages only; recovery follows once overnight BLE is stable.
  private var lastAutoBackfillTS: TimeInterval = 0
  private func maybeAutoBackfill() {
    guard whoop != nil, writeChar != nil, !backfilling else { return }
    let today = WhoopBLE.today()
    if state.history.days.first(where: { $0.date == today })?.sleepScore != nil { return }   // already have sleep today
    guard (4...20).contains(Calendar.current.component(.hour, from: Date())) else { return }  // wake → evening (recover a missed morning)
    let now = Date().timeIntervalSince1970
    guard now - lastAutoBackfillTS > 600 else { return }           // retry ≤ every 10 min (don't give up on one miss)
    lastAutoBackfillTS = now
    runBackfill()                                                  // → finishBackfill reconstructs + saves the night
  }

  /// I8 — drain the strap flash backlog into per-day history. Run on demand (DEV-verify: ts semantics +
  /// burst timing may need tuning on real data). cmd34 (range) → repeated cmd22 (stream type47) → cmd23
  /// (ack head, advance watermark) → cmd20 (abort) → aggregate + merge days not already present.
  public func runBackfill(userInitiated: Bool = false) {
    guard whoop != nil, writeChar != nil, !backfilling else { return }
    let generation = resetGeneration
    backfillUserInitiated = userInitiated
    if userInitiated { backfillResult = nil }                  // clear any stale "Sync from strap" message
    backfilling = true; backfillBuf = []; histHead = nil
    bfTypes = [:]; bfImu = 0; bfOptical = 0; histWatermark = nil
    guard write(cmd: 34, data: [], intent: .userBackfill) else {
      backfilling = false
      return
    }
    for cyc in 0..<6 {                                          // a few drain bursts
      DispatchQueue.main.asyncAfter(deadline: .now() + 1.0 + Double(cyc) * 2.5) { [weak self] in
        guard let self = self, self.resetGeneration == generation else { return }
        self.write(cmd: 22, data: [], intent: .userBackfill)
      }
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 17) { [weak self] in self?.finishBackfill(generation: generation) }
  }
  /// P1 — restrict flash rows to the LAST circadian night [≈ prev 20:00 → 11:00 of the latest sample's day] so the
  /// backfill stages ONE night, not a 16h day blob. 11:00 covers a morning lie-in; anything in the day/evening
  /// (after 11:00) is excluded — that was the source of the 13-16h "nights" and onset 17:57.
  private func circadianNightRows(_ rows: [Backfill.HistRow]) -> [Backfill.HistRow] {
    guard let maxTs = rows.map({ $0.ts }).max() else { return rows }
    let nw = lastNightWindow(endingNear: maxTs)                                   // shared [≈prev 20:00 → 11:00]
    let win = rows.filter { $0.ts >= nw.start && $0.ts <= nw.end }
    // P2 core-night guard: require real overnight coverage (≥30 samples in 00:00–05:00 local). A strap that only
    // streamed the evening/day (no core-night data — e.g. the non-active strap) returns nothing → "not captured",
    // NOT a bogus evening "sleep". (Sparse-night straps then also fail staging's ≥120 floor downstream — honest.)
    let coreN = win.filter { state.profile.isSleepCoreHour(Calendar.current.component(.hour, from: Date(timeIntervalSince1970: $0.ts))) }.count
    return coreN >= 30 ? win : []
  }
  private func finishBackfill(generation: UInt64) {
    guard resetGeneration == generation else {
      backfilling = false; backfillUserInitiated = false
      backfillQuarantineUntil = max(backfillQuarantineUntil, Date().timeIntervalSince1970 + 10)
      backfillBuf.removeAll()
      histHead = nil
      histWatermark = nil
      bfTypes.removeAll()
      bfImu = 0
      bfOptical = 0
      return
    }
    if let c = histHead {                                       // ack head → advance watermark
      let d: [UInt8] = [1, UInt8(c & 0xFF), UInt8((c >> 8) & 0xFF),
                        UInt8((c >> 16) & 0xFF), UInt8((c >> 24) & 0xFF), 0x11, 0, 0, 0]
      write(cmd: 23, data: d, intent: .userBackfill)
    }
    write(cmd: 20, data: [], intent: .userBackfill)
    let recs = Backfill.aggregate(backfillBuf, hrMax: hrMaxNow, hrRest: hrRest, tau: strainTau,
                                  male: state.profile.male)
    var newDays = 0; var recoveredSleep = false
    for r in recs where !state.history.days.contains(where: { $0.date == r.date }) {
      state.history.upsert(r); newDays += 1                     // don't clobber richer live nightly records
    }
    // ⭐ permanent fix — reconstruct last night's SLEEP from the flash history (connection-independent, WHOOP-style),
    // but only if today has no live sleep record yet (don't clobber a richer live night).
    let today = WhoopBLE.today()
    let liveSleepToday = state.history.days.first { $0.date == today }?.sleepScore != nil
    if !liveSleepToday {
      // P1 — stage ONLY the last circadian night (not "16h from the latest flash sample", which staged a 13-16h
      // day blob with garbage onset/wake when the strap recorded past the night).
      let samples = Backfill.sleepSamples(circadianNightRows(backfillBuf), hoursBack: 24)
      let sleep = SleepStaging.stage(samples, wasoMergeMin: 60)   // p14c: multi-round night — ≤60-min awakenings stay in-night as Wake
      if sleep.ok {
        recoveredSleep = true
        let r = RecoveryEngine.processNight(sleep, state: &state)   // recovery nil w/o HRV (flash has none) — sleep still saves
        if let r = r { recovery = r }
        rollupDay(sleep: sleep, rec: r,
                  onsetMin: sleep.onsetTs.map { WhoopBLE.minuteOfDay($0) },
                  wakeMin: sleep.wakeTs.map { WhoopBLE.minuteOfDay($0) },
                  recoveryIndexSamples: samples)            // flash night → compute Recovery Index from its HR
        fireMorningReport(sleep: sleep, rec: r)              // proactive morning report (deduped per day)
      } else {
        // P4 — the flash had no real overnight coverage for THIS strap (it didn't stream the night) → say so plainly
        // instead of inventing a bogus evening "sleep".
        finalizeNote = L("Last night wasn't captured on this strap — it didn't stream overnight. Switch to the strap you slept with and backfill that one.")
      }
    }
    refreshDailyMetrics(); saveState()
    if backfillUserInitiated {                                  // surface a result under the Settings → Device button
      if newDays == 0 && !recoveredSleep {
        backfillResult = L("Your strap is already up to date — nothing new to sync.")
      } else if recoveredSleep {
        backfillResult = String(format: L("Synced — recovered last night's sleep and %d day(s) of history."), newDays)
      } else {
        backfillResult = String(format: L("Synced — recovered %d day(s) of history."), newDays)
      }
    }
    backfillUserInitiated = false
    backfilling = false
  }

  // ── permanent fix — persist the live night buffer to disk so an app kill / relaunch overnight doesn't lose it ──
  private var nightBufURL: URL {
    FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("nightbuffer_\(WhoopBLE.activeAccountID).json")
  }
  private struct BufBlob: Codable { let saved: Double; let samples: [SleepSample] }
  private func saveNightBuffer() {
    guard let d = try? JSONEncoder().encode(BufBlob(saved: Date().timeIntervalSince1970, samples: nightBuffer)) else { return }
    try? d.write(to: nightBufURL, options: protectedFileWriteOptions)
  }
  private func loadNightBuffer() {
    guard let d = try? Data(contentsOf: nightBufURL), let b = try? JSONDecoder().decode(BufBlob.self, from: d),
          Date().timeIntervalSince1970 - b.saved < 20 * 3600 else { return }     // discard stale (>20h)
    nightBuffer = b.samples
  }
  private func clearNightBuffer() { try? FileManager.default.removeItem(at: nightBufURL) }

  /// D2/D3/D4 — recompute CTL/ATL/TSB, ACWR, VO₂max, readiness, and alerts from history; publish to LiveState.
  private func refreshDailyMetrics() {
    let m = DailyMetricsEngine.compute(state.history, state: state)
    live.ctl = m.ctl; live.atl = m.atl; live.tsb = m.tsb; live.acwr = m.acwr; live.alerts = m.alerts
    live.sleepDebt = m.sleepDebtH; live.sri = m.sri
    live.resilience = m.resilience; live.resilienceLevel = m.resilienceLevel
    for a in m.alerts where a.severity != .info && !notifiedAlerts.contains(a.id) {   // U6 push (warn/watch only)
      Notifier.fire(id: a.id, title: "GenieMax", body: a.message, route: "coach"); notifiedAlerts.insert(a.id)
      if proactiveOptIn {                                              // the coach also flags it in chat, unprompted
        postCoachChat(L("I'm keeping an eye on your numbers") + " — " + a.message + "\n[chips] "
          + L("Why is my recovery like this?") + " | " + L("What should I train today?"))
      }
    }
    checkRecoveryAnomaly()                                            // recovery red / sharp drop → proactive chat + push
    if let rhr = historyDays.compactMap({ $0.rhr }).last, rhr > 0 {     // VO₂max (Uth) from the most-recent AVAILABLE sleep
      live.vo2max = Physiology.uthVO2max(hrMax: state.params.hrMax(age: age), hrRest: rhr)   // RHR (persists through the day,
    }                                                                   // not just today's record which is empty until finalize)
    if let rec = recovery?.recovery {                                  // Readiness with the real TSB-norm
      live.readiness = Scores.readiness(recovery: rec,
        sleepScore: state.history.last?.sleepScore ?? rec, tsbNorm: m.tsbNorm)
    }
    // P2 — Strain Target (from recovery) + dynamic Sleep need (age baseline + today's strain + debt)
    live.strainTarget = (recovery?.recovery ?? state.history.last?.recovery).map { Scores.strainTarget(recovery: $0) }
    live.sleepNeedH = Scores.sleepNeedH(base: HealthRef.sleepNeed(age: age), dayStrain: live.dayStrain, debtH: m.sleepDebtH)
  }

  private let CUSTOM_SVC = CBUUID(string: "fd4b0001-cce1-4033-93ce-002d5875f58a")
  private let CH_WRITE   = CBUUID(string: "fd4b0002-cce1-4033-93ce-002d5875f58a")
  private let CH_NOTIFY  = CBUUID(string: "fd4b0005-cce1-4033-93ce-002d5875f58a")
  private let CH_N3      = CBUUID(string: "fd4b0003-cce1-4033-93ce-002d5875f58a")
  private let CH_N4      = CBUUID(string: "fd4b0004-cce1-4033-93ce-002d5875f58a")  // firmware Event channel (DoubleTap lands here LIVE first)
  private let CH_N7      = CBUUID(string: "fd4b0007-cce1-4033-93ce-002d5875f58a")
  private let HR_SVC     = CBUUID(string: "180D")
  private let HR_CHAR    = CBUUID(string: "2A37")
  private let BATT_SVC   = CBUUID(string: "180F")
  private let BATT_CHAR  = CBUUID(string: "2A19")              // battery level u8 %
  private let DIS_SVC    = CBUUID(string: "180A")
  private let DIS_SERIAL = CBUUID(string: "2A25")              // serial number string
  private let DIS_FW     = CBUUID(string: "2A26")              // firmware revision string
  private let DIS_MODEL  = CBUUID(string: "2A24")              // model number string (MG/5.0 detection)
  private let DIS_HW     = CBUUID(string: "2A27")              // hardware revision string ("WG50_r52" = 5.0)

  private var central: CBCentralManager!
  private var whoop: CBPeripheral?
  private var lastProgressTS: TimeInterval = 0  // BLE watchdog: wall-clock of last data (HR or custom) — wedge detector
  private var lastRecoverTS: TimeInterval = 0
  private var bleRecoveryStreak = 0             // consecutive connected-but-no-data bounces → likely a broken bond
  /// Connected to the strap but no data is flowing despite repeated recovery — usually the bond is held by ANOTHER
  /// phone (strap was used elsewhere). UI shows a banner advising Settings → Bluetooth → Forget This Device.
  @Published public var strapBondWarning = false
  public func dismissBondWarning() { strapBondWarning = false; bleRecoveryStreak = 0 }
  private var writeChar: CBCharacteristic?
  private var notifyChars: [CBCharacteristic] = []
  private let acc = Accum()
  private var seq: UInt8 = 1
  private var rrBuf: [Double] = []
  private var trendCount = 0
  private var lastRRClock: TimeInterval?
  private var lastRMSSD: Double?          // most recent RMSSD (RR or PPG), retained for the sleep buffer
  private var lastRMSSDSource: String?
  private var lastRMSSDQuality: Int?
  private var lastHRVClock: TimeInterval? // when ANY HRV (RR or PPG) was last computed
  private var ppgBuf: [Double] = []       // Q1 — rolling 30s PPG (k20 optical) for the PPG-HRV fallback
  private var spo2Fast: Double?, spo2Slow: Double?   // SpO₂ RED/IR ratio EWMA (fast vs slow baseline → relative index)
  private var histHead: UInt32?           // newest history record (from type36) → cmd23 watermark ack
  private var tempTimer: Timer?           // re-fires syncTemp so live skin_temp refreshes
  // overnight sleep buffer (full tier): one SleepSample/min → SleepStaging + RecoveryEngine at wake
  private var nightBuffer: [SleepSample] = []
  private var minKey: Int?
  private var minMotion = 0.0
  private var lastResp: Double?
  /// 12h anti-double-finalize lock — PERSISTED (per account): in-memory-only meant a relaunch let a second
  /// finalize re-commit the same night and clobber a manual sleep edit (the "edited wake time reverts" bug).
  private var lastFinalizeClock: TimeInterval? {
    get { let v = UserDefaults.standard.double(forKey: "lastFinalizeClock_\(WhoopBLE.activeAccountID)"); return v > 0 ? v : nil }
    set { UserDefaults.standard.set(newValue ?? 0, forKey: "lastFinalizeClock_\(WhoopBLE.activeAccountID)") }
  }
  // I8 flash backfill
  @Published public private(set) var backfilling = false   // published so the Settings → Device "Sync from strap" button can show progress
  private var backfillUserInitiated = false                // true only when the user tapped Sync (so auto-backfill stays silent)
  private var backfillBuf: [Backfill.HistRow] = []
  private var resetGeneration: UInt64 = 0
  private var backfillQuarantineUntil: TimeInterval = 0
  // RE instrumentation — what the strap streams from flash during a drain (to find motion/optical/RR history)
  private var bfTypes: [String: Int] = [:]    // "pt/k/len" → count
  private var bfImu = 0, bfOptical = 0
  private var histWatermark: UInt32?          // oldest unsynced record (from type36) — gap vs histHead = backlog size
  // I4 live strain accumulator (defaults; replace with CalibrationParams later)
  private var lastHRClock: TimeInterval?
  private var trimp = 0.0
  private var zoneSec = [Double](repeating: 0, count: 5)
  private let hrRest = 53.0, strainTau = 100.0
  private var age: Double { state.profile.ageD }             // from the editable Profile (drives all norms)
  private var weightKg: Double { state.profile.weightKg }
  private var heightCm: Double { state.profile.heightCm }
  private var male: Bool { state.profile.male }
  private var hrMaxNow: Double { state.params.hrMax(age: age) }   // measured HRmax wins, else Tanaka (D7)
  private var stepCounter = StepCounter()    // D6 pedometer over the IMU stream
  private var accelSum = 0.0, accelCount = 0  // Q6 mean |accel|−1g between HR samples for branched kcal
  private var hrRestBuf: [Double] = []        // Monitors v2: still-sample HR → intraday spread (SD) for stress
  private var hrvRestBuf: [Double] = []       // Monitors v2: still-sample RMSSD → intraday spread for stress
  private var tempRestBuf: [Double] = []      // Monitors v2 (#5): still-sample skin temp → intraday spread
  private var stressLevelSmooth = -1.0        // Monitors v2: EWMA-smoothed stress output (−1 = uninitialized)
  private var motionG = 0.0                    // Monitors: smoothed |accel|−1g for live motion state (responsive)
  private var motionGSlow = 0.0                // Monitors v2 (#5): slower EWMA → stress "Exercising" gate (no flip on brief peaks)
  private var lastMotionState: MotionState = .still   // Monitors: hysteresis state for the live still/moving/active indicator
  private var lastMonitorSample: TimeInterval? // Monitors: throttle intraday series appends
  private var workoutAcc: WorkoutAccumulator?     // U3 active session
  private var workoutTimer: Timer?
  private var workoutStart: TimeInterval = 0
  private var workoutHrvPre: Double?
  private var workoutStartSteps = 0               // G2: live step count at session start (for session steps/distance)
  private var lastActiveKcalForHealth = 0.0       // baseline for the per-minute active-energy delta written to Apple Health
  private var notifiedAlerts = Set<String>()      // U6 — dedup notifications per session

  /// Single entry for every HR reading (standard or custom): sets HR + accumulates TRIMP→strain + zone-time.
  private func ingestHR(_ hr: Int, source: String) {
    guard (40...220).contains(hr) else { return }
    live.hr = hr
    live.hrSource = source
    if hr > live.peakHR { live.peakHR = hr }                 // D7: session peak for measured-HRmax capture
    let now = Date().timeIntervalSince1970
    if let last = lastHRClock {
      let dt = min(max(now - last, 0), 5)                    // seconds, clamp gaps
      let hrr = max(0, min(1, (Double(hr) - hrRest) / (hrMaxNow - hrRest)))
      trimp += Physiology.banisterTRIMP(dtMin: dt / 60.0, hrr: hrr, male: state.profile.male)   // whole-day strain (correct)
      // Time-in-zones is a TRAINING metric → accumulate ONLY during an active workout (WHOOP-style: zones come from
      // activities). Counting all day piled every resting minute into Z1 (HRR<50% → zone 0) and inflated the card.
      // Auto-detected (not manually started) workouts contribute via todaySessions→sessionZone in bankLiveIntoToday().
      if workoutAcc != nil {
        zoneSec[Physiology.karvonenZone(hr: Double(hr), hrMax: hrMaxNow, hrRest: hrRest)] += dt
      }
      let prevStrain = live.dayStrain
      live.dayStrain = Scores.strain(trimp: trimp, tau: strainTau)
      live.zoneMinutes = zoneSec.map { $0 / 60.0 }
      let accelG = accelCount > 0 ? accelSum / Double(accelCount) : nil    // nil on live-only tier (no IMU)
      let totalPerMin = Physiology.branchedKcalPerMin(hr: Double(hr), accelG: accelG, weightKg: weightKg,
                          heightCm: heightCm, age: age, male: male, hrMax: hrMaxNow, hrRest: hrRest)          // Q6 (incl RMR floor)
      let rmrPerMin = state.profile.bmr / 1440                              // C1 resting floor (Mifflin/Katch ÷ day)
      live.kcal += totalPerMin * (dt / 60.0)
      live.activeKcal += max(0, totalPerMin - rmrPerMin) * (dt / 60.0)      // C1 active = total − resting
      accelSum = 0; accelCount = 0
      updateMonitors(dStrain: max(0, live.dayStrain - prevStrain), dt: dt, now: now)   // Stress + Energy + series
    }
    if workoutAcc != nil, !workoutPaused {                     // U3 route into the active session (frozen while paused)
      workoutAcc?.feed(ts: now, hr: hr); workoutStrain = workoutAcc?.strain ?? 0
      lapHRSum += hr; lapHRCount += 1                          // per-lap avg HR
    }
    lastHRClock = now
  }

  /// Monitors — recompute live Stress (0–3, motion-gated) + Energy (battery) + append intraday series.
  private func updateMonitors(dStrain: Double, dt: Double, now: TimeInterval) {
    let msLive = Monitors.motionState(motionG, prev: lastMotionState)   // hysteresis → no boundary chatter; drives indicator + still-baseline gate
    lastMotionState = msLive
    live.motion = msLive.rawValue
    let msStress = Monitors.motionState(motionGSlow)           // #5b smoothed — stress "Exercising" gate (no flip on brief peaks)
    // #1 Stress from HR + HRV (+a touch of skin temp) vs a RESTING baseline (WHOOP-style), NOT raw Baevsky SI.
    // Intraday still-samples give the SPREAD (SD); the persistent ~14-day #3 baseline gives the stable CENTER.
    // HRV uses the retained RMSSD (≤60 s) so a brief RR dropout degrades to HR-only and #4 the smoothed level holds.
    let freshHRV = (lastHRVClock.map { now - $0 < 60 } ?? false) ? lastRMSSD : nil
    if msLive == .still, let h = live.hr {
      hrRestBuf.append(Double(h)); if hrRestBuf.count > 1800 { hrRestBuf.removeFirst(hrRestBuf.count - 1800) }
      if let v = freshHRV, v > 0 { hrvRestBuf.append(v); if hrvRestBuf.count > 1800 { hrvRestBuf.removeFirst(hrvRestBuf.count - 1800) } }
      if let t = live.tempC { tempRestBuf.append(t); if tempRestBuf.count > 1800 { tempRestBuf.removeFirst(tempRestBuf.count - 1800) } }
    }
    func intradayMean(_ a: [Double]) -> Double? { a.isEmpty ? nil : a.reduce(0, +) / Double(a.count) }
    let hrBase = state.restHRBaseline.ready ? state.restHRBaseline.mean : (intradayMean(hrRestBuf) ?? 0)   // #3 stable center
    let hrvBase = state.restHRVBaseline.ready ? state.restHRVBaseline.mean : intradayMean(hrvRestBuf)
    let tempBase = state.restTempBaseline.ready ? state.restTempBaseline.mean : intradayMean(tempRestBuf)
    let ready = state.restHRBaseline.ready || hrRestBuf.count >= 90   // ready on launch once the persistent baseline exists
    let sr = Monitors.stressHRHRV(hr: Double(live.hr ?? 0), hrv: freshHRV, temp: live.tempC,
              hrBase: hrBase, hrSD: restStd(hrRestBuf), hrvBase: hrvBase, hrvSD: restStd(hrvRestBuf),
              tempBase: tempBase, tempSD: restStd(tempRestBuf), ready: ready, motion: msStress)
    // #2 EWMA-smooth the output so one spiky sample can't jolt the gauge. Activity jumps promptly; otherwise
    // stress eases in/out over ~45 s (the smoothing WHOOP/Fitbit apply to their continuous reading).
    let a = sr.isActivity ? 1.0 : dt / (45.0 + dt)
    stressLevelSmooth = stressLevelSmooth < 0 ? sr.level : stressLevelSmooth + a * (sr.level - stressLevelSmooth)
    live.stressLevel = stressLevelSmooth
    live.stressLabel = sr.isActivity ? sr.label : Monitors.stressLabel(stressLevelSmooth)
    updateRestBaseline()                                        // #3 feed the persistent daytime baseline ≤1×/day
    // Body Battery — DERIVED each update (morning seed − today's accumulated strain) so it self-corrects and can't
    // get stuck pinned at the 5% floor like the old free-running accumulator did.
    let energySeed = Monitors.startEnergy(recovery: recovery?.recovery, sleepScore: historyDays.last?.sleepScore)
    live.energy = Monitors.deriveEnergy(seed: energySeed, dayStrain: live.dayStrain)
    if lastMonitorSample == nil || now - lastMonitorSample! >= 20 {     // ~every 20s
      lastMonitorSample = now
      appendCapped(&hrSeries, Double(live.hr ?? 0))
      appendCapped(&stressSeries, stressLevelSmooth)
      appendCapped(&energySeries, live.energy)
      if let t = live.tempC { appendCapped(&tempSeries, t) }       // live skin-temp trend (only when promoted/streaming)
      if let s = live.spo2 { appendCapped(&spo2LiveSeries, s) }    // live relative-SpO₂ trend

    }
  }
  private func restStd(_ a: [Double]) -> Double {
    guard a.count >= 8 else { return 0 }
    let m = a.reduce(0, +) / Double(a.count)
    return (a.map { ($0 - m) * ($0 - m) }.reduce(0, +) / Double(a.count)).squareRoot()
  }
  /// #3 — feed the persistent ~14-day daytime resting baseline ONE observation per day (that day's still-sample
  /// resting means), guarded by restBaselineDate so a mid-day restart can't double-count the same day.
  private func updateRestBaseline() {
    let today = WhoopBLE.today()
    guard state.restBaselineDate != today, hrRestBuf.count >= 120 else { return }
    state.restBaselineDate = today
    state.restHRBaseline.update(hrRestBuf.reduce(0, +) / Double(hrRestBuf.count))
    if hrvRestBuf.count >= 30 { state.restHRVBaseline.update(hrvRestBuf.reduce(0, +) / Double(hrvRestBuf.count)) }
    if tempRestBuf.count >= 30 { state.restTempBaseline.update(tempRestBuf.reduce(0, +) / Double(tempRestBuf.count)) }
    saveState()
  }
  private func appendCapped(_ a: inout [Double], _ v: Double, cap: Int = 180) {
    a.append(v); if a.count > cap { a.removeFirst(a.count - cap) }
  }

  /// Shared instance so the app target's AppDelegate (which owns BLE *state restoration*) and the SwiftUI
  /// views reference the SAME manager. Lazily created → never instantiated by the Demo app (it uses its own).
  public static let shared = WhoopBLE()
  public override init() { super.init() }
  public func start() {
    #if os(iOS)
    if #available(iOS 17.0, *) {                            // Live Activity buttons → drive the live workout (run in-process)
      WorkoutIntentActions.onLap = { [weak self] in DispatchQueue.main.async { self?.lapButton() } }
      WorkoutIntentActions.onEnd = { [weak self] in DispatchQueue.main.async { self?.stopWorkout() } }
      WorkoutIntentActions.onTogglePause = { [weak self] in DispatchQueue.main.async { self?.toggleWorkoutPause() } }
    }
    #endif
    if dataUnlocked {                                       // locked → keep memory empty; buffers load on unlock (sign-in)
      loadNightBuffer()                                     // restore any night buffer from a prior run (app-kill safe)
      loadDayHRLog()                                        // P4: restore all-day HR ring for manual-log
      loadRhythmLog()                                       // passive AFib screening log (per-account)
      loadDismissedNaps()                                   // user-dismissed false naps (per-account)
      loadLiveDay()                                         // restore today's running totals (or fresh if a new day)
      rollOverIfNewDay()                                    // if persisted totals were from yesterday, bank + reset now
      restoreActiveWorkout()                                // resume an in-progress workout if the app was killed mid-session
      restoreRecoveryFromHistory()                          // recompute the Today recovery from the last night so it isn't blank after a relaunch
    }
    if central == nil {                                    // idempotent: AppDelegate launch + any stray re-entry
#if os(iOS)
      // State restoration: give the OS a restore identifier so it can RELAUNCH us into the background
      // (with bluetooth-central) and hand the strap back via willRestoreState if it terminates us overnight.
      central = CBCentralManager(delegate: self, queue: nil,
                                 options: [CBCentralManagerOptionRestoreIdentifierKey: "whooplocal.central"])
#else
      central = CBCentralManager(delegate: self, queue: nil)
#endif
    }
    refreshDailyMetrics()                                   // show metrics from persisted history at launch (empty when locked)
    if dataUnlocked { importFromHealth() }                  // locked → don't pull Health data into the empty state
    Notifier.configure()
    if alarmEnabled { Notifier.scheduleAlarm(minuteOfDay: alarmMinute) }   // re-arm the phone fallback for an already-on alarm (no re-toggle needed)
    if bedtimeAlarmEnabled { Notifier.scheduleBedtime(minuteOfDay: bedtimeMinute) }   // re-arm the bedtime phone fallback
    Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in self?.liveTick(); self?.bleWatchdog() }
  }

  /// Seed realistic sample data so the UI renders fully populated WITHOUT a strap. Available in Release too: it
  /// powers the App Review "Preview with sample data" demo mode (Guideline 2.1a — a reviewer with no hardware can
  /// verify every feature). Never persisted to disk — `demoPreviewActive` makes saveState a no-op.
  public func loadMock() {
    dataUnlocked = true                              // Demo / simulator preview is always unlocked (mock data, no login gate)
    var l = LiveState()
    l.connected = true; l.deviceName = "WHOOP 5AG"; l.notifCount = 1284
    l.serial = "5AG0296841"; l.firmware = "50.38.1.0"; l.hardwareRev = "WG50_r52"; l.battery = 78; l.rssi = -54; l.charging = true   // device card (mock)
    l.hr = 72; l.rmssd = 58; l.sdnn = 74; l.sd1 = 41; l.sd2 = 95; l.stressSI = 120
    l.tempC = 33.4; l.dayStrain = 11.2; l.zoneMinutes = [42, 21, 13, 6, 2]
    l.steps = 6480; l.kcal = 1820; l.readiness = 71; l.vo2max = 52.3
    l.ctl = 9.8; l.atl = 12.1; l.tsb = -2.3; l.acwr = 1.12; l.peakHR = 178
    l.energy = 68; l.stressLevel = 1.4; l.stressLabel = "Balanced"; l.motion = "moving"; l.spo2 = 99
    l.sd1 = 28; l.sd2 = 45                              // demo autonomic balance (SD1/SD2 ≈ 0.62 → parasympathetic)
    l.alerts = [Alert(id: "optimal_train", severity: .info,
                      message: "Good day to push — recovery is green and form is fresh.")]
    status = "streaming"; live = l
    rhythm = RhythmCheck.analyze(rr: (0..<60).map { 850 + 18 * sin(Double($0) * 0.4) })   // demo: a clean "Regular" reading
    // demo passive-screening log: mostly regular with 1 recent irregular → "monitoring" (shows the timeline + status)
    let nowTS = Date().timeIntervalSince1970
    let demoCats = ["regular", "regular", "variable", "regular", "regular", "regular", "regular", "regular", "regular", "irregular"]
    func demoRR(_ c: String) -> [Double] {
      if c == "irregular" { var a = [Double](); for _ in 0..<15 { a.append(contentsOf: [700, 1000, 720, 980]) }; return a }
      if c == "variable" { return (0..<60).map { 900 + 110 * sin(Double($0) * 0.6) } }
      return (0..<60).map { 857 + (($0 % 2 == 0) ? 12.0 : -12.0) }
    }
    rhythmLog = demoCats.enumerated().map { i, c in
      let res = RhythmCheck.analyze(rr: demoRR(c), minBeats: 30)        // full result → tappable detail in Demo too
      return AFLogEntry(ts: nowTS - Double(demoCats.count - i) * 1800, cat: res.category.rawValue, meanHR: res.meanHR, result: res)
    }
    afScreenOptIn = true
    recomputeAFOutcome()
    knownStraps = [   // mock: a 5.0 + an MG so both model badges show in Demo
      StrapInfo(id: "demo-A", serial: "5AG0296841", name: "WHOOP 5AG0296841", rssi: -54, lastSeen: 1781150000),
      StrapInfo(id: "demo-B", serial: "5AM0331473", name: "WHOOP 5AM0331473", rssi: -78, lastSeen: 1781140000)]
    preferredStrapID = "demo-A"
    hrSeries = (0..<60).map { 70 + 18 * abs(sin(Double($0) / 7)) }
    stressSeries = (0..<60).map { max(0, 1.3 + sin(Double($0) / 9)) }
    energySeries = (0..<60).map { 92 - Double($0) * 0.42 }
    hrvTrend = (0..<40).map { HRVPoint(id: $0, rmssd: 55 + 9 * sin(Double($0) / 5)) }
    recovery = RecoveryResult(recovery: 72, readiness: 71, ready: true, nights: 34)
    let demoHypno: [Int] = (0..<90).map { k in
      if k % 30 == 0 { return 3 }                  // brief wake
      if k < 45 && k % 16 < 5 { return 0 }          // deep, front-loaded
      if k > 45 && k % 16 > 11 { return 2 }         // REM, back-loaded
      return 1                                      // light
    }
    let demoHRTrack: [Double] = demoHypno.enumerated().map { i, s in   // P2 demo overlay: HR tracks the stage
      let base = [50.0, 55.0, 62.0, 64.0][s]; return base + 1.5 * sin(Double(i) / 4)
    }
    let demoSpo2: [Double] = (0..<80).map { i -> Double in
      let base: Double = 100 + 1.2 * sin(Double(i) / 7)
      let dip: Double = (i > 40 && i < 50) ? 4 : 0
      return base - dip
    }
    var h = DailyHistory()
    for i in 0..<60 {
      let p = Double(i)
      h.upsert(DailyRecord(date: String(format: "d%03d", i),
        dayStrain: 8 + 5 * abs(sin(p / 6)), rhr: 52 + 3 * sin(p / 9), lnRMSSD: log(54 + 10 * sin(p / 5)),
        sdnn: 70 + 8 * sin(p / 7), resp: 14 + sin(p / 8), skinTemp: 33.3 + 0.3 * sin(p / 10),
        sleepScore: 80 + 12 * sin(p / 4), recovery: 60 + 22 * sin(p / 5), readiness: 58 + 20 * sin(p / 5),
        deep: 80 + Int(15 * sin(p / 3)), rem: 95 + Int(15 * cos(p / 3)),
        light: 230 + Int(20 * sin(p / 4)), wake: 8 + Int(4 * abs(cos(p / 2))),
        steps: 6000 + Int(2500 * abs(sin(p / 6))), kcal: 1700 + 400 * abs(sin(p / 6)),
        onsetMin: 1380 + 18 * sin(p / 3), wakeMin: 420 + 16 * cos(p / 3),
        hypnogram: i == 59 ? demoHypno : nil,
        hypnoHR: i == 59 ? demoHRTrack : nil,
        hypnoStartMin: i == 59 ? 1380 : nil,            // 23:00; 90 points over 8h → 5.33 min each
        hypnoEpochMin: i == 59 ? 480.0 / 90 : nil,
        tstRefinedH: i == 59 ? 6.3 : nil, effRefined: i == 59 ? 84 : nil,
        spo2Trend: i == 59 ? demoSpo2 : nil,
        recoveryIndexH: i == 59 ? 1.2 : nil, recoveryIndexScore: i == 59 ? 82 : nil))
    }
    state.history = h
    for r in h.days {                                   // seed baselines so the demo shows real contributor decomposition
      if let ln = r.lnRMSSD { state.hrvBaseline.update(ln) }
      if let rh = r.rhr { state.rhrBaseline.update(rh) }
      if let rp = r.resp { state.respBaseline.update(rp) }
      if let sc = r.sleepScore { state.sleepBaseline.update(sc) }
    }
    let wkStart = Date().timeIntervalSince1970 - 5400                 // ~1.5h ago → shows in Today's Activities card
    state.workouts = [WorkoutSession(id: "demo", start: wkStart, end: wkStart + 2700, durationSec: 2700,
      hrMin: 92, hrAvg: 142, hrMax: 171, zoneSec: [300, 600, 900, 600, 300], strain: 12.4,
      kcal: 380, hrvPre: 62, hrvPost: 48, type: "Run")]
    dayHRLog = (0..<300).map { i in                     // seed ~5h HR ring (manual-log + TWO demo naps to show the multi-nap card)
      let ts = wkStart + 5400 - Double(300 - i) * 60    // ends ≈now
      let inWorkout = ts >= wkStart && ts <= wkStart + 2700
      let nap1 = i >= 40 && i < 68                       // ~28 min still + low HR
      let nap2 = i >= 120 && i < 152                     // ~32 min still + low HR (a second, separate nap)
      let hr = inWorkout ? 150 : ((nap1 || nap2) ? 58 : 95)   // naps clearly below resting+margin; awake clearly above
      let steps = (nap1 || nap2) ? 0 : i                // moving (cumulative) except still during naps
      return HRMin(ts: ts, hr: hr, steps: steps)
    }
    // demo body-composition scans — 3 over ~2 months showing recomposition (fat ↓, muscle ↑) + a slight arm imbalance
    let now = Date().timeIntervalSince1970, day = 86400.0
    state.bodyScans = [
      BodyScan(ts: now - 60 * day, weightKg: 84.5, bmi: 25.2, bodyFatPct: 18.5, bodyFatMassKg: 15.6, leanKg: 68.9,
        smmKg: 38.4, bmr: 1780, visceralFat: 88, bodyWaterL: 50.1, proteinKg: 13.6, mineralsKg: 4.6, inbodyScore: 78,
        metabolicAge: 27, segmentalLeanKg: [3.7, 3.6, 30.8, 10.4, 10.1], segmentalFatKg: [0.5, 0.5, 7.2, 1.5, 1.5],
        ecwTbw: 0.382, phaseAngle: 6.1, source: "photo", icwL: 31.0, ecwL: 19.1,
        segmentalLeanPct: [98, 97, 100, 99, 98], segmentalFatPct: [96, 98, 104, 95, 95]),
      BodyScan(ts: now - 30 * day, weightKg: 83.6, bmi: 24.9, bodyFatPct: 16.4, bodyFatMassKg: 13.7, leanKg: 69.9,
        smmKg: 39.3, bmr: 1805, visceralFat: 80, bodyWaterL: 50.9, proteinKg: 13.9, mineralsKg: 4.7, inbodyScore: 81,
        metabolicAge: 25, segmentalLeanKg: [3.9, 3.8, 31.1, 10.7, 10.6], segmentalFatKg: [0.4, 0.4, 6.4, 1.3, 1.3],
        ecwTbw: 0.379, phaseAngle: 6.4, source: "photo", icwL: 31.6, ecwL: 19.3,
        segmentalLeanPct: [101, 95, 101, 100, 99], segmentalFatPct: [92, 95, 96, 90, 90]),
      BodyScan(ts: now - 2 * day, weightKg: 83.2, bmi: 24.8, bodyFatPct: 15.0, bodyFatMassKg: 12.5, leanKg: 70.7,
        smmKg: 40.1, bmr: 1822, visceralFat: 74, bodyWaterL: 51.5, proteinKg: 14.1, mineralsKg: 4.8, inbodyScore: 84,
        metabolicAge: 24, segmentalLeanKg: [3.95, 3.55, 31.4, 10.9, 10.8], segmentalFatKg: [0.4, 0.4, 5.9, 1.2, 1.2],
        ecwTbw: 0.377, phaseAngle: 6.6, source: "photo", icwL: 32.1, ecwL: 19.4,
        segmentalLeanPct: [102, 92, 101, 100, 99], segmentalFatPct: [90, 93, 88, 89, 89])]
    refreshDailyMetrics()                               // compute CTL/ATL/TSB/SRI/Resilience for the demo
  }

  /// App Review demo mode (Guideline 2.1a): populate the whole app with sample data so a reviewer (or a curious
  /// user) can explore every feature without a strap or an account. Transient — `demoPreviewActive` blocks all
  /// disk writes so it never touches a real account's saved state.
  public func enterDemoPreview() {
    demoPreviewActive = true
    loadMock()
    DispatchQueue.main.async { self.bumpConfig() }
  }

#if DEBUG
  /// Dev hook (launch WhoopDemo with `--environment TEST_ACTIVITY=1`): exercise all three Activity entry
  /// points (auto-detect / manual-log / live start→stop) against the seeded demo data and PUT a
  /// before/after snapshot of the cascade outputs to Firebase `whoop/activity_test.json` for remote
  /// verification. Demo-only — never injects into the real WhoopLocal collector.
  public func runActivityTest() {
    var snaps: [[String: Any]] = []
    func snap(_ label: String) {
      let today = WhoopBLE.today()
      let r = state.history.days.first { $0.date == today }
      snaps.append([
        "label": label,
        "workouts": state.workouts.count,
        "today_strain": r?.dayStrain ?? 0,
        "ctl": live.ctl ?? 0, "atl": live.atl ?? 0, "tsb": live.tsb ?? 0,
        "strain_target": live.strainTarget ?? 0, "sleep_need_h": live.sleepNeedH ?? 0,
        "last_type": state.workouts.last?.type ?? "-",
        "last_strain": state.workouts.last?.strain ?? 0,
      ])
    }
    refreshDailyMetrics()
    snap("0_before")

    let now = Date().timeIntervalSince1970
    // inject a fresh 30-min Z3+ block (≈40→10 min ago) the seeded workout doesn't cover, hard enough to clear
    // the auto-detect strain≥8 gate
    for i in 0..<dayHRLog.count where dayHRLog[i].ts >= now - 2400 && dayHRLog[i].ts <= now - 600 {
      dayHRLog[i] = HRMin(ts: dayHRLog[i].ts, hr: 160)
    }

    maybeAutoDetect()                                   // P3 — finds the uncovered block → logs "Auto"
    snap("1_auto_detect")

    _ = logActivity(type: "Walk",                       // P4 — reconstruct from the seeded workout window
                    start: Date(timeIntervalSince1970: now - 5400),
                    end: Date(timeIntervalSince1970: now - 2700))
    snap("2_manual_log")

    startWorkout(type: "Cardio")                        // U3 — live start→track→stop (realistic ~2s HR spacing)
    let t0 = now - 1500
    for m in 0..<750 { workoutAcc?.feed(ts: t0 + Double(m) * 2, hr: 160) }
    stopWorkout()
    snap("3_live_stop")

    _ = snaps    // dev test hook injects + recomputes the Activity cascade in place; cloud verification dump removed
  }
#endif

  private var healthReadTick = 0
  /// Proactive triggers evaluated on the 3 s tick: sustained-inactive stress (motion-aware) + Move-goal close/nudge.
  private func proactiveTick() {
    let now = Date().timeIntervalSince1970
    // High stress ≥2.2/3 for ≥10 min while STILL (so it's life-stress, not exercise) — 2 h cooldown.
    if live.stressLevel >= 2.2, live.motion == "still", !activeWorkout {
      if stressHighSince == nil { stressHighSince = now }
      if let t0 = stressHighSince, now - t0 >= 600, now - lastStressNotifyTS >= 7200, proactiveOptIn {
        lastStressNotifyTS = now
        let a = ProactiveInsights.stressAlert(level: live.stressLevel, minutes: Int((now - t0) / 60),
                                              hr: live.hr, rhr: state.history.last?.rhr)
        Notifier.fire(id: "stress-\(Int(now))", title: a.title, body: a.body, route: "stress")
      }
    } else { stressHighSince = nil }
    // Move goal: congratulate on crossing; nudge once around 17-19h if clearly behind (<60%).
    let done = Int(activeBurnToday), goal = moveGoal
    let hour = Calendar.current.component(.hour, from: Date())
    if goal > 0 {
      if done >= goal {
        let m = ProactiveInsights.moveDone(goal: goal)
        proactiveFire(key: "move-done-\(WhoopBLE.today())", title: m.title, body: m.body)
      } else if (17...19).contains(hour), done < goal * 6 / 10 {
        let m = ProactiveInsights.moveNudge(done: done, goal: goal)
        proactiveFire(key: "move-nudge-\(WhoopBLE.today())", title: m.title, body: m.body)
      }
    }
    // Bedtime reminder (WHOOP Sleep-Planner): wake anchor (median of last 7 real wakes) − tonight's need (incl. strain
    // + debt) − 15 min to fall asleep. Fires once, 30-60 min before the recommended bedtime, evenings only, needs ≥3 nights.
    let wakes = historyDays.suffix(10).compactMap { $0.wakeMin }
    if wakes.count >= 3, hour >= 19 || hour < 2 {
      let wakeAnchor = Int(wakes.sorted()[wakes.count / 2])
      let needH = live.sleepNeedH ?? 8
      let bedMin = (wakeAnchor - Int(needH * 60) - 15 + 2880) % 1440
      let nowMin = Int(WhoopBLE.minuteOfDay(now))
      let untilBed = ((bedMin - nowMin) % 1440 + 1440) % 1440
      if (30...60).contains(untilBed) {
        let b = ProactiveInsights.bedtime(bedMin: bedMin, wakeMin: wakeAnchor, needH: needH, debtH: live.sleepDebt)
        proactiveFire(key: "bedtime-\(WhoopBLE.today())", title: b.title, body: b.body, route: "sleep")
      }
    }
    // Day in review (Garmin Body-Battery daily summary) — once, at 20:00.
    if hour == 20 {
      let zm = todayZoneMinutes
      let d = ProactiveInsights.dayInReview(strain: todayStrain, steps: todaySteps,
        activeKcal: Int(activeBurnToday), totalKcal: Int(burnedToday), energy: live.energy,
        hardZoneMin: Int(zm.dropFirst(2).reduce(0, +)))
      proactiveFire(key: "dayreview-\(WhoopBLE.today())", title: d.title, body: d.body)
    }
    // Daytime inactivity (Garmin Move alert): steps stagnant ≥60 min while still & awake hours; 2 h cooldown.
    if live.steps != lastStepsSeen { lastStepsSeen = live.steps; lastStepsChangeTS = now }
    if (9...20).contains(hour), live.motion == "still", !activeWorkout, lastStepsChangeTS > 0,
       now - lastStepsChangeTS >= 3600, now - lastInactivityNotifyTS >= 7200, proactiveOptIn {
      lastInactivityNotifyTS = now
      let m = ProactiveInsights.inactivityNudge(stillMin: Int((now - lastStepsChangeTS) / 60))
      Notifier.fire(id: "inactive-\(Int(now))", title: m.title, body: m.body)
    }
    // Abnormal rest-HR (Garmin pattern): HR ≥ max(100, RHR+45) sustained ≥10 min while still & not exercising; once/day.
    let rhr = state.history.last?.rhr
    if let hr = live.hr, Double(hr) >= max(100, (rhr ?? 60) + 45), live.motion == "still", !activeWorkout {
      if hrHighSince == nil { hrHighSince = now }
      if let t0 = hrHighSince, now - t0 >= 600 {
        let a = ProactiveInsights.abnormalRestHR(hr: hr, rhr: rhr, minutes: Int((now - t0) / 60))
        proactiveFire(key: "abnhr-\(WhoopBLE.today())", title: a.title, body: a.body, route: "recovery")
      }
    } else { hrHighSince = nil }
    // Weekly report — Monday morning (8-10h), last 7 full days vs the 7 before (needs ≥3 recorded days).
    if Calendar.current.component(.weekday, from: Date()) == 2, (8...10).contains(hour) {
      let past = historyDays.filter { $0.date < WhoopBLE.today() }
      let week = past.suffix(7), prev = past.dropLast(min(7, week.count)).suffix(7)
      if week.count >= 3 {
        let nights = week.filter { $0.sleepScore != nil }
        let avgH: Double = nights.isEmpty ? 0 : nights.map(\.asleepHours).reduce(0, +) / Double(nights.count)
        let scores = week.compactMap { $0.sleepScore }, recs = week.compactMap { $0.recovery }
        let b = Analytics.behavior(state.workouts, now: now, windowDays: 7)
        let m = ProactiveInsights.weeklyReport(
          weekStrain: week.map { $0.dayStrain }.reduce(0, +), prevWeekStrain: prev.map { $0.dayStrain }.reduce(0, +),
          sessions: b.sessions, avgSleepH: avgH,
          avgSleepScore: scores.isEmpty ? nil : scores.reduce(0, +) / Double(scores.count),
          avgRecovery: recs.isEmpty ? nil : recs.reduce(0, +) / Double(recs.count),
          monotony: b.monotony, steps: week.compactMap { $0.steps }.reduce(0, +),
          kcal: Int(week.compactMap { $0.kcal }.reduce(0, +)))
        proactiveFire(key: "weekly-\(WhoopBLE.today())", title: m.title, body: m.body, route: "trends")
      }
    }
    alarmTick()                                                  // smart alarm arm/re-arm + light-sleep early wake
    bedtimeTick()                                                // 2nd alarm: wrist buzz at bedtime
  }

  /// 3-second live tick: roll over at local midnight, accumulate overnight samples, run the proactive coach,
  /// periodically refresh from Apple Health, and expire stale RR-only HRV metrics. Off-device sync is the
  /// E2EE engine only — no plaintext dashboard export.
  public func liveTick() {
    guard dataUnlocked else { return }     // locked → nothing to roll over / sample / import while signed out
    rollOverIfNewDay()                                          // reset "Today" totals at local midnight
    sampleMinute()                                              // accumulate overnight SleepSamples
    proactiveTick()                                             // proactive coach (stress / move-goal)
    healthReadTick += 1; if healthReadTick % 40 == 0 { importFromHealth() }   // ~every 2 min: refresh weight/steps from Health
    // RR-only metrics (SDNN/SD1/SD2/stress) expire after 30s without fresh RR; RMSSD survives on the
    // PPG fallback (expires only when neither RR nor PPG produced HRV for 30s).
    let now0 = Date().timeIntervalSince1970
    if (lastRRClock.map { now0 - $0 > 30 } ?? true) {
      live.sdnn = nil; live.sd1 = nil; live.sd2 = nil; live.stressSI = nil
    }
    if (lastHRVClock.map { now0 - $0 > 30 } ?? true) { live.rmssd = nil; live.hrvSource = ""; live.hrvQuality = nil }
  }

  // MARK: central
  /// Re-attach to the strap with the least churn: prefer the live OS-level link (shared with the official WHOOP
  /// app — no scan thrash) → pending reconnect on the known peripheral → fresh scan. Used on launch, disconnect,
  /// connect-failure, and the watchdog.
  private func attachStrap(_ c: CBCentralManager) {
    guard dataUnlocked else { status = "signed out"; return }   // locked: don't scan/connect (strap-while-locked = pause, v1)
    // Use the account-aware adoptDecision (NOT "any WHOOP"): a fresh/other account must NOT auto-grab a strap that an
    // OS-level connection still holds open from the previous account (that leaked the prior person's stream into a new
    // account). adoptDecision = .connect only for this account's own bound strap or an explicit preference.
    if let p = c.retrieveConnectedPeripherals(withServices: [CUSTOM_SVC, HR_SVC])
        .first(where: { adoptDecision(forStrap: $0.identifier.uuidString) == .connect }) {  // B10: name check was redundant (already filtered to WHOOP services) and hid name-nil straps
      status = "connecting \(p.name ?? "WHOOP")"; whoop = p; p.delegate = self; c.connect(p)
    } else if let w = whoop, adoptDecision(forStrap: w.identifier.uuidString) == .connect {
      status = "reconnecting"; c.connect(w)                  // iOS re-establishes when the strap is available again
    } else {
      status = "scanning"; c.scanForPeripherals(withServices: nil)
    }
  }
  /// True if `p` is the strap the user picked — or any WHOOP when no preference is set (the default single-strap path).
  private func matchesPreferred(_ p: CBPeripheral) -> Bool {
    guard let pref = preferredStrapID, !pref.isEmpty else { return true }
    return p.identifier.uuidString == pref
  }
  private func saveKnownStraps() {
    if let d = try? JSONEncoder().encode(knownStraps) { UserDefaults.standard.set(d, forKey: "known_straps") }
  }
  /// Picker "Scan" — discover all nearby WHOOP straps for ~6 s WITHOUT auto-connecting, then resume normal behaviour.
  public func scanForStraps() {
    guard let c = central, c.state == .poweredOn else { return }
    // B10: surface straps already held open by iOS (e.g. bonded to the official app) — they do not advertise
    // while connected, so a scan alone misses them. retrieveConnectedPeripherals finds them by custom service.
    for cp in c.retrieveConnectedPeripherals(withServices: [CUSTOM_SVC]) {
      let nm = cp.name ?? ""
      let ser = nm.uppercased().hasPrefix("WHOOP ") ? String(nm.dropFirst(6)) : nm
      knownStraps = StrapRegistry.upsert(knownStraps, StrapInfo(id: cp.identifier.uuidString, serial: ser,
                                         name: nm.isEmpty ? "WHOOP (connected)" : nm, rssi: 0,
                                         lastSeen: Date().timeIntervalSince1970))
    }
    saveKnownStraps()
    discoveryMode = true; c.scanForPeripherals(withServices: nil)
    DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak self] in
      guard let self = self, let c = self.central else { return }
      self.discoveryMode = false
      if self.live.connected { c.stopScan() } else { self.attachStrap(c) }   // resume: keep the link, or (re)connect to the preferred
    }
  }
  /// Pick which strap to connect — persists the choice and switches the live link if a different one is connected.
  public func selectStrap(_ id: String) {
    preferredStrapID = id; UserDefaults.standard.set(id, forKey: "preferred_strap")
    var reg = WhoopBLE.loadRegistry()                       // keep the active account's bound strap in sync (1 account = 1 strap)
    if let a = reg.activeID { reg = AccountStore.bindStrap(reg, id: a, strapID: id); WhoopBLE.saveRegistry(reg) }
    bumpConfig()                                            // registry-derived UI (bound-strap radio, onboarding Done gate) re-reads
    guard let c = central else { return }
    if let w = whoop, w.identifier.uuidString != id {        // currently on a different strap → drop it, didDisconnect re-attaches to the chosen
      whoop = nil; live = LiveState(); status = "switching"; c.cancelPeripheralConnection(w)
    } else if !live.connected {
      attachStrap(c)
    }
  }
  /// Forget a strap from the registry (and clear it as the preference if it was selected).
  public func forgetStrap(_ id: String) {
    strapBondWarning = false; bleRecoveryStreak = 0
    knownStraps.removeAll { $0.id == id }; saveKnownStraps()
    if preferredStrapID == id { preferredStrapID = nil; UserDefaults.standard.removeObject(forKey: "preferred_strap") }
    var reg = WhoopBLE.loadRegistry(); var changed = false     // unbind from any account that used this strap
    for a in reg.accounts where a.strapID == id { reg = AccountStore.bindStrap(reg, id: a.id, strapID: nil); changed = true }
    if changed { WhoopBLE.saveRegistry(reg); bumpConfig() }
  }

  // MARK: - Multi-account switching (P4)
  /// Accounts sorted most-recently-active first (for the switcher UI).
  public var accounts: [Account] { WhoopBLE.loadRegistry().accounts.sorted { $0.lastActive > $1.lastActive } }
  public var activeAccount: Account? { WhoopBLE.loadRegistry().active }

  /// Persist EVERYTHING for the currently-active account (state + the 4 transient files) before we switch away.
  private func persistCurrentAccount() {
    refreshLoadNow()                                   // bank live + workout into today's record
    saveState(); saveDayHRLog(); saveLiveDay(); saveNightBuffer(); saveRhythmLog()
  }
  /// Load the (now-active) account's data + theme + AI key + chat into memory.
  private func loadActiveAccountIntoMemory() {
    state = WhoopBLE.loadState()                        // reads the active account's whoop_state_<id>.json
    live = LiveState()
    loadNightBuffer(); loadDayHRLog(); loadLiveDay(); rollOverIfNewDay(); restoreActiveWorkout(); loadRhythmLog(); loadDismissedNaps()
    userName = WhoopBLE.loadUserName()                  // greeting follows the active account (per-account name)
    setAccent(AccentColor.saved)                        // scoped theme → Brand rebuild + .id(ble.accent) TabView rebuild
    ChatStore.shared.reload()                           // scoped chat log (AI key/config read lazily, already scoped)
    restoreRecoveryFromHistory()                        // recovery is in-memory-only (set at night-finalize) → recompute from the last night so it survives relaunch/switch
    refreshDailyMetrics()                                // recompute derived metrics (VO₂max / Cardio Age / readiness / CTL…) for THIS account so cards never keep the previous (e.g. admin) account's numbers after a switch or delete-active
  }

  /// `recovery` is computed at night-finalize and held only in memory; after a relaunch or an account switch it's nil
  /// → the Today ring shows "--" even though the data + baselines are there. Recompute it from the most-recent
  /// finalized night's stored HRV/RHR vs the (already-built) baselines — using the pure scorer so we DON'T fold the
  /// night into the baselines again (no double-count). nil last-night HRV → stays "--" (legit, no recovery that night).
  private func restoreRecoveryFromHistory() {
    guard recovery == nil else { return }
    guard let n = historyDays.last, let ln = n.lnRMSSD, let rhr = n.rhr,
          let zh = state.hrvBaseline.z(ln), let zr = state.rhrBaseline.z(rhr) else { return }
    let zResp = n.resp.flatMap { state.respBaseline.z($0) } ?? 0
    let zSleep = n.sleepScore.flatMap { state.sleepBaseline.z($0) } ?? 0
    let rec = Scores.recovery(zHRV: zh, zRHR: zr, zRR: zResp, zSleep: zSleep, weights: state.params.recoveryWeights)
    let rdy = Scores.readiness(recovery: rec, sleepScore: n.sleepScore ?? rec, tsbNorm: 50, illnessPenalty: 0)
    recovery = RecoveryResult(recovery: rec, readiness: rdy, ready: true, nights: state.hrvBaseline.n)
  }
  // MARK: - Login gate (WHOOP-style data lock) — drive lock/unlock off the persisted app-login identity.
  /// First sign-in for an identity that finds existing on-device data → ask whether to adopt it (P3, default yes).
  public struct AdoptPrompt: Equatable { public let identityAcctId: String; public let accountName: String }
  @Published public var pendingAdoptChoice: AdoptPrompt? = nil

  /// Re-evaluate the gate from the persisted identity and load/flush data to match. Call after any sign-in/out.
  public func syncDataGate() {
    let unlocked = WhoopBLE.hasPersistedIdentity()
    if unlocked, !dataUnlocked { beginUnlock() }
    else if !unlocked, dataUnlocked { lockData() }
  }

  /// Decide WHICH local account this signed-in identity owns, then unlock — or ask first on a first sign-in that
  /// would adopt pre-existing data. Returning identities load their linked account; fresh installs link the active
  /// (empty) account silently.
  private func beginUnlock() {
    guard let idAcct = WhoopBLE.persistedIdentityAccountId() else { unlockData(); return }
    let decision = IdentityLink.decide(
      identityAcctId: idAcct,
      linkedLocal: WhoopBLE.linkedLocalAccount(idAcct),
      activeAccountId: WhoopBLE.activeAccountID,
      activeOwner: WhoopBLE.identityForLocalAccount(WhoopBLE.activeAccountID),
      activeHasStoredData: WhoopBLE.hasStoredAccountData())
    switch decision {
    case .loadLinked(let localId):                               // returning identity → its linked account
      makeLocalActive(localId); unlockData()
    case .freshAccount:                                          // active account belongs to ANOTHER identity → don't steal it…
      if let orphan = orphanAccountWithData() {                  // …but if some UNOWNED account has data (e.g. reclaim your own after a link reset), offer adopt instead of silently going fresh
        makeLocalActive(orphan)
        let name = WhoopBLE.loadRegistry().active?.name ?? L("your current data")
        pendingAdoptChoice = AdoptPrompt(identityAcctId: idAcct, accountName: name)   // stay locked until resolved
      } else {
        createFreshLinkedAccount(for: idAcct); unlockData()
      }
    case .askAdopt:                                              // unlinked device-only/orphan data → ASK (legit upgrade)
      let name = WhoopBLE.loadRegistry().active?.name ?? L("your current data")
      pendingAdoptChoice = AdoptPrompt(identityAcctId: idAcct, accountName: name)   // stay locked until resolved
    case .linkActive:                                            // fresh install / empty unlinked → link the active account
      WhoopBLE.linkIdentity(idAcct, toLocal: WhoopBLE.activeAccountID); unlockData()
    }
  }

  /// Create a fresh empty account, make it active, and link it to this identity. Shared by the "new identity while
  /// another identity owns the active account" path (beginUnlock) and the "don't adopt" branch of resolveAdopt — so
  /// signing in as a new person never lands on someone else's data.
  private func createFreshLinkedAccount(for identityAcctId: String) {
    let id = UUID().uuidString; let now = Date().timeIntervalSince1970
    let reg = AccountStore.add(WhoopBLE.loadRegistry(),
                               Account(id: id, name: "New account", strapID: nil, createdAt: now, lastActive: now),
                               makeActive: true)
    WhoopBLE.saveRegistry(reg)                                   // fresh empty account becomes active
    WhoopBLE.linkIdentity(identityAcctId, toLocal: id)
    reconnectStrap(nil)                                         // drop the previous account's strap + clear the (global) preference → no stream leaks into this fresh account before its own strap is picked
    pendingNewAccountSetup = true                                // new person, own account → force profile + (own) strap setup (RootView presents onboarding from the profile step)
  }
  /// A brand-new account was just created for a freshly signed-in identity → drive the onboarding profile + strap-pair
  /// flow once (RootView observes this). A new person = their own strap, so they must pick/pair one before finishing.
  @Published public var pendingNewAccountSetup = false

  /// An account that has saved data on disk but is owned by NO identity (an orphan) — e.g. the user's own data after
  /// a link reset, or the migrated first-run account. Safe to offer for adoption: adopting an orphan steals from
  /// nobody (unlike an account already owned by another identity). Most-recently-active orphan wins.
  private func orphanAccountWithData() -> String? {
    let links = WhoopBLE.allIdentityLinks()
    return WhoopBLE.loadRegistry().accounts
      .filter { IdentityLink.owner(of: $0.id, links: links) == nil
                && FileManager.default.fileExists(atPath: WhoopBLE.scopedStateURL($0.id).path) }
      .sorted { $0.lastActive > $1.lastActive }
      .first?.id
  }

  /// Resolve the first-sign-in adopt prompt. `useExisting` (default) links the identity to the current local
  /// account so its data reappears; otherwise a fresh empty account is created for this identity.
  public func resolveAdopt(useExisting: Bool) {
    guard let p = pendingAdoptChoice else { return }
    pendingAdoptChoice = nil
    if useExisting {
      WhoopBLE.linkIdentity(p.identityAcctId, toLocal: WhoopBLE.activeAccountID)
    } else {
      createFreshLinkedAccount(for: p.identityAcctId)
    }
    unlockData()
  }

  /// UNLOCK: load the active account's data into memory and resume BLE.
  public func unlockData() {
    guard !dataUnlocked else { return }
    dataUnlocked = true
    loadActiveAccountIntoMemory()            // state + transient buffers + theme + chat from the active account's files (also refreshes derived metrics)
    if let c = central { attachStrap(c) }    // resume the strap link (paused while locked)
    bumpConfig()
  }
  /// Set the registry's active account without the full switch machinery (we unlock-load right after). Also points the
  /// live BLE link at the NEW account's own strap (drops the previous account's) so the strap follows the account when
  /// switching via sign-in — fixes "the strap stays on the old account / one strap feeds two accounts".
  private func makeLocalActive(_ localId: String) {
    let reg = WhoopBLE.loadRegistry()
    guard reg.activeID != localId, reg.accounts.contains(where: { $0.id == localId }) else { return }
    WhoopBLE.saveRegistry(AccountStore.setActive(reg, id: localId, now: Date().timeIntervalSince1970))
    reconnectStrap(WhoopBLE.loadRegistry().active?.strapID)   // resync preferred + drop/reconnect to the new account's strap
  }
  /// LOCK: signed out → flush the active account to disk FIRST (no data loss), then empty memory so every screen
  /// renders blank, and pause BLE. The files stay on disk; sign-in reloads them.
  public func lockData() {
    guard dataUnlocked else { return }
    persistCurrentAccount()                  // saveState() runs while still unlocked → durable before we clear
    dataUnlocked = false                     // gate closed: no further ingestion or file writes
    state = PersistedState()                 // hide all derived data (history / workouts / baselines)
    live = LiveState(); status = "signed out"
    dayHRLog = []; rhythmLog = []; dismissedNaps = []; afOutcome = nil; nightBuffer = []
    hrSeries = []; stressSeries = []; energySeries = []; tempSeries = []; spo2LiveSeries = []
    hrvTrend = []; recovery = nil; rhythm = nil
    if let c = central, let w = whoop { whoop = nil; c.cancelPeripheralConnection(w) }   // drop the strap link
    bumpConfig()
  }

  /// Drop the current BLE link and connect the given account's strap (or just disconnect when none is bound).
  private func reconnectStrap(_ strapID: String?) {
    if let s = strapID, !s.isEmpty { selectStrap(s) }
    else {
      preferredStrapID = nil; UserDefaults.standard.removeObject(forKey: "preferred_strap")
      if let c = central, let w = whoop { whoop = nil; live = LiveState(); status = "switching"; c.cancelPeripheralConnection(w) }
    }
  }

  /// Switch the active account: persist the current one, load the target's full state, reconnect its strap.
  public func switchAccount(_ id: String) {
    let reg = WhoopBLE.loadRegistry()
    guard reg.activeID != id, let target = reg.accounts.first(where: { $0.id == id }) else { return }
    persistCurrentAccount()
    WhoopBLE.saveRegistry(AccountStore.setActive(reg, id: id, now: Date().timeIntervalSince1970))
    loadActiveAccountIntoMemory()
    cancelRhythmCheck(); rhythm = nil          // a rhythm reading belongs to its strap — don't bleed across accounts
    reconnectStrap(target.strapID)
    bumpConfig()
  }


  /// Rename an account (UI — P5).
  public func renameAccount(_ id: String, to name: String) {
    let nm = name.trimmingCharacters(in: .whitespacesAndNewlines); guard !nm.isEmpty else { return }
    WhoopBLE.saveRegistry(AccountStore.rename(WhoopBLE.loadRegistry(), id: id, name: nm)); bumpConfig()
  }

  /// Delete an account and ALL its data on this phone (state + transient + theme + AI key + chat). Never deletes the
  /// last account. If the deleted account was active, the most-recently-active remaining account becomes active.
  public func deleteAccount(_ id: String) {
    let reg = WhoopBLE.loadRegistry()
    guard reg.accounts.count > 1, reg.accounts.contains(where: { $0.id == id }) else { return }
    let wasActive = (reg.activeID == id)
    let newReg = AccountStore.remove(reg, id: id)
    WhoopBLE.saveRegistry(newReg)
    WhoopBLE.purgeAccountFiles(id)
    if wasActive { loadActiveAccountIntoMemory(); reconnectStrap(newReg.active?.strapID) }
    bumpConfig()
  }

  /// 5.1.1(v) full local account deletion. If other accounts remain, removes this one (and activates another); if
  /// it is the only account, purges all its on-device data files and reloads an empty account (the app always keeps
  /// >= 1 account). The cloud/sign-in side is deleted by E2EEManager.deleteAccountEverywhere() alongside this.
  public func deleteCurrentAccountCompletely() {
    let reg = WhoopBLE.loadRegistry()
    guard let id = reg.activeID else { resetStoredHealthState(); return }
    if reg.accounts.count > 1 {
      deleteAccount(id)
    } else {
      WhoopBLE.purgeAccountFiles(id)
      loadActiveAccountIntoMemory()
      bumpConfig()
    }
  }
  /// "Sign in with another account" (Option 1: switch person = re-auth, not a silent tap-switch). Drops the app-login
  /// identity so the data gate LOCKS (data hidden, files stay on disk) and presents the sign-in sheet. Mirrors the
  /// persistence side of `E2EEManager.signOut` (the manager is per-view, none is alive here) — the fresh manager in
  /// the sign-in sheet re-reads the cleared state. The newly signed-in identity loads its OWN account via
  /// `beginUnlock` and NEVER lands on this account's data (P1's no-steal guarantee).
  public func signOutAndSwitch() {
    UserDefaults.standard.removeObject(forKey: "e2ee_identity")   // drop the identity (envelope/key/link kept → re-sign-in restores)
    syncDataGate()                                                // identity gone → lockData (persists current account first, then hides)
    AppRouter.shared.requestSignIn = true                         // present the sign-in sheet
  }

  /// Cloud-backup state of a local account for the Device card badge. The ACTIVE account's provider comes from the
  /// live persisted identity; OTHER accounts are "backed up" if linked to any identity, else an orphan to sign in.
  /// The Google/Apple email a local account is signed in with (local-only, for the Device card), or nil.
  public func accountEmail(_ localId: String?) -> String? {
    if let id = localId, let e = WhoopBLE.emailForLocalAccount(id) { return e }
    if localId == WhoopBLE.activeAccountID, let idA = WhoopBLE.persistedIdentityAccountId() { return WhoopBLE.emailForIdentity(idA) }
    return nil
  }
  public enum AccountBackupState: Equatable { case cloud(provider: String), deviceOnly, orphan }
  public func accountBackupState(_ localId: String?, active: Bool) -> AccountBackupState {
    if active, let prov = WhoopBLE.persistedIdentityProvider() {
      return prov == "device" ? .deviceOnly : .cloud(provider: prov)
    }
    if let id = localId, WhoopBLE.identityForLocalAccount(id) != nil { return .cloud(provider: "") }
    return .orphan
  }

  private static func purgeAccountFiles(_ id: String) {
    let fm = FileManager.default
    try? fm.removeItem(at: scopedStateURL(id))
    for n in ["active_workout", "dayhrlog", "liveday", "nightbuffer", "chatlog", "rhythmlog", "dismissednaps"] {
      try? fm.removeItem(at: docsDir.appendingPathComponent("\(n)_\(id).json"))
    }
    UserDefaults.standard.removeObject(forKey: "theme_accent_rgb_\(id)")
    Keychain.clearForAccount(id)
  }

  /// Account-aware strap tap (1 strap = 1 account): a strap already tied to an account SWITCHES to it (keeping its
  /// data); the active account's own strap just (re)connects; a brand-new strap on an account that ALREADY HAS DATA
  /// asks the user first (continue on this profile vs start a new account) instead of silently merging.
  /// Set while the onboarding sheet is open → a strap tap always BINDS to the just-signed-in account (never forks a
  /// second profile). Cleared when onboarding finishes. Fixes the sign-in-then-pair double-profile.
  @Published public var onboardingActive = false

  public func connectStrap(_ strapID: String) {
    let reg = WhoopBLE.loadRegistry()
    if onboardingActive {
      selectStrap(strapID); return            // onboarding: always bind the chosen strap to the account being set up (the pair list already hides straps owned by other accounts) → one profile, no stray decision prompt
    }
    if let acct = reg.accounts.first(where: { $0.strapID == strapID }) {
      if acct.id == reg.activeID { selectStrap(strapID) } else { switchAccount(acct.id) }
    } else if let active = reg.active, active.strapID == nil, !activeAccountHasData {
      selectStrap(strapID)               // first strap for an EMPTY unbound account (first run) → bind it here, no ask
    } else {
      let serial = knownStraps.first { $0.id == strapID }?.serial ?? ""
      presentStrapDecision(strapID, serial)   // unknown strap + this profile has data → ask, don't merge silently
    }
  }

  // MARK: - New-strap decision (don't silently merge a new strap's data into an existing profile)
  public struct PendingStrap: Equatable { public let strapID: String; public let serial: String; public let accountName: String }
  @Published public var pendingStrapDecision: PendingStrap? = nil
  /// True when the active account already holds data — so adopting a different strap would mix datasets.
  private var activeAccountHasData: Bool { !historyDays.isEmpty || !state.workouts.isEmpty }
  /// Surface the keep-profile-vs-new-account choice to the UI (RootView alert).
  private func presentStrapDecision(_ sid: String, _ serial: String) {
    let name = WhoopBLE.loadRegistry().active?.name ?? "your profile"
    let pending = PendingStrap(strapID: sid, serial: serial, accountName: name)
    DispatchQueue.main.async { if self.pendingStrapDecision == nil { self.pendingStrapDecision = pending } }
  }
  /// "Use it on this account" — bind the new strap to the active account (history continues here).
  public func resolveStrapKeepProfile() {
    guard let p = pendingStrapDecision else { return }
    pendingStrapDecision = nil
    selectStrap(p.strapID)
  }
  /// Dismiss without adopting — leave it for the strap picker later (stays disconnected).
  public func dismissStrapDecision() { pendingStrapDecision = nil }

  /// Whether to auto-connect a freshly-discovered WHOOP, ask first, or leave it for the picker. Prevents the
  /// "any WHOOP feeds the active account" silent merge when a new strap appears and this profile already has data.
  private enum AdoptDecision { case connect, ask, skip }
  private func adoptDecision(forStrap sid: String) -> AdoptDecision {
    let reg = WhoopBLE.loadRegistry()
    if let bound = reg.active?.strapID, !bound.isEmpty {                              // the ACTIVE account's own bound strap is authoritative — it wins over a stale global `preferredStrapID` left over from another account (else switching accounts via sign-in would keep the previous account's strap = "one strap, two accounts")
      return sid == bound ? .connect : .skip
    }
    if let p = preferredStrapID, !p.isEmpty { return sid == p ? .connect : .skip }   // no bound strap yet (onboarding) → use the just-picked preference
    if sid == reg.active?.strapID { return .connect }                                // (unreachable when bound is set; kept for clarity)
    return .skip                                                                     // Phase 1: any other / unknown strap NEVER auto-connects (no stray auto-adoption or auto-account when several straps are near) — the user must pick it explicitly in the strap picker / onboarding list
  }

  /// Watchdog (off the 3 s timer): the recurring failure is a wedged session — CoreBluetooth still reports
  /// "connected"/"discovering" but NO data flows (the stuck "reconnecting/discovering" with frozen counters).
  /// Keyed on time-since-last-data (HR OR custom, set in didUpdateValueFor), so it never bounces a healthy stream
  /// — only fires when genuinely nothing has arrived for a while.
  private func bleWatchdog() {
    guard let c = central, c.state == .poweredOn else { return }
    let now = Date().timeIntervalSince1970
    if lastProgressTS == 0 { lastProgressTS = now; return }
    let idle = now - lastProgressTS                                // seconds since any BLE data last arrived
    let stuck = status == "streaming" ? idle > 20 : idle > 12      // stalled stream vs stuck mid-handshake/reconnect
    guard stuck, now - lastRecoverTS > 10 else { return }          // throttle: ≥10 s between recovery attempts
    lastRecoverTS = now
    recoverBLE()
  }
  private func recoverBLE() {
    guard let c = central, c.state == .poweredOn else { return }
    if live.connected, let w = whoop {        // "connected" but data frozen → bounce the link; didDisconnect re-attaches
      status = "reconnecting"; c.cancelPeripheralConnection(w)
      bleRecoveryStreak += 1                   // count connected-but-no-data bounces (a bounce that works resets it on real data)
      if bleRecoveryStreak >= 4, !strapBondWarning {   // ~4 failed bounces (~40s+) → bond likely held by another phone
        DispatchQueue.main.async { self.strapBondWarning = true }
      }
    } else {
      attachStrap(c)                          // not connected → re-grab the OS link / pending connect / scan (out of range, not a bond issue)
    }
  }

#if os(iOS)
  /// iOS relaunched us (likely into the background after terminating us overnight) and is handing back the
  /// peripheral it kept on our behalf. Re-adopt ours + restore its delegate BEFORE state updates so the
  /// subsequent poweredOn → attachStrap reconnects + re-discovers, and per-minute sampling resumes hands-off.
  public func centralManager(_ c: CBCentralManager, willRestoreState dict: [String: Any]) {
    guard let restored = dict[CBCentralManagerRestoredStatePeripheralsKey] as? [CBPeripheral] else { return }
    if let w = restored.first(where: { ($0.name ?? "").uppercased().hasPrefix("WHOOP") }) {
      whoop = w; w.delegate = self
      live.connected = (w.state == .connected)
      status = "restored \(w.name ?? "WHOOP")"
    }
  }
#endif
  @Published public var bluetoothOff = false    // BT powered-off / unauthorized → drives the onboarding + Device "turn on Bluetooth" banner
  public func centralManagerDidUpdateState(_ c: CBCentralManager) {
    let off = (c.state == .poweredOff || c.state == .unauthorized)
    if off != bluetoothOff { DispatchQueue.main.async { self.bluetoothOff = off; self.bumpConfig() } }
    switch c.state {
    case .poweredOn: attachStrap(c)
    case .unauthorized: status = "bluetooth not authorized"
    case .poweredOff: status = "bluetooth off"
    default: status = "state \(c.state.rawValue)"
    }
  }
  public func centralManager(_ c: CBCentralManager, didDiscover p: CBPeripheral,
                             advertisementData: [String: Any], rssi: NSNumber) {
    let name = p.name ?? (advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? ""
    let advUUIDs = (advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID]) ?? []
    if discoveryMode { NSLog("[GM-scan] dev name=%@ rssi=%@ svc=%@", name.isEmpty ? "<nil>" : name, rssi, advUUIDs.map { $0.uuidString }.description) }
    // B10: identify a WHOOP strap by its advertised custom service (fd4b0001) too, not just the name — a strap
    // with no prior OS bond (fresh install / after Forget This Device) often advertises NO name at scan time,
    // which hid it from BOTH auto-connect and the picker.
    guard name.uppercased().hasPrefix("WHOOP") || advUUIDs.contains(CUSTOM_SVC) else { return }
    let serial = name.uppercased().hasPrefix("WHOOP ") ? String(name.dropFirst(6)) : name   // "WHOOP 5AG0296841" → "5AG0296841" (DIS 0x2A25 refines it)
    let display = name.isEmpty ? "WHOOP (\(p.identifier.uuidString.prefix(4)))" : name
    knownStraps = StrapRegistry.upsert(knownStraps, StrapInfo(id: p.identifier.uuidString, serial: serial,
                                       name: display, rssi: rssi.intValue, lastSeen: Date().timeIntervalSince1970))
    saveKnownStraps()
    if discoveryMode { return }                                // picker "Scan" → collect candidates, don't auto-connect
    guard matchesPreferred(p) else { return }                  // a non-preferred WHOOP is in range → leave it for the picker
    switch adoptDecision(forStrap: p.identifier.uuidString) {  // don't silently merge a new strap into a profile with data
    case .skip: return
    case .ask: c.stopScan(); presentStrapDecision(p.identifier.uuidString, serial); return
    case .connect: break
    }
    status = "connecting \(name)"; live.deviceName = name
    if live.serial.isEmpty { live.serial = serial }
    c.stopScan(); whoop = p; p.delegate = self; c.connect(p)
  }
  public func centralManager(_ c: CBCentralManager, didConnect p: CBPeripheral) {
    live.connected = true; status = "discovering"; lastProgressTS = Date().timeIntervalSince1970  // fresh handshake window
    p.discoverServices([CUSTOM_SVC, HR_SVC, BATT_SVC, DIS_SVC]); p.readRSSI()   // +device status card: battery / firmware / signal
  }
  public func centralManager(_ c: CBCentralManager, didDisconnectPeripheral p: CBPeripheral, error: Error?) {
    live.connected = false; lastProgressTS = Date().timeIntervalSince1970   // give the re-attach a fresh grace window
    writeChar = nil; alarmArmedUnix = 0     // the strap may have rebooted/lost its native alarm → force a re-arm on reconnect
    attachStrap(c)
  }
  public func centralManager(_ c: CBCentralManager, didFailToConnect p: CBPeripheral, error: Error?) {
    live.connected = false; lastProgressTS = Date().timeIntervalSince1970   // connect() failed (not just dropped) → retry
    writeChar = nil; alarmArmedUnix = 0
    attachStrap(c)
  }

  // MARK: peripheral
  public func peripheral(_ p: CBPeripheral, didDiscoverServices error: Error?) {
    for svc in p.services ?? [] { p.discoverCharacteristics(nil, for: svc) }
  }
  public func peripheral(_ p: CBPeripheral, didDiscoverCharacteristicsFor svc: CBService, error: Error?) {
    for ch in svc.characteristics ?? [] {
      if ch.uuid == CH_WRITE { writeChar = ch }
      if [CH_NOTIFY, CH_N3, CH_N4, CH_N7, HR_CHAR].contains(ch.uuid) {
        if ![CH_NOTIFY, CH_N3, CH_N4, CH_N7].contains(ch.uuid) || !notifyChars.contains(where: { $0.uuid == ch.uuid }) {
          notifyChars.append(ch)
        }
        p.setNotifyValue(true, for: ch)
      }
      if ch.uuid == BATT_CHAR { p.setNotifyValue(true, for: ch); p.readValue(for: ch) }   // device card: live battery %
      if ch.uuid == DIS_SERIAL || ch.uuid == DIS_FW || ch.uuid == DIS_MODEL || ch.uuid == DIS_HW { p.readValue(for: ch) }  // device card: serial/firmware/model/hwRev (read once)
    }
    if svc.uuid == CUSTOM_SVC {
      // strap is now ready for custom writes (writeChar set) → re-arm the native wrist alarm immediately. Fixes the
      // "alarm didn't buzz" case where the strap was disconnected when the alarm was set / reconnected overnight, so
      // the cmd66 SetAlarm had never reached the strap. alarmTick() no-ops if the alarm is off.
      DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in self?.enableStreams(); self?.alarmTick(); self?.bedtimeTick() }
    }
  }
  public func peripheral(_ p: CBPeripheral, didUpdateNotificationStateFor ch: CBCharacteristic, error: Error?) {
    if ch.isNotifying && error == nil && ch.uuid == CH_NOTIFY { status = "streaming" }
  }
  public func peripheral(_ p: CBPeripheral, didReadRSSI RSSI: NSNumber, error: Error?) {
    if error == nil { live.rssi = RSSI.intValue }              // device card: signal strength (dBm)
    DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in   // self-refresh while connected
      if self?.live.connected == true { self?.whoop?.readRSSI() }
    }
  }

  private enum BLEWriteIntent {
    case streamEnable
    case clockSync
    case tempSync
    case userBackfill
    case strapAlarm
    case haptic
    case deviceStatus
    case reboot
    case ecgProbe           // lab RE: blind-probe the MG ECG enable command (read-only intent)
  }

  private struct BLEWritePolicy {
    let name: String
    let labOnly: Bool
  }

  /// Fail-closed custom WHOOP write gate for FD4B0002. Observed official-app writes are evidence,
  /// not permission; add commands here only with a named intent and safety classification.
  private func bleWritePolicy(cmd: UInt8, intent: BLEWriteIntent) -> BLEWritePolicy? {
    switch (cmd, intent) {
    // Custom stream, clock, temp, history, alarm, and haptic writes stay lab-only until a
    // dedicated command-promotion review and current live-device authorization prove safety.
    case (3, .streamEnable): return BLEWritePolicy(name: "enable realtime stream", labOnly: true)
    case (106, .streamEnable): return BLEWritePolicy(name: "enable IMU stream", labOnly: true)
    case (107, .streamEnable): return BLEWritePolicy(name: "enable optical stream", labOnly: true)
    case (108, .streamEnable): return BLEWritePolicy(name: "enable telemetry stream", labOnly: true)
    case (153, .streamEnable): return BLEWritePolicy(name: "enable extended stream", labOnly: true)
    case (14, .streamEnable): return BLEWritePolicy(name: "enable firmware events", labOnly: true)
    case (10, .clockSync): return BLEWritePolicy(name: "set strap clock", labOnly: true)
    case (34, .tempSync): return BLEWritePolicy(name: "temp sync range request", labOnly: true)
    case (22, .tempSync): return BLEWritePolicy(name: "temp sync historical stream", labOnly: true)
    case (23, .tempSync): return BLEWritePolicy(name: "temp sync watermark ack", labOnly: true)
    case (20, .tempSync): return BLEWritePolicy(name: "temp sync abort", labOnly: true)
    case (98, .deviceStatus): return BLEWritePolicy(name: "request extended battery status", labOnly: true)
    // Flash backfill reads the user's OWN strap history and acks the watermark — a benign USER feature (recover data
    // logged while the phone was away). Promoted out of lab-only (s#7 p24) so "Sync from strap" works for everyone
    // without BLE Lab Mode, mirroring the alarm/haptic promotion below. Still gated behind explicit in-app consent.
    case (34, .userBackfill): return BLEWritePolicy(name: "flash backfill range request", labOnly: false)
    case (22, .userBackfill): return BLEWritePolicy(name: "flash backfill historical stream", labOnly: false)
    case (23, .userBackfill): return BLEWritePolicy(name: "flash backfill watermark ack", labOnly: false)
    case (20, .userBackfill): return BLEWritePolicy(name: "flash backfill abort", labOnly: false)
    // Smart Alarm + haptic are benign USER features (the strap just vibrates) — not RE-sensitive stream/flash writes.
    // Promoted out of lab-only (s#7 p14c) so the wrist alarm / Test buzz work for everyone without BLE Lab Mode.
    case (66, .strapAlarm): return BLEWritePolicy(name: "set strap alarm", labOnly: false)
    case (69, .strapAlarm): return BLEWritePolicy(name: "disable strap alarm", labOnly: false)
    case (19, .haptic): return BLEWritePolicy(name: "run haptic pattern", labOnly: false)
    case (29, .reboot): return BLEWritePolicy(name: "reboot strap", labOnly: true)
    // ECG RE probe — candidate enable/disable commands (MG only). Lab-only; conservative set, no destructive cmds.
    case (84, .ecgProbe): return BLEWritePolicy(name: "ecg probe: body/electrode status", labOnly: true)
    case (81, .ecgProbe): return BLEWritePolicy(name: "ecg probe: start raw data", labOnly: true)
    case (82, .ecgProbe): return BLEWritePolicy(name: "ecg probe: stop raw data", labOnly: true)
    case (131, .ecgProbe): return BLEWritePolicy(name: "ecg probe: research packet", labOnly: true)
    case (132, .ecgProbe): return BLEWritePolicy(name: "ecg probe: research packet 2", labOnly: true)
    case (124, .ecgProbe): return BLEWritePolicy(name: "ecg probe: labrador 124", labOnly: true)
    case (125, .ecgProbe): return BLEWritePolicy(name: "ecg probe: labrador 125", labOnly: true)
    case (139, .ecgProbe): return BLEWritePolicy(name: "ecg probe: labrador 139", labOnly: true)
    default: return nil
    }
  }

  private var bleLabMode: Bool {
    let env = ProcessInfo.processInfo.environment["WHOOP_BLE_LAB_MODE"]
    if env == "1" || env?.lowercased() == "true" { return true }
    return (UserDefaults.standard.object(forKey: "whoop_ble_lab_mode") as? Bool) ?? true   // default ON (writes go only to the user's OWN strap; user can turn off in Settings → Lab tools)
  }

  @discardableResult
  private func write(cmd: UInt8, data: [UInt8], intent: BLEWriteIntent) -> Bool {
    guard let policy = bleWritePolicy(cmd: cmd, intent: intent) else {
      status = "blocked unknown BLE cmd \(cmd)"
      return false
    }
    guard !policy.labOnly || bleLabMode else {
      status = "blocked lab-only BLE cmd \(cmd): \(policy.name)"
      return false
    }
    guard let ch = writeChar, let p = whoop else { return false }
    p.writeValue(Data(WhoopFrame.build(seq: seq, cmd: cmd, data: data)), for: ch, type: .withResponse)
    seq = seq &+ 1
    return true
  }
  private func enableStreams() {
    guard bleLabMode else {
      status = "BLE custom stream/temp writes locked by command safety matrix"
      return
    }
    write(cmd: 3, data: [1], intent: .streamEnable); write(cmd: 106, data: [1, 1], intent: .streamEnable)
    write(cmd: 107, data: [1, 1], intent: .streamEnable); write(cmd: 108, data: [1, 1], intent: .streamEnable); write(cmd: 153, data: [1, 1], intent: .streamEnable)
    write(cmd: 14, data: [1], intent: .streamEnable)              // enable firmware Event reporting (DoubleTap=14) — exact replica of the official app's ACKed init cmd (RE 2026-06-11)
    eventsArmAt = Date().timeIntervalSince1970 + 4              // ignore the connect-time buffered-event REPLAY burst (strap dumps stored events on connect)
    setClock()                                                  // U3.4 — keep strap RTC accurate (backfill ts)
    syncTemp()
    tempTimer?.invalidate()                                  // re-sync every 120s → live temp (gateway TEMP_SYNC_MS)
    tempTimer = Timer.scheduledTimer(withTimeInterval: 120, repeats: true) { [weak self] _ in self?.syncTemp() }
    // remote-trigger hooks (launch with `--environment AUTO_BACKFILL=1` / `AUTO_FINALIZE=1` to drive from the Mac)
    let env = ProcessInfo.processInfo.environment
    if env["AUTO_BACKFILL"] != nil {
      DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak self] in self?.runBackfill() }
    }
    if env["AUTO_FINALIZE"] != nil {
      DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak self] in self?.finalizeNight() }
    }
  }
  /// Temp handshake: get_data_range(34)→histHead; send_historical_data(22)→type47 (temp); ack head(23)→
  /// watermark advances (no growing re-stream); abort(20). Ported from gateway syncTemp().
  /// U3.4 — SetClock=10: sync the strap RTC (unix u32 LE) so flash-history timestamps stay accurate.
  private func setClock() {
    let t = UInt32(Date().timeIntervalSince1970)
    write(cmd: 10, data: [UInt8(t & 0xFF), UInt8((t >> 8) & 0xFF), UInt8((t >> 16) & 0xFF), UInt8((t >> 24) & 0xFF)], intent: .clockSync)
  }
  private func syncTemp() {
    guard whoop != nil, writeChar != nil else { return }
    histHead = nil
    write(cmd: 34, data: [], intent: .tempSync)                                    // → type36 → histHead
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) { [weak self] in self?.write(cmd: 22, data: [], intent: .tempSync) }
    DispatchQueue.main.asyncAfter(deadline: .now() + 3.4) { [weak self] in
      guard let self = self, let c = self.histHead else { return }
      let d: [UInt8] = [1, UInt8(c & 0xFF), UInt8((c >> 8) & 0xFF),
                        UInt8((c >> 16) & 0xFF), UInt8((c >> 24) & 0xFF), 0x11, 0, 0, 0]
      self.write(cmd: 23, data: d, intent: .tempSync)                              // ack head → advance watermark
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 3.8) { [weak self] in self?.write(cmd: 20, data: [], intent: .tempSync) }
  }

  public func peripheral(_ p: CBPeripheral, didUpdateValueFor ch: CBCharacteristic, error: Error?) {
    guard let d = ch.value else { return }
    // device status card — standard Battery (0x2A19) + Device Info (serial 0x2A25 / firmware 0x2A26). Not biometric → handle + return.
    if ch.uuid == BATT_CHAR { if let b = d.first { live.battery = Int(b) }; return }
    if ch.uuid == DIS_SERIAL { let s = String(decoding: d, as: UTF8.self).trimmingCharacters(in: .controlCharacters).trimmingCharacters(in: .whitespaces); if !s.isEmpty { live.serial = s }; return }
    if ch.uuid == DIS_FW { live.firmware = String(decoding: d, as: UTF8.self).trimmingCharacters(in: .controlCharacters).trimmingCharacters(in: .whitespaces); return }
    if ch.uuid == DIS_MODEL { live.modelNumber = String(decoding: d, as: UTF8.self).trimmingCharacters(in: .controlCharacters).trimmingCharacters(in: .whitespaces); return }
    if ch.uuid == DIS_HW { live.hardwareRev = String(decoding: d, as: UTF8.self).trimmingCharacters(in: .controlCharacters).trimmingCharacters(in: .whitespaces); return }
    guard dataUnlocked else { return }     // locked (signed out): pause ALL biometric ingestion — no processing, no file writes — until sign-in
    lastProgressTS = Date().timeIntervalSince1970               // liveness for the watchdog: ANY data (HR or custom)
    if bleRecoveryStreak != 0 || strapBondWarning {             // real data is flowing → bond is fine, clear the warning
      bleRecoveryStreak = 0
      if strapBondWarning { DispatchQueue.main.async { self.strapBondWarning = false } }
    }
    if !backfilling && lastProgressTS < backfillQuarantineUntil { return }
    if !backfilling { sampleMinute() }                          // OVERNIGHT: capture the per-minute night sample on ANY
                                                                // notification (standard HR OR custom tier) — the 3 s timer
                                                                // is suspended in the background, but BLE wakes still fire here
    if ch.uuid == HR_CHAR { onStandardHR([UInt8](d)); return }   // live tier
    live.notifCount += 1                                          // full tier (custom)
    for frame in acc.feed([UInt8](d)) {
      if frame.count >= 10 {
        let dom = "\(frame[8])/\(frame[9])/\(frame.count - 8)"   // packetType/k/payloadLen
        seenDomains.insert(dom)                                  // baseline source for the ECG probe
        if ecgProbeActive {                                      // P3: capture the ECG-probe census + raw frames
          ecgSeen[dom, default: 0] += 1
          let isNew = !ecgBaseline.contains(dom)
          if isNew && ecgRaw.count < 48 {                        // census: short prefix of every NEW domain
            ecgRaw.append(dom + ":" + frame.prefix(64).map { String(format: "%02x", $0) }.joined())
          }
          if (frame[9] == 16 || frame.count > 200) && ecgK16Raw.count < 8 {   // ECG candidate (k16 / big packet) → FULL hex, cumulative
            ecgK16Raw.append(dom + ":" + frame.map { String(format: "%02x", $0) }.joined())
          }
          if (frame[9] == 16 || frame.count > 200) && frame.count > 16 {   // live waveform: decode i16-BE (k16 ECG or any large raw stream → feedback)
            var s: [Double] = []; var i = 12
            while i + 1 < frame.count { s.append(Double(Int16(bitPattern: (UInt16(frame[i]) << 8) | UInt16(frame[i + 1])))); i += 2 }
            ecgLiveSamples.append(contentsOf: s)
            if ecgLiveSamples.count > 512 { ecgLiveSamples.removeFirst(ecgLiveSamples.count - 512) }
          }
          if isNew && !ecgProbeNewDomains.contains(dom) { ecgProbeNewDomains.append(dom); ecgDomainStep[dom] = ecgProbeStepIndex }
          if frame[8] == 48 && frame.count >= 11 && !ecgProbeEvents.contains(Int(frame[10])) { ecgProbeEvents.append(Int(frame[10])) }
        }
      }
      if backfilling && frame.count >= 10 {                      // RE: tally every flash record type
        let key = "\(frame[8])/\(frame[9])/\(frame.count - 8)"
        bfTypes[key, default: 0] += 1
      }
      // Firmware Event (pt=48): payload[2] = event number (RE-confirmed via HCI snoop; arrives on fd4b0004).
      // 7=ChargingOn, 8=ChargingOff (sets charge state — process always, incl. the connect-time replay so we know the
      // current state on connect), 14=DoubleTap (interval-timer knock — guarded inside onDoubleTap).
      if !backfilling && frame.count >= 11 && frame[8] == 48 {
        switch frame[10] {
        case 0x07: live.charging = true
        case 0x08: live.charging = false
        case 0x0e: onDoubleTap()
        default: break
        }
      }
      guard let rec = WhoopDecode.decode(frame) else { continue }
      switch rec {
      case .realtimeHR(let h): ingestHR(h, source: "k2_candidate_hr")
      case .k18(let t, let h, let r, let ts):
        if backfilling {                                        // I8: historical record → buffer, don't count as live
          backfillBuf.append(Backfill.HistRow(ts: Double(ts),
            hr: (40...200).contains(h) ? Double(h) : nil,
            temp: (candidateMetricPromotionEnabled && t > 20 && t < 45) ? t : nil,
            resp: (candidateMetricPromotionEnabled && r > 0) ? Double(r) : nil,
            hrSource: (40...200).contains(h) ? "k18_candidate_hr" : nil))
        } else {
          if candidateMetricPromotionEnabled && t > 20 && t < 45 { live.tempC = t }
          // K18 respiratory remains candidate-only; do not feed sleep/recovery/HealthKit as normal resp.
          ingestHR(h, source: "k18_candidate_hr")
          if frame.count >= 73 {                                // SpO₂ optical RED@payload61 / IR@63 (openwhoop)
            let red = Int(frame[69]) | (Int(frame[70]) << 8)
            let ir = Int(frame[71]) | (Int(frame[72]) << 8)
            if red > 50 && ir > 50 && red < 60000 && ir < 60000 { updateSpO2(red: red, ir: ir) }
          }
        }
      case .imu(_, let ax, let ay, let az, _, _):
        live.imuFrames += 1
        if backfilling { bfImu += 1 }                                                     // RE: motion history present?
        let b = WhoopDecode.imuBatch(frame)                                                // high-rate batch: peak across ~100 samples
        let mag = abs((ax * ax + ay * ay + az * az).squareRoot() - 1)                      // first-sample |accel|−1g (fallback)
        // Sleep staging reads minMotion (per-minute max). The IMU frame BATCHES ~100 samples but the
        // destructured ax/ay/az is only the FIRST — during a workout that single sample can land near 1g
        // and read "still", so actigraphy mislabels exercise as sleep. Use the true batch PEAK instead.
        minMotion = max(minMotion, max(mag, b.peak))
        if !backfilling {
          stepCounter.feed(mag); live.steps = stepCounter.steps                           // D6 pedometer
          accelSum += mag; accelCount += 1                                                 // Q6 branched-kcal accel mean
          motionG = 0.8 * motionG + 0.2 * max(mag, b.peak)                                 // Monitors: smoothed live motion (batch peak)
          motionGSlow = 0.95 * motionGSlow + 0.05 * max(mag, b.peak)                       // slower → stress Exercising gate
        }
      case .optical(let samples):
        live.opticalFrames += 1
        if backfilling { bfOptical += 1 }                       // RE: optical/PPG history present?
        if !backfilling {                                       // Q1 — feed the PPG-HRV fallback buffer
          for v in samples where v > 50000 && v < 2_000_000 { ppgBuf.append(Double(v)) }
          if ppgBuf.count > 750 { ppgBuf.removeFirst(ppgBuf.count - 750) }   // last 30s @25Hz
          maybeComputePPGHRV()
        }
      case .dataRange(let head, let wm): histHead = head; histWatermark = wm   // gap = flash backlog size
      case .other: break
      }
    }
  }

  /// Standard HR 0x2A37: flags + HR + optional energy + RR-intervals (1/1024 s). Feeds WhoopCore HRV live.
  // diagnostics for the standard-HR packet (so we can verify RR presence remotely)
  private(set) var dbgHex = "", dbgFlags = 0, dbgLen = 0
  private func onStandardHR(_ d: [UInt8]) {
    guard d.count >= 2 else { return }
    dbgHex = d.prefix(20).map { String(format: "%02x", $0) }.joined(); dbgFlags = Int(d[0]); dbgLen = d.count
    let flags = d[0], hr16 = (flags & 0x01) != 0
    let hr = hr16 ? (Int(d[1]) | (Int(d[2]) << 8)) : Int(d[1])
    ingestHR(hr, source: "standard_hr")
    var i = hr16 ? 3 : 2
    if (flags & 0x08) != 0 { i += 2 }            // energy-expended field present
    let before = rrBuf.count
    while i + 1 < d.count {
      let ms = Double(Int(d[i]) | (Int(d[i + 1]) << 8)) / 1024.0 * 1000.0
      if ms > 300 && ms < 2000 {
        rrBuf.append(ms)
        if rhythmCapturing { rhythmRR.append(ms) }                 // T1b rhythm-check window
      }
      i += 2
    }
    if rrBuf.count > before { lastRRClock = Date().timeIntervalSince1970 }   // fresh RR arrived
    if rhythmCapturing {
      rhythmBeats = rhythmRR.count
      if rhythmRR.count >= rhythmTargetBeats {                     // window full → finalize
        let res = RhythmCheck.analyze(rr: rhythmRR)
        rhythm = res
        rhythmCapturing = false
        recordRhythmCheck(res)                                     // on-demand checks (incl. noisy) go to history too
      }
    }
    if rrBuf.count > 120 { rrBuf.removeFirst(rrBuf.count - 120) }
    // Malik outlier rejection vs median (drops missed-beat doubles/halves) — fixes inflated RMSSD/SDNN
    let sorted = rrBuf.sorted()
    guard !sorted.isEmpty else { return }
    let med = sorted[sorted.count / 2]
    let clean = rrBuf.filter { abs($0 - med) <= 0.2 * med }
    if clean.count >= 3, let m = HRV.metrics(clean) {
      live.rmssd = m.rmssd; live.sdnn = m.sdnn; live.sd1 = m.sd1; live.sd2 = m.sd2
      live.hrvSource = "rr"
      live.hrvQuality = nil
      lastRMSSD = m.rmssd; lastRMSSDSource = "rr"; lastRMSSDQuality = nil; lastHRVClock = Date().timeIntervalSince1970   // RR wins; retained for the sleep buffer
      trendCount += 1
      hrvTrend.append(HRVPoint(id: trendCount, rmssd: m.rmssd))
      if hrvTrend.count > 120 { hrvTrend.removeFirst(hrvTrend.count - 120) }
    }
    if let si = HRV.baevskySI(clean) { live.stressSI = si }
    maybeRunRhythmScreen()                                  // P2 passive AFib screening (opt-in, still-gated)
  }

  /// SpO₂ relative trend (experimental, UNCALIBRATED) — ir/red ratio vs a slow baseline → a relative index
  /// (≈100 = your normal). NOT a clinical %; the absolute %-curve is cloud-only. Use a fingertip oximeter for real %.
  private func updateSpO2(red: Int, ir: Int) {
    let ratio = Double(ir) / Double(red)
    spo2Fast = spo2Fast.map { 0.9 * $0 + 0.1 * ratio } ?? ratio          // ~event-level
    spo2Slow = spo2Slow.map { 0.99 * $0 + 0.01 * ratio } ?? ratio        // ~nightly baseline
    if let f = spo2Fast, let s = spo2Slow, s > 0 {
      live.spo2 = (max(70, min(130, 100 * f / s)) * 10).rounded() / 10   // relative index, 100 = baseline
    }
  }

  /// Q1 — PPG-derived HRV as a fallback when broadcast RR is stale (>12s). Motion-gated (rest/sleep only).
  /// WHOOP derives all HRV from PPG; this makes our HRV broadcast-independent (works overnight without RR mode).
  private func maybeComputePPGHRV() {
    let now = Date().timeIntervalSince1970
    let rrStale = lastRRClock.map { now - $0 > 12 } ?? true
    guard rrStale else { return }                              // prefer real RR when it's fresh
    let r = PPGHRV.compute(ppgBuf, accelRms: motionG)
    guard let rmssd = r.rmssd else { return }                  // nil unless clean + low motion
    live.rmssd = rmssd; live.sdnn = nil; live.sd1 = nil; live.sd2 = nil
    live.hrvSource = "ppg"; live.hrvQuality = r.quality
    lastRMSSD = rmssd; lastRMSSDSource = "ppg"; lastRMSSDQuality = r.quality; lastHRVClock = now
  }
}

extension DailyRecord {
  /// Asleep hours (deep + REM + light minutes ÷ 60). A typed property instead of the inline optional sum, which
  /// Swift 6.1 (Xcode 16) times out type-checking inside closures.
  fileprivate var asleepHours: Double {
    let minutes: Int = (deep ?? 0) + (rem ?? 0) + (light ?? 0)
    return Double(minutes) / 60
  }
}
