import SwiftUI
import Charts
import PhotosUI
import WhoopCore
#if os(iOS)
import VisionKit
import UIKit
#endif

// Series helpers off the daily history (for sparklines + trend charts).
extension Array where Element == DailyRecord {
  func series(_ kp: KeyPath<DailyRecord, Double?>) -> [Double] { compactMap { $0[keyPath: kp] } }
  func series(_ kp: KeyPath<DailyRecord, Double>) -> [Double] { map { $0[keyPath: kp] } }
  var rmssd: [Double] { series(\.lnRMSSD).map { Foundation.exp($0) } }
}

// MARK: - Root (4-tab Liquid-Glass shell, SF Symbol icons)
/// Deep-link target for a tapped notification: which tab + which detail page to push.
public final class AppRouter: ObservableObject {
  public static let shared = AppRouter()
  @Published public var tab = 0            // 0 Today · 1 Monitor · 2 Vitals · 3 Trends · 4 Coach
  @Published public var openChat = false       // Coach tab → ChatView
  @Published public var openSleep = false      // Today tab → SleepDetailView
  @Published public var openRecovery = false   // Today tab → MetricDetailView(.recovery)
  @Published public var openActivity = false   // Today tab → ActivitiesListView
  @Published public var metric: MetricKind? = nil   // Vitals tab → MetricDetailView(metric)
  @Published public var openSettings = false   // global Settings sheet (sibling of the tabs, survives a theme re-render)
  @Published public var settingsScrollToAI = false   // when opening Settings from a locked AI button → auto-scroll to the API-key section
  @Published public var requestSignIn = false   // login gate: any data-locked feature taps this to present the sign-in sheet

  /// Open Settings and scroll straight to the AI provider / API-key section (used by every locked AI entry point).
  public func openSettingsToAI() { settingsScrollToAI = true; openSettings = true }

  /// Map a notification's `route` string to the tab + detail to open.
  public func handle(_ route: String) {
    openChat = false; openSleep = false; openRecovery = false; openActivity = false; metric = nil
    switch route {
    case "coach":    tab = 4; openChat = true
    case "sleep":    tab = 0; openSleep = true
    case "recovery": tab = 0; openRecovery = true
    case "activity": tab = 0; openActivity = true
    case "hrv":      tab = 2; metric = .hrv
    case "temp":     tab = 2; metric = .temp
    case "rhr":      tab = 2; metric = .rhr
    case "stress":   tab = 1
    case "trends":   tab = 3
    default:         tab = 0
    }
  }
}

public struct RootView: View {
  let ble: WhoopBLE                                  // plain `let`, NOT @ObservedObject: the per-packet `live` stream
  @State private var uiRefresh = 0                   // republishes ~12×/s and would rebuild the whole root tree (incl.
                                                     // the presented Settings sheet → flicker). Re-render is driven only
                                                     // by the rare publishers below; the tabs self-observe `ble` for live.
  @ObservedObject private var loc = Loc.shared       // language change → rebuild tree → every L(...) re-evaluates
  @ObservedObject private var router = AppRouter.shared
  @Environment(\.scenePhase) private var scenePhase
  @AppStorage("onboarding_done") private var onboardingDone = false
  @State private var showOnboarding = false
  @State private var onboardingStart = 0          // 0 = fresh install (welcome); 2 = new account just signed in (profile + strap only)
  @State private var showSignIn = false
  @State private var lockedBannerCollapsed = false
  public init(ble: WhoopBLE) { self.ble = ble }
  public var body: some View {
    Group {
      #if DEBUG
      if let d = ProcessInfo.processInfo.environment["DEMO"], !d.isEmpty {
        NavigationStack { demoScreen(d).brandCanvas() }
      } else { mainTabs }
      #else
      mainTabs
      #endif
    }
    .tint(Brand.accent)
    .preferredColorScheme(.dark)
    // Theme color: re-identify the whole tab tree so EVERY view (incl. pure leaf components that read the
    // global Brand.accent and would otherwise be skipped by SwiftUI's value-diffing) rebuilds with the new color.
    // The Settings sheet below is a sibling of the tabs, so it survives this rebuild and previews the change live.
    .id(ble.accent)
    // Present Settings from a host that observes ONLY the router, not `ble`. RootView re-renders on every BLE tick
    // (live stream) → presenting the sheet directly from here churned the sheet and RECREATED SettingsView, resetting
    // its ScrollView to the top mid-scroll. The host's body only re-renders when `openSettings` flips, so SettingsView
    // keeps a stable identity and its scroll offset survives.
    .background(SettingsSheetHost(ble: ble).equatable())
    #if os(iOS)
    .fullScreenCover(isPresented: $showOnboarding) {
      OnboardingView(ble: ble, startAt: onboardingStart) { onboardingDone = true; showOnboarding = false }
    }
    #endif
    // A new/unknown strap appeared while this profile already has data → ask instead of silently merging datasets.
    .alert(L("New strap detected"),
           isPresented: Binding(get: { ble.pendingStrapDecision != nil },
                                set: { if !$0 { ble.dismissStrapDecision() } })) {
      Button(L("Use on this account")) { ble.resolveStrapKeepProfile() }
      Button(L("Cancel"), role: .cancel) { ble.dismissStrapDecision() }
    } message: {
      if let p = ble.pendingStrapDecision {
        Text(String(format: L("“%@” isn't linked to %@. Use it on this account? (To set it up as a separate person, sign in with another account instead.)"),
                    p.serial.isEmpty ? L("This strap") : p.serial, p.accountName))
      }
    }
    // Login gate (P2): while locked, a persistent "Sign in to unlock" CTA above the (empty) screens. Collapsible
    // (to a small left pill) so it never covers the Settings gear; re-expands on each re-lock.
    .safeAreaInset(edge: .top) {
      // Host OBSERVES `ble` so it shows/hides itself on lock/unlock — RootView is a plain `let ble` whose
      // `safeAreaInset { if !ble.dataUnlocked }` would NOT re-evaluate on unlock (the stale "data is locked" banner).
      LockedBannerHost(ble: ble, collapsed: $lockedBannerCollapsed) { showSignIn = true }
    }
    .onChange(of: ble.dataUnlocked) { unlocked in if !unlocked { lockedBannerCollapsed = false } }
    .onChange(of: router.requestSignIn) { req in if req { showSignIn = true; router.requestSignIn = false } }   // any locked feature → sign-in
    .sheet(isPresented: $showSignIn) { SignInGateView(ble: ble) }
    // Connected but no data despite repeated retries → bond is likely held by another phone. Advise Forget This Device.
    .safeAreaInset(edge: .top) {
      if ble.strapBondWarning { BondWarningBanner(ble: ble) }
    }
    .animation(.easeInOut(duration: 0.3), value: ble.strapBondWarning)
    .onAppear {
      #if targetEnvironment(simulator)
      ble.loadMock()                       // sim has no Bluetooth → populate for previews
      #endif
      if !onboardingDone {                 // first-run only: TRUE fresh install (no strap, no history, no saved data on disk)
        // Check disk, not the in-memory (gated) history — an existing user is LOCKED so historyDays is empty, but
        // their data file exists; they must see the locked screens + sign-in CTA, not fresh-install onboarding.
        if ble.activeAccount?.strapID == nil && ble.historyDays.isEmpty && !WhoopBLE.hasStoredAccountData() { showOnboarding = true }
        else { onboardingDone = true }
      }
    }
    .onChange(of: scenePhase) { phase in
      if phase == .active { ble.finalizeOnForeground() }   // Fix 1: calm-wake → finalize last night on app open
      else if phase == .background { ble.writeICloudSnapshot() }   // push latest snapshot to iCloud for the PC assistant (no-op unless opted in; throttled)
    }
    // Re-render the root ONLY on these rare events (not the live stream): config (accent + lock/unlock bump configRev),
    // the strap-bond warning, and the new-strap prompt. Keeps RootView off the per-packet re-render path → no flicker.
    .onReceive(ble.$configRev) { _ in uiRefresh &+= 1 }
    .onReceive(ble.$strapBondWarning) { _ in uiRefresh &+= 1 }
    .onReceive(ble.$pendingStrapDecision) { _ in uiRefresh &+= 1 }
    .onReceive(ble.$dataUnlocked) { _ in uiRefresh &+= 1 }      // lock/unlock is rare (not per-packet) → safe to observe directly; fixes the stale "data is locked" banner after sign-in
    .onReceive(ble.$pendingNewAccountSetup) { pending in        // a NEW account was created for a fresh identity → set up its profile + own strap
      if pending { onboardingStart = 2; showOnboarding = true; ble.pendingNewAccountSetup = false }
    }
  }
  @ViewBuilder var mainTabs: some View {
    TabView(selection: $router.tab) {
      stack { TodayView(ble: ble) }.tabItem { Label(L("Today"), systemImage: Sym.today) }.tag(0)
      stack { MonitorsView(ble: ble) }.tabItem { Label(L("Monitor"), systemImage: "gauge.medium") }.tag(1)
      stack { VitalsView(ble: ble) }.tabItem { Label(L("Vitals"), systemImage: Sym.vitals) }.tag(2)
      stack { TrendsView(ble: ble) }.tabItem { Label(L("Trends"), systemImage: Sym.trends) }.tag(3)
      stack(settings: true) { CoachView(ble: ble) }.tabItem { Label(L("Coach"), systemImage: Sym.coach) }.tag(4)  // gear lives here only
    }
  }
  #if DEBUG
  @ViewBuilder func demoScreen(_ d: String) -> some View {
    switch d {
    case "monitor": MonitorsView(ble: ble)
    case "stress": StressMonitorView(ble: ble)
    case "energy": EnergyMonitorView(ble: ble)
    case "vitals": VitalsView(ble: ble)
    case "trends": TrendsView(ble: ble)
    case "coach": CoachView(ble: ble)
    case "metric": MetricDetailView(ble: ble, metric: .hrv)
    case "sleep": SleepDetailView(ble: ble)
    case "workout": WorkoutActiveView(ble: ble)
    case "activity": ActivitiesListView(ble: ble)
    case "settings": SettingsView(ble: ble)
    case "chat": ChatView(ble: ble)
    default: TodayView(ble: ble)
    }
  }
  #endif
  @ViewBuilder func stack<C: View>(settings: Bool = false, @ViewBuilder _ c: () -> C) -> some View {
    NavigationStack {
      c().brandCanvas()
        .toolbar {                                 // gear only where requested (Coach) — not on every tab
          if settings {
            ToolbarItem(placement: .primaryAction) {
              Button { AppRouter.shared.openSettings = true } label: { Image(systemName: Sym.settings) }
            }
          }
        }
    }
  }
}

/// Observes `ble` so the locked banner reliably appears/disappears on sign-in/out. (RootView holds `ble` as a plain
/// `let` to stay off the per-packet re-render path; without this wrapper the banner's `if !dataUnlocked` inside a
/// `.safeAreaInset` wouldn't re-evaluate on unlock → the banner stuck on screen after signing in.)
struct LockedBannerHost: View {
  @ObservedObject var ble: WhoopBLE
  @Binding var collapsed: Bool
  let onSignIn: () -> Void
  var body: some View {
    Group {
      if !ble.dataUnlocked { LockedBanner(collapsed: $collapsed, onSignIn: onSignIn) }
    }
    .animation(.easeInOut(duration: 0.3), value: ble.dataUnlocked)
  }
}

/// Login gate (P2): a persistent top CTA shown while the app is LOCKED (signed out). Screens still render — empty —
/// so the user can browse; this banner is the always-available "Sign in to unlock" affordance. Collapsible to a
/// small LEFT-aligned lock pill so it never covers the right-side Settings gear; tap the pill to expand it again.
struct LockedBanner: View {
  @ObservedObject private var loc = Loc.shared
  @Binding var collapsed: Bool
  let onSignIn: () -> Void
  private var spring: Animation { .spring(response: 0.32, dampingFraction: 0.86) }
  var body: some View {
    Group {
      if collapsed {
        HStack {
          Button { withAnimation(spring) { collapsed = false } } label: {
            HStack(spacing: 5) {
              Image(systemName: "lock.fill")
              Image(systemName: "chevron.right").font(.caption2.weight(.bold))
            }
            .font(.caption.weight(.semibold)).foregroundStyle(Brand.accent)
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(Brand.low, in: Capsule())
            .shadow(color: .black.opacity(0.25), radius: 6, y: 2)
          }.buttonStyle(.plain)
          Spacer(minLength: 0)
        }
        .padding(.horizontal, 12).padding(.top, 4)
      } else {
        HStack(spacing: 10) {
          Image(systemName: "lock.fill").foregroundStyle(Brand.accent)
          VStack(alignment: .leading, spacing: 2) {
            Text(L("Your data is locked")).font(.subheadline.weight(.semibold))
            Text(L("Sign in to unlock and record your health data.")).font(.caption).foregroundStyle(.secondary)
          }
          Spacer(minLength: 4)
          Button(action: onSignIn) {
            Text(L("Sign in")).font(.caption.weight(.bold)).padding(.horizontal, 14).padding(.vertical, 7)
              .background(Brand.accent, in: Capsule()).foregroundStyle(.black)
          }.buttonStyle(.plain)
          Button { withAnimation(spring) { collapsed = true } } label: {
            Image(systemName: "chevron.left").font(.subheadline.weight(.bold)).foregroundStyle(.secondary)
              .padding(.leading, 2)
          }.buttonStyle(.plain).accessibilityLabel(L("Collapse"))
        }
        .padding(12)
        .background(Brand.low, in: RoundedRectangle(cornerRadius: 14))
        .padding(.horizontal, 12).padding(.top, 4)
        .shadow(color: .black.opacity(0.25), radius: 8, y: 3)
      }
    }
  }
}

/// The first-sign-in adopt prompt (P3), as a reusable modifier so EVERY sign-in entry point (the gate sheet,
/// onboarding, and Settings) can resolve it — otherwise a sign-in that triggers the prompt from a view without the
/// alert would leave the app stuck locked with no way to answer. The host view must observe `ble`.
extension View {
  func adoptPromptAlert(_ ble: WhoopBLE) -> some View {
    alert(L("Use your data with this account?"),
          isPresented: Binding(get: { ble.pendingAdoptChoice != nil },
                               set: { if !$0 { ble.resolveAdopt(useExisting: true) } })) {
      Button(L("Use my data")) { ble.resolveAdopt(useExisting: true) }
      Button(L("Start fresh"), role: .destructive) { ble.resolveAdopt(useExisting: false) }
    } message: {
      if let p = ble.pendingAdoptChoice {
        Text(String(format: L("You already have health data on this device (%@). Use it with this account, or start fresh with an empty account?"), p.accountName))
      }
    }
  }
}

/// The sign-in sheet behind the login gate — Apple / Google / "this device only". Any successful sign-in persists
/// the identity, which unlocks `WhoopBLE.dataUnlocked` (via `onGateChange → syncDataGate`); we then dismiss.
/// "Browse without data" dismisses while staying locked. (Enrollment / cloud backup stays in Settings — that's L2.)
struct SignInGateView: View {
  @Environment(\.dismiss) private var dismiss
  @ObservedObject var ble: WhoopBLE
  @ObservedObject private var loc = Loc.shared
  @StateObject private var mgr: E2EEManager
  init(ble: WhoopBLE) {
    self.ble = ble
    _mgr = StateObject(wrappedValue: E2EEManager(snapshot: { [weak ble] in ble?.e2eeSnapshot() },
                                                 restore: { [weak ble] d in ble?.e2eeRestore(d) ?? false }))
  }
  var body: some View {
    NavigationStack {
      VStack(spacing: 16) {
        Image(systemName: "lock.shield.fill").font(.system(size: 54)).foregroundStyle(Brand.accent).padding(.top, 28)
        Text(L("Sign in to unlock your data")).font(.title2.bold()).multilineTextAlignment(.center)
        Text(L("Your health data is locked on this device. Sign in to unlock it — it stays encrypted so only you can read it. You can keep browsing without it for now."))
          .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center).padding(.horizontal)
        SignInButtonStack(mgr: mgr).padding(.top, 6)        // brand-compliant Apple (native) / Google (4-colour G) / device
        Text(L("\"This device only\" works fully offline — sign in with Apple or Google to also back up and sync."))
          .font(.caption2).foregroundStyle(.tertiary).multilineTextAlignment(.center).padding(.horizontal)
        if let err = mgr.lastError { Text(err).font(.caption).foregroundColor(Color.red).multilineTextAlignment(.center) }
        Divider().overlay(Brand.hairline).padding(.vertical, 6)
        Button { ble.enterDemoPreview() } label: {           // 2.1a: demo mode so a reviewer with no strap can explore every feature
          Label(L("Preview with sample data"), systemImage: "sparkles")
            .font(.subheadline.weight(.semibold)).frame(maxWidth: .infinity).padding(.vertical, 11)
            .background(Brand.accent.opacity(0.15), in: RoundedRectangle(cornerRadius: 12))
        }.buttonStyle(.plain).foregroundStyle(Brand.accent)
        Text(L("Explore every feature with example data — no device or account needed."))
          .font(.caption2).foregroundStyle(.tertiary).multilineTextAlignment(.center).padding(.horizontal)
        Spacer()
      }
      .padding()
      .brandCanvas()
      .toolbar { ToolbarItem(placement: .cancellationAction) {
        Button(L("Browse without data")) { dismiss() }
      } }
    }
    .tint(Brand.accent).preferredColorScheme(.dark)
    .onAppear { mgr.onGateChange = { [weak ble] in ble?.syncDataGate() } }
    .onChange(of: ble.dataUnlocked) { unlocked in if unlocked { dismiss() } }   // signed in → unlocked → close
    .adoptPromptAlert(ble)     // first sign-in with existing data → ask before adopting (P3)
  }
}

/// Top banner: strap connects but no data is flowing despite retries → its bond is probably held by another phone.
struct BondWarningBanner: View {
  @ObservedObject var ble: WhoopBLE
  @ObservedObject private var loc = Loc.shared
  var body: some View {
    HStack(alignment: .top, spacing: 10) {
      Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.white)
      VStack(alignment: .leading, spacing: 3) {
        Text(L("Strap connected but no data")).font(.subheadline.weight(.semibold)).foregroundStyle(.white)
        Text(L("This strap may still be paired to another phone. Open Settings → Bluetooth → tap the ⓘ next to your strap → Forget This Device, then reopen the app to reconnect."))
          .font(.caption).foregroundStyle(.white.opacity(0.92)).fixedSize(horizontal: false, vertical: true)
      }
      Spacer(minLength: 4)
      Button { ble.dismissBondWarning() } label: {
        Image(systemName: "xmark.circle.fill").font(.title3).foregroundStyle(.white.opacity(0.85))
      }.buttonStyle(.plain)
    }
    .padding(12)
    .background(Brand.low, in: RoundedRectangle(cornerRadius: 14))
    .padding(.horizontal, 12).padding(.top, 4)
    .shadow(color: .black.opacity(0.25), radius: 8, y: 3)
  }
}

/// First-run onboarding (shown once for a fresh install): welcome → name + profile → pair strap.
struct OnboardingView: View {
  @ObservedObject var ble: WhoopBLE
  @ObservedObject private var loc = Loc.shared
  @StateObject private var e2ee: E2EEManager
  let onDone: () -> Void
  private let minStep: Int          // lowest reachable step (a NEW account is already signed in → start at profile, no Back to welcome/sign-in)
  @State private var step: Int
  @State private var name = ""

  init(ble: WhoopBLE, startAt: Int = 0, onDone: @escaping () -> Void) {
    self.ble = ble
    self.onDone = onDone
    self.minStep = startAt
    _step = State(initialValue: startAt)
    _e2ee = StateObject(wrappedValue: E2EEManager(snapshot: { [weak ble] in ble?.e2eeSnapshot() },
                                                  restore: { [weak ble] d in ble?.e2eeRestore(d) ?? false }))
  }
  @State private var birthDate = Calendar.current.date(byAdding: .year, value: -25, to: Date()) ?? Date()
  @State private var male = true
  @State private var weight = 70.0
  @State private var height = 170.0
  @State private var showSkipStrapConfirm = false   // confirm before finishing onboarding with no strap (avoid mis-taps)

  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: 6) {
        ForEach(0..<4, id: \.self) { i in
          Capsule().fill(i == step ? Brand.accent : Brand.hairline).frame(width: i == step ? 20 : 7, height: 7)
        }
      }.padding(.top, 24)
      ScrollView { content.padding() }
      footer
    }
    .brandCanvas()
    .onAppear {
      ble.onboardingActive = true        // strap taps bind to the signed-in account (no double profile)
      let p = ble.profile
      birthDate = p.birthDate ?? (Calendar.current.date(byAdding: .year, value: -max(1, p.age), to: Date()) ?? Date())
      male = p.male; weight = p.weightKg; height = p.heightCm; name = ble.userName
      e2ee.onGateChange = { [weak ble] in ble?.syncDataGate() }   // onboarding sign-in unlocks the data gate
    }
    .onDisappear { ble.onboardingActive = false }
    .onChange(of: step) { s in
      // Entering the profile step: refresh the form from the now-unlocked ACTIVE account (sign-in/adopt may have
      // switched/loaded a different account since onAppear). Prevents both "form shows stale pre-sign-in defaults"
      // and the regression of saving those defaults over the account's real profile.
      if s == 2 {
        let p = ble.profile
        birthDate = p.birthDate ?? (Calendar.current.date(byAdding: .year, value: -max(1, p.age), to: Date()) ?? Date())
        male = p.male; weight = p.weightKg; height = p.heightCm
        if name.isEmpty { name = ble.userName }
      }
    }
    .sheet(isPresented: Binding(get: { e2ee.pendingRecoveryPhrase != nil }, set: { _ in })) {
      if let p = e2ee.pendingRecoveryPhrase { RecoveryPhraseSheetView(phrase: p) { e2ee.confirmRecoverySaved() } }
    }
    .adoptPromptAlert(ble)     // signing in during onboarding can trigger the adopt prompt too (P3)
    .confirmationDialog(L("Finish without pairing a strap?"), isPresented: $showSkipStrapConfirm, titleVisibility: .visible) {
      Button(L("Continue without a strap")) { onDone() }
      Button(L("Cancel"), role: .cancel) {}
    } message: {
      Text(L("You can pair your strap anytime later in Settings › Device (⋯ → Add strap). Until then, live heart rate and recovery won't be recorded."))
    }
  }

  @ViewBuilder private var content: some View {
    switch step {
    case 0: welcome
    case 1: signInStep        // sign-in FIRST (login gate) → unlocks data so the profile/pair steps persist
    case 2: profileStep
    default: pairStep
    }
  }

  private var welcome: some View {
    VStack(spacing: 18) {
      Image(systemName: "waveform.path.ecg").font(.system(size: 58)).foregroundStyle(Brand.accent).padding(.top, 36)
      Text(L("Welcome to GenieMax")).font(.largeTitle.bold()).multilineTextAlignment(.center)
      Text(L("Your private, on-device health companion. Let's set up your profile and connect your strap."))
        .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
    }.frame(maxWidth: .infinity)
  }

  private var profileStep: some View {
    VStack(alignment: .leading, spacing: 16) {
      Text(L("About you")).font(.title2.bold())
      Text(L("This personalizes your heart-rate zones, calories, and recovery norms.")).font(.caption).foregroundStyle(.secondary)
      field("Name") { TextField(L("Your name"), text: $name).textFieldStyle(.roundedBorder) }
      field("Sex") { Picker("", selection: $male) { Text(L("Male")).tag(true); Text(L("Female")).tag(false) }.pickerStyle(.segmented) }
      field("Date of birth (age \(Profile.years(from: birthDate, to: Date())))") {
        DatePicker("", selection: $birthDate, in: ...Date(), displayedComponents: .date).labelsHidden()
      }
      field("Weight (kg)") { TextField("kg", value: $weight, format: .number).textFieldStyle(.roundedBorder) }
      field("Height (cm)") { TextField("cm", value: $height, format: .number).textFieldStyle(.roundedBorder) }
    }
  }

  private var pairStep: some View {
    VStack(alignment: .leading, spacing: 14) {
      Text(L("Connect your strap")).font(.title2.bold())
      Text(L("Wear your strap, then scan and tap it to pair.")).font(.caption).foregroundStyle(.secondary)
      if ble.bluetoothOff {
        Button {
          #if os(iOS)
          if let u = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(u) }
          #endif
        } label: {
          Label(L("Bluetooth is off — tap to turn it on"), systemImage: "exclamationmark.triangle.fill")
            .font(.caption.weight(.semibold)).foregroundStyle(.white)
            .frame(maxWidth: .infinity, alignment: .leading).padding(10)
            .background(Brand.low, in: RoundedRectangle(cornerRadius: 10))
        }.buttonStyle(.plain)
      }
      Button { ble.scanForStraps() } label: {
        Label(L("Scan for straps"), systemImage: "dot.radiowaves.left.and.right")
          .font(.subheadline.weight(.semibold)).frame(maxWidth: .infinity).padding(.vertical, 12).glassCard(10)
      }.buttonStyle(.plain)
      if ble.knownStraps.isEmpty {
        EmptyHint(icon: "badge.plus.radiowaves.right", text: "No straps yet — tap Scan with a strap nearby.")
      } else {
        let activeID = ble.activeAccount?.id
        ForEach(ble.knownStraps) { s in
          let bound = ble.activeAccount?.strapID == s.id            // selected for THIS account (registry) — not just live-connected
          let connected = ble.connectedStrapID == s.id
          let inUse = ble.accounts.contains { $0.id != activeID && $0.strapID == s.id }   // owned by another account → can't pick (1 strap = 1 account)
          HStack(spacing: 12) {
            Image(systemName: bound ? "checkmark.circle.fill" : "circle").foregroundStyle(bound ? Brand.accent : Color.secondary)
            Text(s.serial.isEmpty ? s.name : s.serial).font(.callout).monospaced()
              .foregroundStyle(inUse ? Color.secondary : Color.primary)
            Spacer()
            if inUse { Text(L("In use")).font(.caption2).foregroundStyle(.tertiary) }
            else if connected { Text(L("Connected")).font(.caption.weight(.semibold)).foregroundStyle(Color.green) }
          }
          .contentShape(Rectangle()).onTapGesture { if !inUse { ble.connectStrap(s.id) } }   // bind to this account (selectStrap), connect best-effort
          .opacity(inUse ? 0.55 : 1)
          .padding(.vertical, 8).padding(.horizontal, 12).frame(maxWidth: .infinity, alignment: .leading).glassCard(12)
        }
      }
      Text(ble.activeAccount?.strapID == nil ? L("Pick your strap to finish setup (wear it now, or pair it later).") : L("Strap selected — you're all set."))
        .font(.caption2).foregroundStyle(ble.activeAccount?.strapID == nil ? Brand.low : .secondary)
    }
  }

  @ViewBuilder private func field<C: View>(_ label: String, @ViewBuilder _ c: () -> C) -> some View {
    VStack(alignment: .leading, spacing: 6) {
      Text(L(label).uppercased()).font(.caption2.weight(.semibold)).foregroundStyle(Brand.accent)
      c()
    }
  }

  private var signInStep: some View {
    VStack(alignment: .leading, spacing: 14) {
      Text(L("Sign in to unlock")).font(.title2.bold())
      Text(L("GenieMax keeps your health data locked until you sign in. Your data stays encrypted on this device — only you can read it. Sign in with Apple or Google to also back up and sync across devices."))
        .font(.caption).foregroundStyle(.secondary)
      if e2ee.identity != nil {
        Label(L("Signed in — your data is unlocked."), systemImage: "checkmark.shield.fill")
          .font(.subheadline.weight(.semibold)).foregroundStyle(Color.green)
      } else {
        SignInButtonStack(mgr: e2ee)        // brand-compliant Apple (native) / Google (4-colour G) / device
        Text(L("\"This device only\" unlocks your data offline (no backup). You can also tap Next to keep browsing locked and sign in later."))
          .font(.caption2).foregroundStyle(.tertiary)
      }
      if ble.pendingAdoptChoice != nil {
        Text(L("Choose whether to use the data already on this device or start fresh — then continue, so your profile saves to the right account."))
          .font(.caption2).foregroundStyle(Brand.accent)
      }
      if let err = e2ee.lastError { Text(err).font(.caption2).foregroundColor(Color.red) }
    }
    .onChange(of: e2ee.status) { s in
      if s == .signedIn { e2ee.enroll() }   // auto-enroll right after a real sign-in → presents the recovery phrase (L2 backup)
    }
  }

  private var footer: some View {
    HStack {
      if step > minStep { Button(L("Back")) { step -= 1 } }
      Spacer()
      Button(step < 3 ? L("Next") : (ble.activeAccount?.strapID == nil ? L("Skip for now") : L("Done"))) {
        if step == 2 { saveProfile() }       // profile is step 2 now (after sign-in) → saves while unlocked
        if step < 3 { step += 1 }
        else if ble.activeAccount?.strapID == nil { showSkipStrapConfirm = true }   // no strap → confirm "Skip for now"
        else { onDone() }
      }.fontWeight(.semibold).buttonStyle(.borderedProminent).tint(Brand.accent)
      // step 1: if signing in surfaced the adopt prompt, resolve it FIRST — it keeps the data gate LOCKED, and a
      // profile entered on step 2 while locked would be silently dropped by setProfile/saveState's `guard dataUnlocked`.
      // step 3 (pair strap) is OPTIONAL: a reviewer / new user with NO strap must be able to finish onboarding and
      // pair later (button reads "Skip for now"). Forcing a strap here blocked App Review (guideline 2.1 — reviewer
      // has no WHOOP strap → could never complete setup).
      .disabled(step == 1 && ble.pendingAdoptChoice != nil)
    }.padding()
  }

  private func saveProfile() {
    var p = ble.profile
    p.birthDate = birthDate; p.male = male; p.weightKg = weight; p.heightCm = height   // age auto-derives from DOB in setProfile
    ble.setProfile(p)
    let nm = name.trimmingCharacters(in: .whitespacesAndNewlines)
    if !nm.isEmpty { ble.setUserName(nm); if let id = ble.activeAccount?.id { ble.renameAccount(id, to: nm) } }
  }
}

// MARK: - ① TODAY
/// Drives `collapsed` exactly like the system large-title collapse: it is NOT scroll-linked — once the
/// scroll passes a threshold (~52pt, measured from UIKit), a one-shot animation runs to completion. The
/// hysteresis band (collapse >52 / expand <42) prevents flicker when held near the edge. (iOS 18+ contentOffset.)
// Measured off a real iOS 26 nav bar: the 0.51s opacity animation belongs to the bar's ScrollEdgeEffectView
// (the background blur material — what makes the area look "fluffy", and SwiftUI runs it for us), NOT the title
// text. The title content itself moves with the 0.25s shadow/position animation. So the TEXT fades quickly
// (~0.35s, between the 0.25 that read too fast and the 0.51 that read too slow); the soft dissolve comes from
// the blur + the bar material. Move keeps the measured soft curve at 0.25s.
private let kTitleFade = Animation.easeInOut(duration: 0.35)
private let kTitleMove = Animation.timingCurve(0.25, 0.10, 0.25, 1.00, duration: 0.25)
private struct TitleCollapse: ViewModifier {
  @Binding var collapsed: Bool
  @ViewBuilder func body(content: Content) -> some View {
    if #available(iOS 18.0, macOS 15.0, *) {
      content.onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.y + $0.contentInsets.top } action: { _, y in
        if !collapsed, y > 52 { collapsed = true }            // plain toggle — the .animation(_:value:) modifiers drive the timing
        else if collapsed, y < 42 { collapsed = false }
      }
    } else { content }
  }
}
struct TodayView: View {
  @ObservedObject var ble: WhoopBLE
  @ObservedObject private var loc = Loc.shared
  @ObservedObject private var router = AppRouter.shared
  @State private var titleCollapsed = false        // false = greeting shown / true = inline "Today" shown (threshold-triggered, animated)
  @State private var showAlarm = false             // Today toolbar alarm button → AlarmView sheet
  @State private var pendingDeleteWorkoutID: String?   // long-press delete on a home Activities row (confirm first)
  @ViewBuilder func chip<C: View>(_ m: MetricKind, @ViewBuilder _ content: () -> C) -> some View {
    NavigationLink { MetricDetailView(ble: ble, metric: m) } label: { content() }.buttonStyle(.plain)
  }
  func isToday(_ ts: Double) -> Bool { Calendar.current.isDateInToday(Date(timeIntervalSince1970: ts)) }
  /// Time-of-day greeting for the Today header, personalized with the user's name (e.g. "Good Morning, Tata!").
  private var greeting: String {
    let g: String
    switch Calendar.current.component(.hour, from: Date()) {
    case 5..<12:  g = L("Good Morning")
    case 12..<17: g = L("Good Afternoon")
    case 17..<21: g = L("Good Evening")
    default:      g = L("Good Night")
    }
    let name = ble.userName.trimmingCharacters(in: .whitespacesAndNewlines)
    return name.isEmpty ? "\(g)!" : "\(g), \(name)!"
  }
  /// Nav-bar device glyph — WHOOP-style: a watch/device icon + battery % (red when low, green ⚡ when charging).
  /// Locked (signed out) → a lock glyph instead, the persistent "data is locked" indicator.
  @ViewBuilder private var deviceGlyph: some View {
    if !ble.dataUnlocked {
      Image(systemName: "lock.fill").font(.caption.weight(.semibold)).foregroundStyle(Brand.accent)
    } else {
      let b = ble.live.battery
      HStack(spacing: 3) {
        Image(systemName: "applewatch")
        if ble.live.charging { Image(systemName: "bolt.fill").font(.caption2) }
        if b >= 0 { Text("\(b)%") }
      }
      .font(.caption.weight(.semibold))
      .foregroundStyle(ble.live.charging ? Color.green : (b >= 0 && b <= 25 ? Color.red : Color.secondary))
    }
  }
  var body: some View {
    let l = ble.live
    ScrollView {
      VStack(spacing: 16) {
        Text(greeting).font(.largeTitle.bold()).lineLimit(1).minimumScaleFactor(0.6)
          .frame(maxWidth: .infinity, alignment: .leading)
          .opacity(titleCollapsed ? 0 : 1)
          .blur(radius: titleCollapsed ? 8 : 0)              // dissolves through a gaussian blur (measured on the native large title), not a hard fade
          .animation(kTitleFade, value: titleCollapsed)      // 0.51s linear — the slow dissolve the eye tracks
        HStack { StatusPill(ble.status); Spacer() }
        AlertBannerView(alerts: l.alerts)
        HStack(spacing: 28) {
          NavigationLink { MetricDetailView(ble: ble, metric: .recovery) } label: {
            BrandRing(value: ble.recovery?.recovery, showValue: !ble.isLocked(.recovery))
              .overlay {
                if ble.isLocked(.recovery) {                       // lock sits inside the ring (skeleton UX) until calibrated
                  VStack(spacing: 2) {
                    Image(systemName: "lock.fill").font(.title3).foregroundStyle(.secondary)
                    Text(String(format: L("%d %@"), ble.lockRemaining(.recovery), L(ReadyMetric.recovery.unit.rawValue)))
                      .font(.caption2).foregroundStyle(.secondary)
                  }
                }
              }
          }.buttonStyle(.plain)
          NavigationLink { MetricDetailView(ble: ble, metric: .strain) } label: {
            BrandDial(value: ble.todayStrain > 0 ? ble.todayStrain : nil)
          }.buttonStyle(.plain)
        }.frame(maxWidth: .infinity).glassCard()
        if let t = l.strainTarget {                                // P2: recovery-based strain target
          Text(String(format: L("Strain %.1f / target %.0f"), ble.todayStrain, t)).font(.caption2).foregroundStyle(.secondary)
        }
        NavigationLink { MetricDetailView(ble: ble, metric: .readiness) } label: {
          InsightCard(icon: Sym.readiness,
            text: "Readiness \(l.readiness.map { "\(Int($0))" } ?? "--") — " +
                  (((l.readiness ?? 0) >= 60) ? "your body is ready for load." : "ease in today."))
        }.buttonStyle(.plain)
        VStack(alignment: .leading, spacing: 8) {
          SectionHeader(Sym.heart, "Vitals")
          ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
              chip(.hr) { MetricChip(icon: Sym.heart, label: "Heart Rate", value: l.hr.map { "\($0)" } ?? "--", baseline: 0) }
              chip(.hrv) { MetricChip(icon: Sym.hrv, label: "HRV", value: l.rmssd.map { String(format: "%.0f", $0) } ?? "--",
                         spark: ble.hrvTrend.map(\.rmssd), baseline: 1, sqi: 0.9) }
              chip(.rhr) { MetricChip(icon: Sym.rhr, label: "RHR", value: ble.historyDays.last?.rhr.map { String(format: "%.0f", $0) } ?? "--", baseline: -1) }
              chip(.temp) { MetricChip(icon: Sym.temp, label: "Skin Temp", value: l.tempC.map { String(format: "%.1f°", $0) } ?? "--", sqi: 0.8) }
              chip(.stress) { MetricChip(icon: Sym.stress, label: "Stress", value: String(format: "%.1f/3", l.stressLevel)) }
            }
          }
        }
        NavigationLink { DayLoadView(ble: ble) } label: {
          VStack(alignment: .leading, spacing: 10) {
            HStack { SectionHeader(Sym.strainIcon, "Today's Load"); Spacer()
              Image(systemName: Sym.chevron).font(.caption).foregroundStyle(.tertiary) }
            ZoneBarView(minutes: ble.todayZoneMinutes)
            HStack {
              Label("\(ble.todaySteps)", systemImage: Sym.steps); Spacer()
              Label(String(format: L("%.0f kcal total"), ble.burnedToday), systemImage: Sym.calories)
            }.font(.caption).foregroundStyle(.secondary)
            HStack(spacing: 4) {                                   // active/resting split right in the card
              Circle().fill(Brand.strain).frame(width: 6, height: 6)
              Text(String(format: L("Active %.0f"), ble.activeBurnToday))
              Circle().fill(Brand.accent).frame(width: 6, height: 6).padding(.leading, 6)
              Text(String(format: L("Resting %.0f"), max(0, ble.burnedToday - ble.activeBurnToday)))
            }.font(.caption2).foregroundStyle(.tertiary)
          }.frame(maxWidth: .infinity, alignment: .leading).glassCard()
        }.buttonStyle(.plain)
        NavigationLink { MetricDetailView(ble: ble, metric: .kcal) } label: {   // Calories + Move ring — one card, divided
          VStack(spacing: 14) {
            TodayCaloriesCard(ble: ble)
            Divider().overlay(Brand.hairline)
            TodayMoveCard(ble: ble)
          }.glassCard()
        }.buttonStyle(.plain)
        VStack(alignment: .leading, spacing: 10) {                 // Activities — between Calories and Sleep
          HStack { SectionHeader(Sym.workout, "Activities"); Spacer()
            NavigationLink { ActivitiesListView(ble: ble) } label: {
              Text(L("See all")).font(.caption).foregroundStyle(Brand.accent) } }
          let today = ble.workouts.filter { isToday($0.start) }
          if today.isEmpty {
            Text(L("No activity logged today.")).font(.caption).foregroundStyle(.secondary)
          } else {
            ForEach(today.reversed()) { w in
              NavigationLink { ActivityDetailView(ble: ble, w: w) } label: {
                HStack(spacing: 10) {
                  Image(systemName: Sym.workout).foregroundStyle(Brand.accent)
                  VStack(alignment: .leading, spacing: 1) {
                    Text(L(w.type)).font(.subheadline)
                    Text(clockTime(w.start)).font(.caption2).foregroundStyle(.tertiary)
                  }
                  Spacer()
                  Text(hms(w.durationSec)).font(.caption2).foregroundStyle(.secondary)
                  Text(String(format: "%.1f", w.strain)).font(.subheadline.weight(.semibold))
                  Image(systemName: Sym.chevron).font(.caption2).foregroundStyle(.tertiary)
                }
              }.buttonStyle(.plain)
              .contextMenu { Button(role: .destructive) { pendingDeleteWorkoutID = w.id } label: { Label(L("Delete"), systemImage: "trash") } }
            }
          }
          if ble.activeWorkout {                                   // a session is in progress → keep the user locked into it
            NavigationLink { WorkoutActiveView(ble: ble, type: ble.activeWorkoutType) } label: {
              HStack(spacing: 10) {
                Image(systemName: "record.circle").foregroundStyle(Brand.low)
                VStack(alignment: .leading, spacing: 2) {
                  Text(String(format: L("Recording: %@"), L(ble.activeWorkoutType))).font(.subheadline.weight(.semibold))
                  Text(hms(ble.workoutElapsed)).font(.caption2).monospacedDigit().foregroundStyle(.secondary)
                }
                Spacer()
                Text(L("Resume")).font(.subheadline.weight(.semibold)).foregroundStyle(Brand.accent)
                Image(systemName: Sym.chevron).font(.caption2).foregroundStyle(.tertiary)
              }.frame(maxWidth: .infinity).padding(.vertical, 10).padding(.horizontal, 12)
                .background(Brand.low.opacity(0.12), in: RoundedRectangle(cornerRadius: 14))
            }.buttonStyle(.plain)
          } else if ble.dataUnlocked {
            NavigationLink { ActivityPickerView(ble: ble) } label: {
              Label(L("Start Activity"), systemImage: "play.circle.fill").font(.headline)
                .frame(maxWidth: .infinity).padding(.vertical, 10)
                .background(Brand.accent.opacity(0.15), in: RoundedRectangle(cornerRadius: 14))
            }.buttonStyle(.plain)
          } else {                                                  // login gate: signed out → sign in to record
            Button { AppRouter.shared.requestSignIn = true } label: {
              Label(L("Sign in to start an activity"), systemImage: "lock.fill").font(.subheadline.weight(.semibold))
                .frame(maxWidth: .infinity).padding(.vertical, 10)
                .background(Brand.low.opacity(0.12), in: RoundedRectangle(cornerRadius: 14))
            }.buttonStyle(.plain).foregroundStyle(.secondary)
          }
        }.frame(maxWidth: .infinity, alignment: .leading).glassCard()
        .confirmationDialog(L("Delete workout?"),
                            isPresented: Binding(get: { pendingDeleteWorkoutID != nil },
                                                 set: { if !$0 { pendingDeleteWorkoutID = nil } }),
                            titleVisibility: .visible) {
          Button(L("Delete workout"), role: .destructive) {
            if let id = pendingDeleteWorkoutID { ble.deleteWorkout(id) }
            pendingDeleteWorkoutID = nil
          }
          Button(L("Cancel"), role: .cancel) { pendingDeleteWorkoutID = nil }
        } message: {
          Text(L("This removes it from activity history and trends."))
        }
        NavigationLink { SleepDetailView(ble: ble) } label: {
          TodaySleepCard(ble: ble)
        }.buttonStyle(.plain)
        if !ble.todayNaps.isEmpty {
          let naps = ble.todayNaps
          let totalMin = naps.reduce(0) { $0 + $1.durationMin }
          VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {                                    // header + summary (count + total when >1 nap)
              Image(systemName: Sym.sleep).font(.subheadline.weight(.semibold)).foregroundStyle(Brand.accent)
              Text(L("Naps")).font(.subheadline.weight(.semibold))
              Spacer()
              Text(naps.count > 1 ? String(format: L("%d naps · %d min total"), naps.count, totalMin)
                                  : String(format: L("%d min"), totalMin))
                .font(.caption2).foregroundStyle(.secondary)
            }
            ForEach(Array(naps.enumerated()), id: \.element.id) { idx, nap in
              NavigationLink { NapDetailView(ble: ble, nap: nap) } label: {
                HStack(spacing: 8) {
                  Image(systemName: "moon.zzz.fill").font(.caption).foregroundStyle(Brand.accent.opacity(nap.confidence == .low ? 0.4 : 0.85))
                  Text("\(clockMin(WhoopBLE.minuteOfDay(nap.start))) – \(clockMin(WhoopBLE.minuteOfDay(nap.end)))").font(.subheadline)
                  if nap.confidence == .low {
                    Text(L("Unconfirmed")).font(.system(size: 9, weight: .semibold)).foregroundStyle(Brand.mid)
                      .padding(.horizontal, 5).padding(.vertical, 1).background(Brand.mid.opacity(0.15), in: Capsule())
                  }
                  Spacer()
                  Text(String(format: L("%d min"), nap.durationMin)).font(.subheadline).foregroundStyle(.secondary)
                  Text("\(nap.avgHR) bpm").font(.caption).foregroundStyle(.tertiary)
                  Image(systemName: Sym.chevron).font(.caption2).foregroundStyle(.tertiary)
                }.contentShape(Rectangle())
              }.buttonStyle(.plain)
              if idx < naps.count - 1 { Divider().overlay(Brand.hairline) }   // separate each nap clearly
            }
          }.frame(maxWidth: .infinity, alignment: .leading).glassCard()
        }
      }.padding()
    }
    .modifier(TitleCollapse(collapsed: $titleCollapsed))        // threshold-triggered collapse, like the system large title
    .navigationTitle("")
    #if os(iOS)
    .navigationBarTitleDisplayMode(.inline)                       // inline so the title sits in the top bar (iOS-only modifier)
    #endif
    .toolbar {
      ToolbarItem(placement: .principal) {              // "Today" fades + rises 15pt into place at the threshold (measured from UIKit), reverses on expand
        Text(L("Today")).font(.headline)
          .opacity(titleCollapsed ? 1 : 0)
          .blur(radius: titleCollapsed ? 0 : 6)               // materialises out of a blur (the "fluffy/dissolve" look), not a hard pop
          .animation(kTitleFade, value: titleCollapsed)       // fade+blur: 0.51s linear (measured)
          .offset(y: titleCollapsed ? 0 : 15)
          .animation(kTitleMove, value: titleCollapsed)       // slide: 0.25s soft curve (measured) — keeps its own faster speed
      }
      ToolbarItem(placement: .primaryAction) {           // alarm + device glyph, split by a vertical divider
        HStack(spacing: 8) {
          Button { showAlarm = true } label: {           // quick-set the wrist + phone wake alarm
            Image(systemName: ble.alarmEnabled ? "alarm.fill" : "alarm")
              .font(.caption.weight(.semibold))
              .foregroundStyle(ble.alarmEnabled ? Brand.accent : Color.secondary)
              .padding(.leading, 16)                      // breathing room on the alarm's left ≈ the strap glyph's trailing inset
          }
          Divider().frame(height: 18)                     // separator between alarm and the strap glyph
          NavigationLink { DeviceView(ble: ble) } label: { deviceGlyph }   // WHOOP-style device/battery glyph → Device screen
        }
      }
    }
    .sheet(isPresented: $showAlarm) {
      NavigationStack {
        AlarmView(ble: ble)
          .toolbar { ToolbarItem(placement: .confirmationAction) { Button(L("Done")) { showAlarm = false } } }
      }
      .presentationDetents([.medium, .large])
    }
    .navigationDestination(isPresented: $router.openSleep) { SleepDetailView(ble: ble) }                      // notif deep-links
    .navigationDestination(isPresented: $router.openRecovery) { MetricDetailView(ble: ble, metric: .recovery) }
    .navigationDestination(isPresented: $router.openActivity) { ActivitiesListView(ble: ble) }
    .refreshable { ble.refreshLoadNow() }                        // pull-to-refresh
    .onAppear { ble.refreshLoadNow() }                           // auto-refresh when the tab appears
  }
}

// MARK: - Today's Load (dedicated) — today's breakdown: zones, intensity minutes, training effect, trend
struct DayLoadView: View {
  @ObservedObject var ble: WhoopBLE
  @ObservedObject private var loc = Loc.shared
  var body: some View {
    let l = ble.live
    let z = ble.todayZoneMinutes
    let moderate = z.count > 2 ? z[1] + z[2] : 0
    let vigorous = z.count > 4 ? z[3] + z[4] : 0
    let intMin = moderate + vigorous * 2
    let rec = ble.recovery?.recovery ?? ble.historyDays.last?.recovery ?? 50
    let strainSeries = ble.historyDays.series(\.dayStrain)
    ScrollView {
      VStack(spacing: 16) {
        VStack(spacing: 4) {
          BrandDial(value: ble.todayStrain > 0 ? ble.todayStrain : nil)
          Text(L("Today's Load")).font(.subheadline).foregroundStyle(.secondary)
        }.frame(maxWidth: .infinity).glassCard()
        .overlay(alignment: .topTrailing) { InfoButton(key: "strain").padding(14) }
        if let t = l.strainTarget {                                // P2: recovery-based target
          Text(String(format: L("Recovery-based strain target: %.0f / 21"), t))
            .font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
        }
        SummaryCardView(ble: ble, key: "strain")
        VStack(alignment: .leading, spacing: 10) {
          SectionHeader(Sym.strainIcon, "Time in Zones"); ZoneBarView(minutes: z)
        }.frame(maxWidth: .infinity, alignment: .leading).glassCard()
        VStack(alignment: .leading, spacing: 6) {
          SectionHeader(Sym.bolt, "Intensity minutes")
          HStack(alignment: .firstTextBaseline, spacing: 4) {
            Text(String(format: "%.0f", intMin)).font(.title2.weight(.bold)); Text(L("pts")).foregroundStyle(.secondary)
            Spacer(); Text(String(format: L("moderate %.0f + vigorous %.0f×2"), moderate, vigorous)).font(.caption).foregroundStyle(.secondary)
          }
          Text(L("WHO target ≈150 moderate-min/week; vigorous counts double (Garmin-style).")).font(.caption2).foregroundStyle(.tertiary)
        }.frame(maxWidth: .infinity, alignment: .leading).glassCard()
        StatRow(stats: [("Steps", "\(ble.todaySteps)"), ("Calories", String(format: "%.0f", ble.burnedToday)),
                        ("Strain", String(format: "%.1f", ble.todayStrain))]).glassCard()
        VStack(alignment: .leading, spacing: 6) {
          SectionHeader(Sym.strainIcon, "Training Effect")
          HStack {
            Text(L(Physiology.trainingEffect(strain: ble.todayStrain))).font(.title3.weight(.bold)).foregroundStyle(Brand.strain)
            Spacer(); Text(String(format: L("Recovery time ~%.0f h"), Physiology.recoveryHours(strain: ble.todayStrain, recovery: rec)))
              .font(.caption).foregroundStyle(.secondary)
          }
          Text(L("Estimated training effect and time to bounce back from today's load (Firstbeat-style)."))
            .font(.caption2).foregroundStyle(.secondary)
        }.frame(maxWidth: .infinity, alignment: .leading).glassCard()
        if strainSeries.count > 1 {
          ChartCoachCard(icon: Sym.strainIcon, title: "Daily strain", prompt: L("How's my training load trending — am I overreaching or can I push harder?")) {
            DailyBars(points: strainSeries, tint: Brand.strain)
          }
        }
        if strainSeries.count >= 4 {
          ChartReadingView(series: strainSeries, higherBetter: nil, metricKey: "strain", unit: .day,
                           onRefresh: { ble.refreshMetrics() })
        }
        NavigationLink { ActivitiesListView(ble: ble) } label: {
          HStack { Label(L("Activities"), systemImage: Sym.workout); Spacer(); Image(systemName: Sym.chevron).foregroundStyle(.tertiary) }.glassCard(18)
        }.buttonStyle(.plain)
        GuideCard(key: "strain")
      }.padding()
    }.navigationTitle(L("Today's Load")).brandCanvas()
    .refreshable { ble.refreshLoadNow() }                              // pull down to pull the latest
    .onAppear { ble.refreshLoadNow() }                                 // opening the page always shows post-workout data
    .toolbar {
      ToolbarItem(placement: .primaryAction) {
        Button { ble.refreshLoadNow() } label: { Label(L("Refresh"), systemImage: "arrow.clockwise") }
      }
    }
  }
}

// MARK: - ② VITALS
struct VitalsView: View {
  @ObservedObject var ble: WhoopBLE
  @ObservedObject private var loc = Loc.shared
  @ObservedObject private var router = AppRouter.shared
  var body: some View {
    let l = ble.live; let h = ble.historyDays
    ScrollView {
      VStack(spacing: 16) {
        // Cross-metric coach entry — promoted to a prominent accent HERO card at the TOP (was a flat glass
        // button at the bottom that was easy to miss).
        Button {
          if !ble.dataUnlocked { AppRouter.shared.requestSignIn = true }      // login gate → sign-in
          else if ble.hasAPIKey {
            ChatStore.shared.seed(L("Look at my vitals together — HRV, RHR, recovery, temperature, respiration — any red flags or anything I should act on today?"))
            AppRouter.shared.tab = 4
            DispatchQueue.main.async { AppRouter.shared.openChat = true }
          } else { AppRouter.shared.openSettingsToAI() }      // AI not set up → Settings (API-key section)
        } label: {
          HStack(spacing: 12) {
            Image(systemName: Sym.coach).font(.title3.weight(.semibold)).foregroundStyle(Brand.accent)
              .frame(width: 40, height: 40)
              .background(Brand.accent.opacity(0.20), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
              Text(L("Ask the coach about my vitals")).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
              Text(!ble.dataUnlocked ? L("Sign in to unlock") : (ble.hasAPIKey ? L("HRV · RHR · recovery · temp") : L("Tap to set up the AI coach"))).font(.caption2).foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            Image(systemName: ble.dataUnlocked && ble.hasAPIKey ? "chevron.right" : "lock.fill").font(.caption.weight(.semibold)).foregroundStyle(Brand.accent)
          }
          .padding(14).frame(maxWidth: .infinity)
          .background(Brand.accent.opacity(0.14), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
          .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Brand.accent.opacity(0.30), lineWidth: 1))
        }.buttonStyle(.plain)
        group(Sym.heart, "Heart") {
          row(Sym.heart, "Heart Rate", l.hr.map { "\($0) bpm" } ?? "--", metric: .hr)
          row(Sym.rhr, "Resting HR", h.last?.rhr.map { String(format: "%.0f bpm", $0) } ?? (ble.isLocked(.rhrBaseline) ? lockVal(.rhrBaseline) : "--"), spark: h.series(\.rhr), metric: .rhr)
          row(Sym.hrv, "HRV (RMSSD)", l.rmssd.map { String(format: "%.0f ms", $0) } ?? "--", spark: ble.hrvTrend.map(\.rmssd), sqi: 0.9, metric: .hrv)
          row(Sym.hrv, "SDNN", l.sdnn.map { String(format: "%.0f ms", $0) } ?? "--", metric: .sdnn)
          row(Sym.stress, "Stress", String(format: "%.1f/3", l.stressLevel), metric: .stress)
        }
        group(Sym.resp, "Respiratory & Temp") {
          row(Sym.resp, "Respiratory", h.last?.resp.map { String(format: "%.1f rpm", $0) } ?? (ble.isLocked(.respBaseline) ? lockVal(.respBaseline) : "--"), sqi: 0.7, metric: .resp)
          row(Sym.temp, "Skin Temp", l.tempC.map { String(format: "%.2f °C", $0) } ?? "--", spark: ble.tempSeries, sqi: 0.8, metric: .temp)
        }
        group(Sym.fitness, "Fitness") {
          row(Sym.vo2, "VO₂max", l.vo2max.map { String(format: "%.1f", $0) } ?? (ble.isLocked(.vo2max) ? lockVal(.vo2max) : "--"), metric: .vo2)
          row(Sym.fitness, "Fitness (CTL)", l.ctl.map { String(format: "%.1f", $0) } ?? (ble.isLocked(.ctl) ? lockVal(.ctl) : "--"), metric: .ctl)
          row(Sym.fitness, "Fatigue (ATL)", l.atl.map { String(format: "%.1f", $0) } ?? (ble.isLocked(.atl) ? lockVal(.atl) : "--"), metric: .atl)
          row(Sym.fitness, "Form (TSB)", l.tsb.map { String(format: "%+.1f", $0) } ?? (ble.isLocked(.tsb) ? lockVal(.tsb) : "--"), metric: .tsb)
        }
        group(Sym.strainIcon, "Activity") {
          row(Sym.strainIcon, "Day Strain", String(format: "%.1f", ble.todayStrain), metric: .strain)
          row(Sym.steps, "Steps", "\(ble.todaySteps)", metric: .steps)
          row(Sym.calories, "Calories", String(format: "%.0f kcal", ble.burnedToday), metric: .kcal)
        }
        group(Sym.heart, "Body") {                                   // basic anthropometrics
          let w = h.compactMap { $0.weight }.last
          let hm = ble.profile.heightCm / 100                       // use the profile's real height, not a hardcoded 1.83 m
          row(Sym.heart, "Weight", w.map { String(format: "%.1f kg", $0) } ?? "--", metric: .weight)
          row(Sym.heart, "BMI", w.map { hm > 0 ? String(format: "%.1f", $0 / (hm * hm)) : "--" } ?? "--", metric: .weight)
        }
        BodyCompositionCard(ble: ble)                                // dedicated detailed-body-measurement card
        group(Sym.spo2, "Oxygen") {
          row(Sym.spo2, "SpO₂ trend (rel)", l.spo2.map { String(format: "%.0f", $0) } ?? "experimental", spark: ble.spo2LiveSeries, sqi: 0.4, metric: .spo2)
          Text(L(l.spo2 == nil && !ble.bleLabModeEnabled
                 ? "Needs the optical stream — turn on \"Enable live-device writes\" in Settings → Lab tools, then wear the strap. Relative index, not a clinical %."
                 : "Relative index (100 = your baseline) — not a clinical %. Use a fingertip oximeter for true SpO₂."))
            .font(.caption2).foregroundStyle(.tertiary).padding(.horizontal, 14).padding(.bottom, 6)
        }
      }.padding()
    }.navigationTitle(L("Vitals"))
    .navigationDestination(isPresented: Binding(get: { router.metric != nil },                              // notif → metric detail
      set: { if !$0 { router.metric = nil } })) { MetricDetailView(ble: ble, metric: router.metric ?? .hrv) }
    .refreshable { ble.refreshLoadNow() }                        // pull-to-refresh
    .onAppear { ble.refreshLoadNow() }                           // auto-refresh when the tab appears
  }
  /// "🔒 N nights/days/activities" — shown in a row's value slot when the metric hasn't accrued enough history yet.
  /// The leading "🔒 " is a sentinel: `MetricRow.lockAwareValue` swaps it for a real SF Symbol lock icon.
  func lockVal(_ m: ReadyMetric) -> String { "🔒 " + String(ble.lockRemaining(m)) + " " + L(m.unit.rawValue) }
  @ViewBuilder func group<C: View>(_ icon: String, _ title: String, @ViewBuilder _ rows: () -> C) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      SectionHeader(icon, title)
      VStack(spacing: 0) { rows() }.glassCard(18, padding: 4)
    }
  }
  @ViewBuilder func row(_ icon: String, _ label: String, _ value: String, spark: [Double]? = nil, sqi: Double? = nil, metric: MetricKind) -> some View {
    NavigationLink { MetricDetailView(ble: ble, metric: metric) } label: {
      MetricRow(icon: icon, label: label, value: value, spark: spark, sqi: sqi)
    }.buttonStyle(.plain)
  }
}

// MARK: - Body Composition (InBody photo → AI extract → cards + trends + scan log)

/// Health-marker gauges present in a scan (BMI · body-fat% · visceral · phase angle · ECW/TBW · score · metabolic age).
/// Free function so both the main screen and the per-scan detail sheet can build them.
func bodyCompGauges(_ s: BodyScan, age: Double, male: Bool) -> [(String, String, BodyComposition.Gauge)] {
  var g: [(String, String, BodyComposition.Gauge)] = []
  if let bmi = s.bmi {
    g.append(("BMI", String(format: "%.1f", bmi),
              BodyComposition.Gauge(value: bmi, axisMin: 15, axisMax: 35, goodLo: 18.5, goodHi: 25, lowerIsBetter: false, directional: false)))
  }
  if let bf = s.bodyFatPct {
    let fn = HealthRef.bodyFatNorms(age: age, male: male)
    g.append(("Body fat %", String(format: "%.1f%%", bf),
              BodyComposition.Gauge(value: bf, axisMin: 5, axisMax: max(40, fn.upperBound + 8), goodLo: fn.lowerBound, goodHi: fn.upperBound, lowerIsBetter: true)))
  }
  if let v = s.visceralFat {
    let isArea = v > 30
    g.append((isArea ? "Visceral fat (cm²)" : "Visceral fat level", String(format: "%.0f", v), BodyComposition.visceralGauge(v, isArea: isArea)))
  }
  if let p = s.phaseAngle { g.append(("Phase angle (°)", String(format: "%.1f", p), BodyComposition.phaseAngleGauge(p))) }
  if let e = s.ecwTbw { g.append(("ECW/TBW", String(format: "%.3f", e), BodyComposition.ecwTbwGauge(e))) }
  if let ma = s.metabolicAge { g.append(("Metabolic age", String(format: "%.0f", ma), BodyComposition.metabolicAgeGauge(ma, actualAge: age))) }
  return g
}

/// Vitals → a dedicated Body Composition card. Surfaces the essentials of a detailed body-measurement scan
/// (body fat %, skeletal muscle, visceral fat, InBody score + muscle-fat shape) so it reads clearly as
/// "detailed body measurement", and taps through to the full BodyCompositionView.
///
/// Research — what a body-composition summary should show (InBody / Withings / RENPHO / Garmin Index / Oura):
///  • Body Fat % (PBF) — the headline metric, judged against an age/sex-specific healthy range.
///  • Skeletal Muscle Mass (SMM) / lean mass — the muscle side of the fat↔muscle pair.
///  • Visceral fat (area cm² / level) — the strongest metabolic-risk signal (InBody: area <100 / level <10).
///  • Overall score (InBody 0–100) and the C/I/D muscle-fat shape — at-a-glance physique quality.
///  • Weight + BMI for context, and change since the last scan (trend). (Deeper: body water/ECW-TBW,
///    phase angle, segmental, BMR, metabolic age — shown on the full screen.)
struct BodyCompositionCard: View {
  @ObservedObject var ble: WhoopBLE
  @ObservedObject private var loc = Loc.shared

  var body: some View {
    NavigationLink { BodyCompositionView(ble: ble) } label: { card }.buttonStyle(.plain)
  }
  @ViewBuilder private var card: some View {
    VStack(alignment: .leading, spacing: 12) {
      header
      if let s = ble.latestBodyScan { scanSummary(s) }
      else if let bf = ble.profile.bodyFatPct, bf > 3 { profileFallback(bf) }
      else { emptyState }
    }.frame(maxWidth: .infinity, alignment: .leading).glassCard()
  }
  private var header: some View {
    HStack(spacing: 10) {
      Image(systemName: "figure.arms.open").font(.subheadline.weight(.semibold)).foregroundStyle(Brand.accent)
      VStack(alignment: .leading, spacing: 1) {
        Text(L("Body Composition")).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
        Text(L("Detailed body measurement")).font(.caption2).foregroundStyle(.tertiary)
      }
      Spacer()
      Image(systemName: Sym.chevron).font(.caption).foregroundStyle(.tertiary)
    }
  }
  // MARK: tiles + color helpers
  @ViewBuilder private func tile(_ label: String, _ value: String, _ color: Color) -> some View {
    VStack(spacing: 3) {
      Text(value).font(.system(.callout, design: .rounded).weight(.bold)).monospacedDigit().foregroundStyle(color)
      Text(L(label)).font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1)
    }.frame(maxWidth: .infinity).padding(.vertical, 10)
      .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 12))
  }
  private var age: Double { Double(ble.profile.age) }
  private func bfColor(_ bf: Double) -> Color {
    let n = HealthRef.bodyFatNorms(age: age, male: ble.profile.male)
    return n.contains(bf) ? Brand.high : (bf < n.lowerBound ? Brand.mid : Brand.low)
  }
  private func visceral(_ v: Double) -> (text: String, color: Color) {
    let g = BodyComposition.visceralGauge(v, isArea: v > 30)
    let c = g.isHealthy ? Brand.high : (g.band == .above ? Brand.low : Brand.mid)
    return (v > 30 ? String(format: "%.0f cm²", v) : String(format: "%.0f", v), c)
  }
  private func scoreColor(_ s: Double) -> Color {
    let g = BodyComposition.scoreGauge(s); return g.isHealthy ? Brand.high : (s >= 70 ? Brand.mid : Brand.low)
  }
  private func shapeColor(_ sh: BodyComposition.BodyShape) -> Color {
    switch sh { case .d: return Brand.high; case .i: return Brand.accent; case .c: return Brand.mid }
  }
  // MARK: states
  @ViewBuilder private func scanSummary(_ s: BodyScan) -> some View {
    let heightM = ble.profile.heightCm / 100
    let norms = HealthRef.bodyNormals(heightM: heightM, age: age, male: ble.profile.male)
    let smm = s.smmKg ?? s.leanKg.map { $0 * 0.54 }
    HStack(spacing: 8) {
      if let bf = s.bodyFatPct { tile("Body fat", String(format: "%.1f%%", bf), bfColor(bf)) }
      if let smm = smm { tile("Muscle", String(format: "%.1f kg", smm), Brand.accent) }
      if let vf = s.visceralFat { let v = visceral(vf); tile("Visceral", v.text, v.color) }
      if let sc = s.inbodyScore { tile("Score", String(format: "%.0f", sc), scoreColor(sc)) }
    }
    if let mf = BodyComposition.muscleFat(s, normals: norms) {
      HStack(spacing: 6) {
        Image(systemName: "figure.stand").font(.caption2)
        Text(L(mf.shapeLabel)).font(.caption2.weight(.medium))
      }.foregroundStyle(shapeColor(mf.shape))
    }
    footer(s)
  }
  @ViewBuilder private func footer(_ s: BodyScan) -> some View {
    let prev = ble.bodyScans.filter { $0.ts < s.ts }.max { $0.ts < $1.ts }
    HStack(spacing: 8) {
      Text(L("Last scan") + ": " + prettyDay(ymdString(Date(timeIntervalSince1970: s.ts)))).font(.caption2).foregroundStyle(.tertiary)
      if s.source == "health" { Text("Apple Health").font(.system(size: 9)).foregroundStyle(.tertiary) }
      Spacer()
      if let pbf = prev?.bodyFatPct, let bf = s.bodyFatPct, abs(bf - pbf) >= 0.1 {
        let d = bf - pbf
        Text((d < 0 ? "▼ " : "▲ ") + String(format: "%.1f%%", abs(d))).font(.caption2.weight(.semibold))
          .foregroundStyle(d < 0 ? Brand.high : Brand.low)   // body fat down = good
      }
    }
  }
  @ViewBuilder private func profileFallback(_ bf: Double) -> some View {
    HStack(spacing: 8) {
      tile("Body fat", String(format: "%.1f%%", bf), bfColor(bf))
      if ble.leanMassKg > 10 { tile("Lean mass", String(format: "%.1f kg", ble.leanMassKg), Brand.accent) }
    }
    Text(L("From your profile — add an InBody scan for full detail (muscle, visceral fat, water…)."))
      .font(.caption2).foregroundStyle(.secondary)
  }
  private var emptyState: some View {
    VStack(alignment: .leading, spacing: 6) {
      Text(L("No body scan yet")).font(.callout.weight(.semibold)).foregroundStyle(.primary)
      Text(L("Add an InBody photo to track body fat, skeletal muscle, visceral fat, body water and more."))
        .font(.caption2).foregroundStyle(.secondary)
      Label(L("Add a scan"), systemImage: "plus.circle.fill").font(.caption.weight(.semibold)).foregroundStyle(Brand.accent)
    }
  }
}

struct BodyCompositionView: View {
  @ObservedObject var ble: WhoopBLE
  @ObservedObject private var loc = Loc.shared
  @State private var photoItem: PhotosPickerItem? = nil
  @State private var busy = false
  @State private var failed = false
  @State private var segFatMode = false
  @State private var comparePhotos = false
  @State private var scanTable = false
  @State private var selectedScan: BodyScan? = nil
  @State private var pendingDeleteScanID: String? = nil
  @State private var pendingDeleteScanLabel = ""
  @State private var showDeleteScanConfirm = false
  private func confirmDeleteScan(_ sc: BodyScan) {
    pendingDeleteScanID = sc.id
    pendingDeleteScanLabel = prettyDay(ymdString(Date(timeIntervalSince1970: sc.ts)))
    showDeleteScanConfirm = true
  }
  @ViewBuilder func hero(_ v: Double?, _ unit: String, _ label: String) -> some View {
    VStack(spacing: 2) {
      Text(v.map { String(format: "%.1f", $0) } ?? "--").font(.title2.weight(.bold)).monospacedDigit()
      Text(unit).font(.caption2).foregroundStyle(.secondary); Text(L(label)).font(.caption2).foregroundStyle(.tertiary)
    }.frame(maxWidth: .infinity)
  }
  // Phase 3 — L/R balance verdict row for arms / legs.
  @ViewBuilder func balanceRow(_ name: String, _ ok: Bool, _ diffPct: Double) -> some View {
    HStack(spacing: 6) {
      Image(systemName: ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
        .font(.caption2).foregroundStyle(ok ? Brand.high : Brand.low)
      Text(L(name)).font(.caption).foregroundStyle(.secondary); Spacer()
      Text(ok ? L("balanced") : String(format: L("%.0f%% off"), diffPct)).font(.caption2.weight(.semibold))
        .foregroundStyle(ok ? Brand.high : Brand.low)
    }
  }
  // Phase 4 — a signed Δ tag (green/red by whether the direction is good for that metric; nil = neutral).
  @ViewBuilder func deltaTag(_ name: String, _ d: Double, higherBetter: Bool?) -> some View {
    let col: Color = { guard let hb = higherBetter, abs(d) >= 0.05 else { return Color.secondary }
      return ((d > 0) == hb) ? Brand.high : Brand.low }()
    VStack(spacing: 1) {
      Text(L(name)).font(.caption2).foregroundStyle(.tertiary)
      Text(String(format: "%+.1f", d)).font(.caption.weight(.semibold)).monospacedDigit().foregroundStyle(col)
    }.frame(maxWidth: .infinity)
  }
  func bodyGauges(_ s: BodyScan, age: Double) -> [(String, String, BodyComposition.Gauge)] {
    bodyCompGauges(s, age: age, male: ble.profile.male)
  }
  // Phase 4 — recomposition verdict (status word + Δ muscle/fat/weight + the "scale hides it" note).
  @ViewBuilder func recompVerdict(_ r: BodyComposition.RecompResult) -> some View {
    let lc: (String, Color) = {
      switch r.status {
      case .recomposing: return ("Recomposing — muscle up, fat down", Brand.high)
      case .buildingMuscle: return ("Building muscle", Brand.high)
      case .losingFat: return ("Losing fat", Brand.high)
      case .losingBoth: return ("Losing fat and muscle", Brand.mid)
      case .gainingFat: return ("Gaining fat", Brand.low)
      case .losingMuscle: return ("Losing muscle", Brand.low)
      case .stable: return ("Holding steady", Brand.mid)
      }
    }()
    VStack(alignment: .leading, spacing: 6) {
      Text(L(lc.0)).font(.subheadline.weight(.semibold)).foregroundStyle(lc.1)
      HStack(spacing: 4) {
        deltaTag("Muscle", r.muscleDeltaKg, higherBetter: true)
        deltaTag("Fat", r.fatDeltaKg, higherBetter: false)
        deltaTag("Weight", r.weightDeltaKg, higherBetter: nil)
      }
      if r.hiddenByScale { Text(L("The scale barely moved — but your composition shifted.")).font(.caption2).foregroundStyle(.secondary) }
    }.frame(maxWidth: .infinity, alignment: .leading)
  }
  // % of ideal → colour. Lean: ≥100 good (green). Fat: ≤100 good (green) because OVER ideal fat is bad → red.
  func pctColor(_ p: Double, lean: Bool) -> Color {
    if lean { return p >= 100 ? Brand.high : (p >= 90 ? Brand.mid : Brand.low) }
    return p <= 100 ? Brand.high : (p <= 115 ? Brand.mid : Brand.low)
  }
  // Phase 7 — per-segment rows showing kg + "% of ideal" (bar coloured by mode: lean=more is better, fat=less is better).
  @ViewBuilder func segmentPctRows(seg: [Double], pct: [Double]?, lean: Bool) -> some View {
    let names = ["R arm", "L arm", "Trunk", "R leg", "L leg"]
    let maxV = max(seg.max() ?? 1, 0.1)
    VStack(spacing: 7) {
      ForEach(0..<5, id: \.self) { i in
        let p = pct.flatMap { $0.count == 5 ? $0[i] : nil }
        VStack(spacing: 2) {
          HStack(spacing: 4) {
            Text(L(names[i])).font(.system(size: 10)).foregroundStyle(.secondary); Spacer()
            Text(String(format: "%.1fkg", seg[i])).font(.system(size: 10)).foregroundStyle(.secondary)
            if let p = p { Text(String(format: "%.0f%%", p)).font(.system(size: 10, weight: .medium)).foregroundStyle(pctColor(p, lean: lean)) }
          }
          GeometryReader { g in
            ZStack(alignment: .leading) {
              RoundedRectangle(cornerRadius: 3).fill(Color.white.opacity(0.06)).frame(height: 6)
              RoundedRectangle(cornerRadius: 3).fill(p != nil ? pctColor(p!, lean: lean) : Brand.accent)
                .frame(width: max(3, g.size.width * CGFloat(seg[i] / maxV)), height: 6)
            }
          }.frame(height: 6)
        }
      }
    }
  }
  // Phase 8 — one "Then → Now" stat column (current value + a coloured ▲/▼ delta).
  @ViewBuilder func thenNowCol(_ label: String, _ prevV: Double?, _ currV: Double?, _ unit: String, higherBetter: Bool?) -> some View {
    VStack(spacing: 2) {
      Text(L(label)).font(.system(size: 10)).foregroundStyle(.tertiary)
      Text(currV.map { String(format: "%.1f", $0) + unit } ?? "--").font(.subheadline.weight(.semibold)).monospacedDigit()
      if let p = prevV, let c = currV, abs(c - p) >= 0.05 {
        let d = c - p
        let col: Color = { guard let hb = higherBetter else { return Color.secondary }; return (d > 0) == hb ? Brand.high : Brand.low }()
        Text((d >= 0 ? "▲ " : "▼ ") + String(format: "%.1f", abs(d))).font(.system(size: 10)).foregroundStyle(col)
      }
    }.frame(maxWidth: .infinity).padding(.vertical, 9).padding(.horizontal, 4)
    .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
  }

  // MARK: - Body-comp cards (split out so the main body type-checks)
  @ViewBuilder func muscleFatCard(_ s: BodyScan) -> some View {
    let normals = HealthRef.bodyNormals(heightM: ble.profile.heightCm / 100, age: ble.profile.ageD, male: ble.profile.male)
    if let mf = BodyComposition.muscleFat(s, normals: normals) {
      let smm = s.smmKg ?? ((s.leanKg ?? 0) * 0.54)
      let fatM = s.bodyFatMassKg ?? ((s.bodyFatPct ?? 0) * (s.weightKg ?? 0) / 100)
      let letter: String = mf.shape == .c ? "C" : (mf.shape == .d ? "D" : "I")
      let word: String = mf.shape == .c ? "Needs work" : (mf.shape == .d ? "Athletic" : "Balanced")
      let col: Color = mf.shape == .c ? Brand.low : (mf.shape == .d ? Brand.high : Brand.mid)
      let takeaway: String = mf.shape == .d ? "Muscle leads weight and fat — an athletic build. Keep it up."
        : (mf.shape == .i ? "Weight, muscle and fat are balanced — a solid baseline."
        : "Fat outweighs muscle — build muscle and trim fat.")
      ChartCoachCard(icon: "figure.mixed.cardio", title: "Muscle–Fat Analysis",
                     prompt: L("Read my Muscle-Fat Analysis — what body type am I and what should I focus on?")) {
        VStack(spacing: 10) {
          HStack(spacing: 12) {
            VStack(spacing: 4) {
              ZStack {
                Circle().fill(col.opacity(0.16)).frame(width: 60, height: 60)
                Text(letter).font(.system(size: 32, weight: .bold, design: .rounded)).foregroundStyle(col)
              }
              Text(L(word)).font(.caption2.weight(.semibold)).foregroundStyle(col)
            }
            MuscleFatBars(mf, weightKg: s.weightKg ?? 0, smmKg: smm, fatKg: fatM)
          }
          Text(L(takeaway)).font(.caption2).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
        }
      }
      .overlay(alignment: .topTrailing) { InfoButton(key: "musclefat").padding(12) }
    }
  }
  // New dedicated InBody Score card — circular ring + label + 70/80/90 reference band.
  @ViewBuilder func inbodyScoreCard(_ s: BodyScan) -> some View {
    if let sc = s.inbodyScore {
      let word: String = sc >= 90 ? "Excellent" : (sc >= 80 ? "Good" : (sc >= 70 ? "Fair" : "Needs work"))
      let col: Color = sc >= 80 ? Brand.high : (sc >= 70 ? Brand.mid : Brand.low)
      VStack(alignment: .leading, spacing: 10) {
        SectionHeader("rosette", "InBody Score")
        HStack(spacing: 14) {
          ScoreRing(score: sc, color: col)
          VStack(alignment: .leading, spacing: 6) {
            Text(L(word)).font(.title3.weight(.semibold)).foregroundStyle(col)
            Text(L("≥80 means a well-balanced body composition — more muscle than average pushes it higher.")).font(.caption2).foregroundStyle(.secondary)
            HStack(spacing: 0) {
              Rectangle().fill(Brand.low.opacity(0.35)).frame(maxWidth: .infinity)
              Rectangle().fill(Brand.mid.opacity(0.5)).frame(maxWidth: .infinity)
              Rectangle().fill(Brand.high).frame(maxWidth: .infinity)
            }.frame(height: 6).clipShape(Capsule())
            HStack { Text("70").font(.system(size: 8)).foregroundStyle(.tertiary); Spacer(); Text("80").font(.system(size: 8)).foregroundStyle(.tertiary); Spacer(); Text("90+").font(.system(size: 8)).foregroundStyle(.tertiary) }
          }
        }
      }.frame(maxWidth: .infinity, alignment: .leading).glassCard()
    }
  }
  @ViewBuilder func segmentalCard(_ s: BodyScan) -> some View {
    let segArr = segFatMode ? s.segmentalFatKg : s.segmentalLeanKg
    if let seg = segArr, let bal = BodyComposition.balance(seg) {
      let pct = segFatMode ? s.segmentalFatPct : s.segmentalLeanPct
      ChartCoachCard(icon: "figure.arms.open", title: "Segmental body map",
                     prompt: L("Look at my segmental muscle balance — are my arms or legs uneven, and what should I train?")) {
        VStack(spacing: 12) {
          if s.segmentalFatKg != nil {
            Picker("", selection: $segFatMode) { Text(L("Muscle")).tag(false); Text(L("Fat")).tag(true) }.pickerStyle(.segmented)
          }
          HStack(alignment: .center, spacing: 8) {
            MuscleMapBodyView(segKg: seg, segPct: pct, lean: !segFatMode)
            segmentPctRows(seg: seg, pct: pct, lean: !segFatMode)
          }
          VStack(alignment: .leading, spacing: 4) {
            balanceRow("Arms", bal.armBalanced, bal.armDiffPct)
            balanceRow("Legs", bal.legBalanced, bal.legDiffPct)
          }.frame(maxWidth: .infinity, alignment: .leading)
        }
      }
    }
  }
  @ViewBuilder func radarCard(_ s: BodyScan) -> some View {
    let radar = BodyComposition.radar(s, heightM: ble.profile.heightCm / 100, age: ble.profile.ageD, male: ble.profile.male)
    ChartCoachCard(icon: "hexagon", title: "Body profile",
                   prompt: L("Read my body profile radar — which areas are strong and which need work?")) {
      BodyRadarView(axes: radar)
    }
  }
  func makeupComps(_ s: BodyScan, icw: Double, ecw: Double) -> [(String, Double, Color)] {
    var a: [(String, Double, Color)] = []
    a.append(("ICW", icw, Brand.accent.opacity(0.9)))
    a.append(("ECW", ecw, Brand.accent.opacity(0.5)))
    if let p = s.proteinKg, p > 0 { a.append(("Protein", p, Brand.high.opacity(0.85))) }
    if let m = s.mineralsKg, m > 0 { a.append(("Mineral", m, Color.secondary.opacity(0.6))) }
    if let f = s.bodyFatMassKg, f > 0 { a.append(("Fat", f, Brand.low.opacity(0.9))) }
    return a
  }
  @ViewBuilder func makeupCard(_ s: BodyScan) -> some View {
    if let icw = s.icwDerived, let ecw = s.ecwDerived {
      let comps = makeupComps(s, icw: icw, ecw: ecw)
      VStack(alignment: .leading, spacing: 12) {
        SectionHeader("drop.fill", "What you're made of")
        HStack(spacing: 12) { MakeupBar(comps: comps); WaterDonut(icw: icw, ecw: ecw, ecwTbw: s.ecwTbw) }
        Divider().overlay(Color.white.opacity(0.08))
        AskCoachButton(prompt: L("Break down what my body is made of — water (ICW/ECW), protein, minerals, fat — and what my fluid balance says about hydration and cellular health.")) {
          HStack(spacing: 12) { MakeupBar(comps: comps); WaterDonut(icw: icw, ecw: ecw, ecwTbw: s.ecwTbw) }
        }
      }.frame(maxWidth: .infinity, alignment: .leading).glassCard()
    }
  }
  // MARK: - Top two cards (redesigned): scan headline + metabolic markers with context
  // Hero stat with a Δ vs the previous scan (so the headline answers "did it change?").
  @ViewBuilder func heroStat(_ v: Double?, _ unit: String, _ label: String, _ prev: Double?, higherBetter: Bool?) -> some View {
    VStack(spacing: 2) {
      Text(v.map { String(format: "%.1f", $0) } ?? "--").font(.system(size: 30, weight: .bold, design: .rounded)).monospacedDigit()
      Text(unit).font(.caption2).foregroundStyle(.secondary)
      Text(L(label)).font(.caption2).foregroundStyle(.tertiary)
      if let c = v, let p = prev, abs(c - p) >= 0.05 {
        let d = c - p
        let col: Color = higherBetter.map { (d > 0) == $0 ? Brand.high : Brand.low } ?? Color.secondary
        Text((d >= 0 ? "▲ " : "▼ ") + String(format: "%.1f", abs(d))).font(.system(size: 10, weight: .semibold)).foregroundStyle(col)
      } else { Text(" ").font(.system(size: 10)) }
    }.frame(maxWidth: .infinity)
  }
  // Card 1 — the scan headline: date + source + the three core numbers (weight / body fat / muscle) each with Δ vs last.
  @ViewBuilder func scanHeroCard(_ s: BodyScan) -> some View {
    let prev = ble.bodyScans.filter { $0.ts < s.ts }.max { $0.ts < $1.ts }
    VStack(spacing: 12) {
      HStack(spacing: 8) {
        Image(systemName: "calendar").font(.caption2).foregroundStyle(.secondary)
        Text(prettyDay(ymdString(Date(timeIntervalSince1970: s.ts)))).font(.caption.weight(.medium)).foregroundStyle(.secondary)
        Text(s.source == "health" ? "Apple Health" : "InBody").font(.system(size: 9, weight: .semibold))
          .padding(.horizontal, 7).padding(.vertical, 2).background(Brand.accent.opacity(0.16), in: Capsule()).foregroundStyle(Brand.accent)
        Spacer()
        if prev != nil { Text(L("Δ vs last scan")).font(.system(size: 9)).foregroundStyle(.tertiary) }
      }
      HStack(alignment: .top, spacing: 4) {
        heroStat(s.weightKg, "kg", "Weight", prev?.weightKg, higherBetter: nil)
        heroStat(s.bodyFatPct, "%", "Body fat", prev?.bodyFatPct, higherBetter: false)
        heroStat(s.smmKg ?? s.leanKg, "kg", s.smmKg != nil ? "Muscle" : "Lean mass", prev.flatMap { $0.smmKg ?? $0.leanKg }, higherBetter: true)
      }
    }.frame(maxWidth: .infinity).glassCard()
  }
  // One marker tile — icon + value + label + a context line (unit + what it means), coloured by health status.
  @ViewBuilder func markerTile(_ icon: String, _ value: String, _ label: String, _ status: String, _ color: Color) -> some View {
    HStack(spacing: 10) {
      Image(systemName: icon).font(.title3).foregroundStyle(color).frame(width: 28)
      VStack(alignment: .leading, spacing: 1) {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
          Text(value).font(.system(.title3, design: .rounded).weight(.bold)).monospacedDigit()
          Text(L(label)).font(.caption2).foregroundStyle(.secondary)
        }
        Text(status).font(.system(size: 10)).foregroundStyle(color).lineLimit(1).minimumScaleFactor(0.8)
      }
      Spacer(minLength: 0)
    }.padding(.vertical, 9).padding(.horizontal, 11)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 12))
  }
  // Card 2 — the bare BMR/Visceral/Water/Body-age numbers turned into MEANINGFUL markers (each with a health verdict).
  @ViewBuilder func markersCard(_ s: BodyScan) -> some View {
    if s.visceralFat != nil || s.metabolicAge != nil || s.bodyWaterL != nil || s.bmr != nil {
      let cols = [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)]
      VStack(alignment: .leading, spacing: 10) {
        SectionHeader("cross.case.fill", "Metabolic markers")
        LazyVGrid(columns: cols, spacing: 8) {
          if let v = s.visceralFat {
            let area = v > 30
            let g = BodyComposition.visceralGauge(v, isArea: area)
            markerTile("circle.hexagongrid.fill", String(format: "%.0f", v), "Visceral fat",
                       (area ? "cm² · " : "lv · ") + (g.isHealthy ? L("in range") : L("high")),
                       g.isHealthy ? Brand.high : Brand.low)
          }
          if let m = s.metabolicAge {
            let ageNow = ble.profile.ageD
            let dd = abs(m - ageNow)
            let status = dd < 0.5 ? L("same as your age")
              : String(format: m < ageNow ? L("%.0f yr younger than you") : L("%.0f yr older than you"), dd)
            markerTile("figure.stand", String(format: "%.0f", m), "Body age", status, m <= ageNow ? Brand.high : Brand.low)
          }
          if let bw = s.bodyWaterL {
            let w = s.weightKg ?? 0
            let hydr = s.ecwTbw.map { BodyComposition.ecwTbwGauge($0) }
            let col: Color = hydr.map { $0.isHealthy ? Brand.high : Brand.mid } ?? Brand.accent
            let status = w > 0 ? String(format: L("L · %.0f%% of body"), bw / w * 100) : "L"
            markerTile("drop.fill", String(format: "%.1f", bw), "Body water", status, col)
          }
          if let bmr = s.bmr {
            markerTile("flame.fill", String(format: "%.0f", bmr), "BMR", L("kcal/day at rest"), Brand.accent)
          }
        }
      }.frame(maxWidth: .infinity, alignment: .leading).glassCard()
    }
  }
  // Composition as a SHARE OF BODY WEIGHT (what the user actually asks: "what % is fat / muscle / water?").
  // Muscle% = skeletal muscle (SMM, or lean×0.54) ÷ weight; Water% = total body water ÷ weight. Δ vs the last scan.
  func compPcts(_ x: BodyScan?) -> (fat: Double?, muscle: Double?, water: Double?) {
    guard let x = x else { return (nil, nil, nil) }
    guard let w = x.weightKg, w > 0 else { return (x.bodyFatPct, nil, nil) }
    let smm = x.smmKg ?? x.leanKg.map { $0 * 0.54 }
    return (x.bodyFatPct, smm.map { $0 / w * 100 }, x.bodyWaterL.map { $0 / w * 100 })
  }
  @ViewBuilder func compTile(_ label: String, _ cur: Double?, _ prev: Double?, higherBetter: Bool?) -> some View {
    VStack(spacing: 3) {
      Text(cur.map { String(format: "%.1f%%", $0) } ?? "--").font(.system(.title3, design: .rounded).weight(.bold)).monospacedDigit()
      Text(L(label)).font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1)
      if let c = cur, let p = prev, abs(c - p) >= 0.1 {
        let d = c - p
        let col: Color = higherBetter.map { (d > 0) == $0 ? Brand.high : Brand.low } ?? Color.secondary
        Text((d >= 0 ? "▲ " : "▼ ") + String(format: "%.1f", abs(d))).font(.system(size: 10, weight: .semibold)).foregroundStyle(col)
      } else { Text(prev == nil ? L("first scan") : "—").font(.system(size: 10)).foregroundStyle(.tertiary) }
    }.frame(maxWidth: .infinity).padding(.vertical, 10)
      .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 12))
  }
  @ViewBuilder func compositionCard(_ s: BodyScan) -> some View {
    let cur = compPcts(s)
    let prev = compPcts(ble.bodyScans.filter { $0.ts < s.ts }.max { $0.ts < $1.ts })
    if cur.fat != nil || cur.muscle != nil || cur.water != nil {
      VStack(alignment: .leading, spacing: 10) {
        SectionHeader("chart.pie.fill", "Composition (% of body)")
        HStack(spacing: 8) {
          compTile("Body fat", cur.fat, prev.fat, higherBetter: false)
          compTile("Muscle", cur.muscle, prev.muscle, higherBetter: true)
          compTile("Body water", cur.water, prev.water, higherBetter: nil)
        }
        Text(L("Muscle = skeletal muscle as a share of body weight; Water = total body water. Arrows compare to your last scan."))
          .font(.caption2).foregroundStyle(.tertiary)
      }.frame(maxWidth: .infinity, alignment: .leading).glassCard()
    }
  }
  private func shortDate(_ ts: Double) -> String {
    let c = Calendar.current.dateComponents([.day, .month], from: Date(timeIntervalSince1970: ts))
    return "\(c.day ?? 0)/\(c.month ?? 0)"
  }
  // Side-by-side bar comparison of the last few scans (latest vs 2/3 scans ago) per metric, in % of body.
  @ViewBuilder func scanCompareCard(_ scans: [BodyScan]) -> some View {
    let recent = Array(scans.sorted { $0.ts < $1.ts }.suffix(4))    // oldest → newest, up to 4
    let fat: [(date: String, value: Double)] = recent.compactMap { sc in sc.bodyFatPct.map { (date: shortDate(sc.ts), value: $0) } }
    let mus: [(date: String, value: Double)] = recent.compactMap { sc in compPcts(sc).muscle.map { (date: shortDate(sc.ts), value: $0) } }
    let wat: [(date: String, value: Double)] = recent.compactMap { sc in compPcts(sc).water.map { (date: shortDate(sc.ts), value: $0) } }
    if fat.count >= 2 || mus.count >= 2 || wat.count >= 2 {
      VStack(alignment: .leading, spacing: 16) {
        SectionHeader(Sym.trends, "Compare recent scans")
        if fat.count >= 2 { ScanCompareBars(title: "Body fat", entries: fat, unit: "%", higherBetter: false) }
        if mus.count >= 2 { ScanCompareBars(title: "Muscle", entries: mus, unit: "%", higherBetter: true) }
        if wat.count >= 2 { ScanCompareBars(title: "Body water", entries: wat, unit: "%", higherBetter: nil) }
        Divider().overlay(Color.white.opacity(0.08))
        AskCoachButton(prompt: L("Compare my last few body scans — is muscle going up and fat coming down each time, and what should I adjust?")) {
          VStack(spacing: 12) {
            if fat.count >= 2 { ScanCompareBars(title: "Body fat", entries: fat, unit: "%", higherBetter: false) }
            if mus.count >= 2 { ScanCompareBars(title: "Muscle", entries: mus, unit: "%", higherBetter: true) }
          }
        }
      }.frame(maxWidth: .infinity, alignment: .leading).glassCard()
    }
  }
  @ViewBuilder func gaugesCard(_ s: BodyScan) -> some View {
    let gauges = bodyGauges(s, age: ble.profile.ageD)
    if !gauges.isEmpty {
      VStack(alignment: .leading, spacing: 14) {
        SectionHeader("waveform.path.ecg", "Health markers")
        ForEach(gauges, id: \.0) { t, vt, g in BulletGauge(title: t, valueText: vt, gauge: g) }
        Divider().overlay(Color.white.opacity(0.08))
        AskCoachButton(prompt: L("Walk me through my body-composition health markers — visceral fat, phase angle, BMI, body-fat % — which are in range, which should I watch, and what should I do?")) {
          VStack(spacing: 14) { ForEach(gauges, id: \.0) { t, vt, g in BulletGauge(title: t, valueText: vt, gauge: g) } }
        }
      }.frame(maxWidth: .infinity, alignment: .leading).glassCard()
    }
  }
  @ViewBuilder func trendSection(_ scans: [BodyScan]) -> some View {
    let asc = scans.sorted { $0.ts < $1.ts }
    let first = asc.first!, lastS = asc.last!
    let wt = asc.compactMap { $0.weightKg }, bf = asc.compactMap { $0.bodyFatPct }, mm = asc.compactMap { $0.smmKg ?? $0.leanKg }
    let days = Int((lastS.ts - first.ts) / 86400)
    let recomp = BodyComposition.recomposition(curr: lastS, prev: asc[asc.count - 2])
    let fn = HealthRef.bodyFatNorms(age: ble.profile.ageD, male: ble.profile.male)
    VStack(alignment: .leading, spacing: 8) {
      HStack {
        SectionHeader(Sym.trends, String(format: L("Then → Now (%d days)"), days))
        Spacer()
        if let r = BodyComposition.recomposition(curr: lastS, prev: first), r.status == .recomposing {
          Text(L("Recomposing")).font(.caption2.weight(.semibold)).foregroundStyle(Brand.high)
            .padding(.horizontal, 8).padding(.vertical, 3).background(Brand.high.opacity(0.16), in: Capsule())
        }
      }
      HStack(spacing: 8) {
        thenNowCol("Body fat", first.bodyFatPct, lastS.bodyFatPct, "%", higherBetter: false)
        thenNowCol("Muscle", first.smmKg ?? first.leanKg, lastS.smmKg ?? lastS.leanKg, "kg", higherBetter: true)
        thenNowCol("Weight", first.weightKg, lastS.weightKg, "kg", higherBetter: nil)
      }
      Divider().overlay(Color.white.opacity(0.08))
      AskCoachButton(prompt: L("Compare my body composition then vs now (first scan to latest) — am I recomposing (losing fat, gaining muscle)? Is this good progress and what should I focus on next?")) {
        HStack(spacing: 8) {
          thenNowCol("Body fat", first.bodyFatPct, lastS.bodyFatPct, "%", higherBetter: false)
          thenNowCol("Muscle", first.smmKg ?? first.leanKg, lastS.smmKg ?? lastS.leanKg, "kg", higherBetter: true)
          thenNowCol("Weight", first.weightKg, lastS.weightKg, "kg", higherBetter: nil)
        }
      }
    }.frame(maxWidth: .infinity, alignment: .leading).glassCard()
    ChartCoachCard(icon: "arrow.triangle.2.circlepath", title: "Recomposition",
                   prompt: L("How is my body composition trending — am I recomposing (losing fat while keeping muscle)?")) {
      VStack(alignment: .leading, spacing: 12) {
        if let r = recomp { recompVerdict(r) }
        if bf.count >= 2 { GoalZoneTrendView(title: "Body fat %", points: bf, goalLo: fn.lowerBound, goalHi: fn.upperBound) }
        if mm.count >= 2 { TrendChartView(title: "Muscle / lean (kg)", points: mm, tint: Brand.high) }
      }
    }
    if wt.count >= 2 { TrendChartView(title: "Weight (kg)", points: wt, tint: Brand.accent).glassCard() }
    if scans.filter({ $0.photoJPEG != nil }).count >= 2 {
      Button { comparePhotos = true } label: {
        Label(L("Compare InBody photos"), systemImage: "rectangle.on.rectangle.angled")
          .font(.subheadline.weight(.semibold)).frame(maxWidth: .infinity).padding(.vertical, 12)
          .background(Brand.accent.opacity(0.16), in: RoundedRectangle(cornerRadius: 14))
      }.buttonStyle(.plain)
    } else {
      VStack(alignment: .leading, spacing: 4) {
        Label(L("Photo compare needs two retained scan photos."), systemImage: "photo.on.rectangle.angled")
          .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
        Text(L("Enable Keep body-scan photos in Settings before future InBody scans. Existing scans without retained photos can still be compared by numbers, but not by image."))
          .font(.caption2).foregroundStyle(.tertiary)
      }.frame(maxWidth: .infinity, alignment: .leading)
        .padding(12).background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 14))
    }
  }
  // Scan history — Cards (timeline) ⇄ Table toggle; tap a row → full per-scan detail sheet.
  @ViewBuilder func scanLogCard(_ scans: [BodyScan]) -> some View {
    let log = scans.sorted { $0.ts > $1.ts }
    VStack(alignment: .leading, spacing: 10) {
      HStack {
        SectionHeader(Sym.trends, "Scan history")
        Spacer()
        Picker("", selection: $scanTable) { Image(systemName: "rectangle.grid.1x2").tag(false); Image(systemName: "tablecells").tag(true) }
          .pickerStyle(.segmented).frame(width: 96)
      }
      if scanTable { scanTableView(log) } else {
        VStack(spacing: 10) {
          ForEach(Array(log.enumerated()), id: \.element.id) { i, sc in
            scanTimelineRow(sc, prev: i + 1 < log.count ? log[i + 1] : nil, isLatest: i == 0, isFirst: i == log.count - 1)
          }
        }
      }
    }.frame(maxWidth: .infinity, alignment: .leading).glassCard()
  }
  // One timeline entry: dot + date + source badge + 3 metric tiles (Weight/Fat/Muscle, each with Δ vs the older scan).
  @ViewBuilder func scanTimelineRow(_ sc: BodyScan, prev: BodyScan?, isLatest: Bool, isFirst: Bool) -> some View {
    Button { selectedScan = sc } label: {
      HStack(alignment: .top, spacing: 10) {
        VStack(spacing: 0) {
          Circle().fill(isLatest ? Brand.high : Color.secondary.opacity(0.5)).frame(width: 9, height: 9)
          if !isFirst { Rectangle().fill(Color.white.opacity(0.10)).frame(width: 2).frame(maxHeight: .infinity) }
        }.padding(.top, 4)
        VStack(alignment: .leading, spacing: 6) {
          HStack(spacing: 6) {
            Image(systemName: sc.source == "health" ? "heart.fill" : "camera.fill").font(.system(size: 9)).foregroundStyle(.tertiary)
            Text(prettyDay(ymdString(Date(timeIntervalSince1970: sc.ts)))).font(.caption.weight(.medium)).foregroundStyle(.primary)
            if isLatest { Text(L("latest")).font(.system(size: 9)).foregroundStyle(Brand.high) }
            else if isFirst { Text(L("first")).font(.system(size: 9)).foregroundStyle(.tertiary) }
            Spacer()
            Image(systemName: "chevron.right").font(.system(size: 9)).foregroundStyle(.tertiary)
          }
          HStack(spacing: 6) {
            thenNowCol("Weight", prev?.weightKg, sc.weightKg, "kg", higherBetter: nil)
            thenNowCol("Fat", prev?.bodyFatPct, sc.bodyFatPct, "%", higherBetter: false)
            thenNowCol("Muscle", prev?.smmKg ?? prev?.leanKg, sc.smmKg ?? sc.leanKg, "kg", higherBetter: true)
          }
        }
      }.padding(.vertical, 2)
    }.buttonStyle(.plain)
    .contextMenu { Button(role: .destructive) { confirmDeleteScan(sc) } label: { Label(L("Delete"), systemImage: "trash") } }
  }
  // Compact table view: header + a row per scan (value + tiny Δ), tappable.
  @ViewBuilder func scanTableView(_ log: [BodyScan]) -> some View {
    VStack(spacing: 0) {
      HStack(spacing: 4) {
        Text(L("Date")).frame(maxWidth: .infinity, alignment: .leading)
        Text(L("Weight")).frame(maxWidth: .infinity, alignment: .trailing)
        Text(L("Fat")).frame(maxWidth: .infinity, alignment: .trailing)
        Text(L("Muscle")).frame(maxWidth: .infinity, alignment: .trailing)
      }.font(.system(size: 9)).foregroundStyle(.tertiary).padding(.bottom, 6)
      ForEach(Array(log.enumerated()), id: \.element.id) { i, sc in
        let prev = i + 1 < log.count ? log[i + 1] : nil
        Button { selectedScan = sc } label: {
          HStack(spacing: 4) {
            HStack(spacing: 4) { Circle().fill(i == 0 ? Brand.high : Color.secondary.opacity(0.5)).frame(width: 6, height: 6)
              Text(prettyDay(ymdString(Date(timeIntervalSince1970: sc.ts)))).font(.caption) }.frame(maxWidth: .infinity, alignment: .leading)
            tableCell(prev?.weightKg, sc.weightKg, higherBetter: nil)
            tableCell(prev?.bodyFatPct, sc.bodyFatPct, higherBetter: false)
            tableCell(prev?.smmKg ?? prev?.leanKg, sc.smmKg ?? sc.leanKg, higherBetter: true)
          }.padding(.vertical, 7)
        }.buttonStyle(.plain)
        .contextMenu { Button(role: .destructive) { confirmDeleteScan(sc) } label: { Label(L("Delete"), systemImage: "trash") } }
        if i < log.count - 1 { Divider().overlay(Color.white.opacity(0.06)) }
      }
    }
  }
  @ViewBuilder func tableCell(_ prevV: Double?, _ curr: Double?, higherBetter: Bool?) -> some View {
    HStack(spacing: 2) {
      Text(curr.map { String(format: "%.1f", $0) } ?? "--").font(.caption).foregroundStyle(.primary).monospacedDigit()
      if let p = prevV, let c = curr, abs(c - p) >= 0.05, let hb = higherBetter {
        Text((c > p ? "▲" : "▼")).font(.system(size: 8)).foregroundStyle((c > p) == hb ? Brand.high : Brand.low)
      }
    }.frame(maxWidth: .infinity, alignment: .trailing)
  }
  var body: some View {
    let scans = ble.bodyScans
    ScrollView {
      VStack(spacing: 16) {
        if !ble.dataUnlocked {                                  // login gate: a scan can't be saved into a locked account
          Button { AppRouter.shared.requestSignIn = true } label: {
            Label(L("Sign in to add a body scan"), systemImage: "lock.fill")
              .font(.subheadline.weight(.semibold)).frame(maxWidth: .infinity).padding(.vertical, 12)
              .background(Brand.low.opacity(0.12), in: RoundedRectangle(cornerRadius: 14))
          }.buttonStyle(.plain).foregroundStyle(.secondary)
        } else {
        PhotosPicker(selection: $photoItem, matching: .images) {
          Label(busy ? L("Reading photo…") : L("Upload InBody photo"), systemImage: busy ? "hourglass" : "camera.fill")
            .font(.subheadline.weight(.semibold)).frame(maxWidth: .infinity).padding(.vertical, 12)
            .background(Brand.accent.opacity(0.18), in: RoundedRectangle(cornerRadius: 14))
        }.buttonStyle(.plain).disabled(busy || !ble.aiVisionEnabled)
        Text("When AI and photo uploads are enabled, this image is sent to your chosen AI provider for extraction. The original photo is discarded after parsing unless Keep body-scan photos is enabled in Settings.")
          .font(.caption2).foregroundStyle(.tertiary).frame(maxWidth: .infinity, alignment: .leading)
        }
        if !ble.aiEnabled {
          Button { AppRouter.shared.openSettings = true } label: {
            HStack(spacing: 6) { Image(systemName: "exclamationmark.circle")
              Text(L("Reading photos needs the AI coach on + an API key — tap to set it up.")) }
              .font(.caption2).foregroundStyle(Brand.accent)
          }.buttonStyle(.plain)
        } else if !ble.visionPhotoUploadOptIn {
          Button { AppRouter.shared.openSettings = true } label: {
            HStack(spacing: 6) { Image(systemName: "lock.fill")
              Text("Photo upload is off. Enable AI photo uploads in Settings to send this image for extraction.") }
              .font(.caption2).foregroundStyle(Brand.accent)
          }.buttonStyle(.plain)
        }
        if failed && ble.aiVisionEnabled { Text(L("Couldn't read the sheet — try a clearer, full-frame photo.")).font(.caption2).foregroundStyle(Brand.low) }
        if let s = ble.latestBodyScan {
          scanHeroCard(s)
          markersCard(s)
          compositionCard(s)
          scanCompareCard(scans)
          inbodyScoreCard(s)
          muscleFatCard(s)
          segmentalCard(s)
          radarCard(s)
          makeupCard(s)
          gaugesCard(s)
          if scans.count >= 2 { trendSection(scans) }
          scanLogCard(scans)
        } else {
          EmptyHint(icon: "camera.viewfinder", text: "Upload an InBody photo — weight, body fat, muscle and BMR update automatically.")
        }
      }.padding()
    }.navigationTitle(L("Body Composition")).brandCanvas()
    .onChange(of: photoItem) { _ in
      guard photoItem != nil else { return }
      busy = true; failed = false
      Task {
        var ok = false
        if let data = try? await photoItem?.loadTransferable(type: Data.self), let b64 = jpegBase64(data) { ok = await ble.addBodyScan(jpegBase64: b64) }
        await MainActor.run { busy = false; failed = !ok; photoItem = nil }
      }
    }
    .sheet(item: $selectedScan) { sc in
      let prev = ble.bodyScans.filter { $0.ts < sc.ts }.max { $0.ts < $1.ts }
      ScanDetailView(ble: ble, scan: sc, prev: prev)
    }
    .confirmationDialog("Delete body scan?", isPresented: $showDeleteScanConfirm, titleVisibility: .visible) {
      Button("Delete scan", role: .destructive) {
        if let id = pendingDeleteScanID { ble.deleteBodyScan(id) }
        pendingDeleteScanID = nil
        pendingDeleteScanLabel = ""
      }
      Button("Cancel", role: .cancel) {
        pendingDeleteScanID = nil
        pendingDeleteScanLabel = ""
      }
    } message: {
      Text("This removes the body-composition record\(pendingDeleteScanLabel.isEmpty ? "" : " from \(pendingDeleteScanLabel)") and any retained scan photo.")
    }
    #if canImport(UIKit)
    .fullScreenCover(isPresented: $comparePhotos) {
      let withPhoto = ble.bodyScans.filter { $0.photoJPEG != nil }.sorted { $0.ts < $1.ts }
      if withPhoto.count >= 2 { PhotoCompareView(older: withPhoto[withPhoto.count - 2], newer: withPhoto[withPhoto.count - 1]) }
    }
    #endif
  }
}

/// Full detail for ONE scan (tapped from the scan history) — every value for that day: hero, complete numeric grid,
/// segmental body map + %, health gauges, Muscle-Fat shape, and the stored InBody photo. Reuses the same components.
struct ScanDetailView: View {
  @ObservedObject var ble: WhoopBLE
  let scan: BodyScan
  let prev: BodyScan?
  @Environment(\.dismiss) private var dismiss
  @State private var segFatMode = false
  @State private var photoDeleted = false
  @State private var showDeletePhotoConfirm = false
  private func deltaText(_ p: Double?, _ c: Double?, _ unit: String, higherBetter: Bool?) -> (String, Color)? {
    guard let p = p, let c = c, abs(c - p) >= 0.05 else { return nil }
    let d = c - p
    let col: Color = higherBetter.map { ((d > 0) == $0) ? Brand.high : Brand.low } ?? Color.secondary
    return ((d >= 0 ? "▲ " : "▼ ") + String(format: "%.1f", abs(d)) + unit, col)
  }
  var allStats: [(String, String)] {
    var a: [(String, String)] = []
    func add(_ label: String, _ v: Double?, _ fmt: String) { if let v = v { a.append((label, String(format: fmt, v))) } }
    add("BMI", scan.bmi, "%.1f"); add("BMR", scan.bmr, "%.0f"); add("Visceral", scan.visceralFat, "%.0f")
    add("Body water", scan.bodyWaterL, "%.1f L"); add("ICW", scan.icwDerived, "%.1f"); add("ECW", scan.ecwDerived, "%.1f")
    add("Protein", scan.proteinKg, "%.1f"); add("Mineral", scan.mineralsKg, "%.1f")
    add("Phase angle (°)", scan.phaseAngle, "%.1f"); add("ECW/TBW", scan.ecwTbw, "%.3f")
    add("Metabolic age", scan.metabolicAge, "%.0f"); add("InBody score", scan.inbodyScore, "%.0f")
    return a
  }
  var body: some View {
    let normals = HealthRef.bodyNormals(heightM: ble.profile.heightCm / 100, age: ble.profile.ageD, male: ble.profile.male)
    let gauges = bodyCompGauges(scan, age: ble.profile.ageD, male: ble.profile.male)
    return NavigationView {
      ScrollView {
        VStack(spacing: 16) {
          // hero
          VStack(spacing: 10) {
            HStack(spacing: 6) {
              Image(systemName: scan.source == "health" ? "heart.fill" : "camera.fill").font(.system(size: 10)).foregroundStyle(.tertiary)
              Text(prettyDay(ymdString(Date(timeIntervalSince1970: scan.ts)))).font(.subheadline.weight(.medium))
            }
            HStack(spacing: 8) {
              scanHero("Weight", scan.weightKg, "kg", prev?.weightKg, higherBetter: nil)
              scanHero("Body fat", scan.bodyFatPct, "%", prev?.bodyFatPct, higherBetter: false)
              scanHero("Muscle", scan.smmKg ?? scan.leanKg, "kg", prev?.smmKg ?? prev?.leanKg, higherBetter: true)
            }
          }.frame(maxWidth: .infinity).glassCard()
          // Muscle-Fat shape
          if let mf = BodyComposition.muscleFat(scan, normals: normals) {
            VStack(alignment: .leading, spacing: 8) {
              Text(L(mf.shapeLabel)).font(.subheadline.weight(.semibold)).foregroundStyle(mf.shape == .c ? Brand.low : (mf.shape == .d ? Brand.high : Brand.mid))
              MuscleFatBars(mf, weightKg: scan.weightKg ?? 0, smmKg: scan.smmKg ?? ((scan.leanKg ?? 0) * 0.54), fatKg: scan.bodyFatMassKg ?? ((scan.bodyFatPct ?? 0) * (scan.weightKg ?? 0) / 100))
            }.frame(maxWidth: .infinity, alignment: .leading).glassCard()
          }
          // segmental body map for THIS scan
          if let seg = (segFatMode ? scan.segmentalFatKg : scan.segmentalLeanKg) {
            VStack(spacing: 10) {
              if scan.segmentalFatKg != nil {
                Picker("", selection: $segFatMode) { Text(L("Muscle")).tag(false); Text(L("Fat")).tag(true) }.pickerStyle(.segmented)
              }
              HStack(alignment: .center, spacing: 8) {
                MuscleMapBodyView(segKg: seg, segPct: segFatMode ? scan.segmentalFatPct : scan.segmentalLeanPct, lean: !segFatMode)
                segPctMini(seg, segFatMode ? scan.segmentalFatPct : scan.segmentalLeanPct, lean: !segFatMode)
              }
            }.frame(maxWidth: .infinity).glassCard()
          }
          // water donut
          if let icw = scan.icwDerived, let ecw = scan.ecwDerived {
            HStack(spacing: 14) {
              WaterDonut(icw: icw, ecw: ecw, ecwTbw: scan.ecwTbw)
              VStack(alignment: .leading, spacing: 3) {
                Text(L("Body water")).font(.caption).foregroundStyle(.secondary)
                Text(String(format: "ICW %.1f · ECW %.1f L", icw, ecw)).font(.caption2).foregroundStyle(.secondary)
              }; Spacer()
            }.frame(maxWidth: .infinity).glassCard()
          }
          // gauges
          if !gauges.isEmpty {
            VStack(alignment: .leading, spacing: 14) {
              SectionHeader("waveform.path.ecg", "Health markers")
              ForEach(gauges, id: \.0) { t, vt, g in BulletGauge(title: t, valueText: vt, gauge: g) }
            }.frame(maxWidth: .infinity, alignment: .leading).glassCard()
          }
          // every other value
          if !allStats.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
              SectionHeader("list.bullet", "All values")
              StatRow(stats: allStats)
            }.frame(maxWidth: .infinity, alignment: .leading).glassCard()
          }
          // stored photo
          #if canImport(UIKit)
          if !photoDeleted, let b64 = scan.photoJPEG, let data = Data(base64Encoded: b64), let ui = UIImage(data: data) {
            VStack(alignment: .leading, spacing: 8) {
              SectionHeader("photo", "InBody photo")
              Image(uiImage: ui).resizable().scaledToFit().frame(maxWidth: .infinity).clipShape(RoundedRectangle(cornerRadius: 10))
              Button(role: .destructive) { showDeletePhotoConfirm = true } label: {
                Label("Delete stored photo only", systemImage: "trash").font(.caption)
              }.buttonStyle(.plain).foregroundStyle(Brand.low)
            }.frame(maxWidth: .infinity, alignment: .leading).glassCard()
          }
          #endif
        }.padding()
      }.brandCanvas().navigationTitle(L("Scan detail"))
      .toolbar { ToolbarItem(placement: .cancellationAction) { Button(L("Done")) { dismiss() } } }
      .confirmationDialog("Delete stored photo?", isPresented: $showDeletePhotoConfirm, titleVisibility: .visible) {
        Button("Delete stored photo", role: .destructive) {
          ble.deleteBodyScanPhoto(scan.id)
          photoDeleted = true
        }
        Button("Cancel", role: .cancel) {}
      } message: {
        Text("This removes only the retained InBody image. The numeric scan record stays saved.")
      }
    }
  }
  @ViewBuilder func scanHero(_ label: String, _ v: Double?, _ unit: String, _ prevV: Double?, higherBetter: Bool?) -> some View {
    VStack(spacing: 2) {
      Text(v.map { String(format: "%.1f", $0) } ?? "--").font(.title2.weight(.bold)).monospacedDigit()
      Text(unit).font(.caption2).foregroundStyle(.secondary)
      Text(L(label)).font(.caption2).foregroundStyle(.tertiary)
      if let (t, c) = deltaText(prevV, v, "", higherBetter: higherBetter) { Text(t).font(.system(size: 10)).foregroundStyle(c) }
    }.frame(maxWidth: .infinity)
  }
  @ViewBuilder func segPctMini(_ seg: [Double], _ pct: [Double]?, lean: Bool) -> some View {
    let names = ["R arm", "L arm", "Trunk", "R leg", "L leg"]
    let maxV = max(seg.max() ?? 1, 0.1)
    VStack(spacing: 7) {
      ForEach(0..<min(5, seg.count), id: \.self) { i in
        let p = pct.flatMap { $0.count == 5 ? $0[i] : nil }
        VStack(spacing: 2) {
          HStack(spacing: 4) {
            Text(L(names[i])).font(.system(size: 10)).foregroundStyle(.secondary); Spacer()
            Text(String(format: "%.1fkg", seg[i])).font(.system(size: 10)).foregroundStyle(.secondary)
            if let p = p {
              let col: Color = lean ? (p >= 100 ? Brand.high : (p >= 90 ? Brand.mid : Brand.low)) : (p <= 100 ? Brand.high : (p <= 115 ? Brand.mid : Brand.low))
              Text(String(format: "%.0f%%", p)).font(.system(size: 10, weight: .medium)).foregroundStyle(col)
            }
          }
          GeometryReader { g in
            ZStack(alignment: .leading) {
              RoundedRectangle(cornerRadius: 3).fill(Color.white.opacity(0.06)).frame(height: 6)
              RoundedRectangle(cornerRadius: 3).fill(Brand.accent).frame(width: max(3, g.size.width * CGFloat(seg[i] / maxV)), height: 6)
            }
          }.frame(height: 6)
        }
      }
    }
  }
}

#if canImport(UIKit)
/// Phase 9 — side-by-side InBody-sheet comparison (older vs newer) so the user can eyeball progress across scans.
struct PhotoCompareView: View {
  let older: BodyScan; let newer: BodyScan
  @Environment(\.dismiss) private var dismiss
  private func img(_ s: BodyScan) -> UIImage? { s.photoJPEG.flatMap { Data(base64Encoded: $0) }.flatMap { UIImage(data: $0) } }
  @ViewBuilder private func pane(_ s: BodyScan, _ tag: String) -> some View {
    VStack(spacing: 6) {
      Text(tag + " · " + prettyDay(ymdString(Date(timeIntervalSince1970: s.ts)))).font(.caption).foregroundStyle(.white.opacity(0.8))
      if let ui = img(s) { Image(uiImage: ui).resizable().scaledToFit().frame(maxWidth: .infinity) }
    }
  }
  var body: some View {
    ZStack(alignment: .top) {
      Color.black.ignoresSafeArea()
      ScrollView { HStack(alignment: .top, spacing: 8) { pane(older, L("Then")); pane(newer, L("Now")) }.padding(.top, 54).padding(8) }
      HStack { Spacer(); Button { dismiss() } label: { Image(systemName: "xmark.circle.fill").font(.title2).foregroundStyle(.white.opacity(0.9)) } }.padding()
    }
  }
}
#endif

// MARK: - ⑤ METRIC DETAIL
public enum MetricKind { case hr, rhr, hrv, sdnn, stress, resp, temp, vo2, ctl, atl, tsb, strain, steps, kcal, recovery, weight, spo2, readiness }
struct MetricDetailView: View {
  @ObservedObject var ble: WhoopBLE
  @ObservedObject private var loc = Loc.shared
  @State private var showWeight = false
  let metric: MetricKind
  /// Metrics that are genuinely unavailable until enough history accrues (vs ones with a live value on day 1).
  var readyMetric: ReadyMetric? {
    switch "\(metric)" {
    case "recovery": return .recovery; case "sleep": return .sleepScore; case "vo2": return .vo2max
    case "ctl": return .ctl; case "atl": return .atl; case "tsb": return .tsb
    case "hrv": return .hrvBaseline; case "rhr": return .rhrBaseline
    case "temp": return .tempBaseline; case "resp": return .respBaseline
    default: return nil
    }
  }
  /// Skeleton placeholder for a daily chart that needs ≥2 days of history (strain/steps/kcal trends) — keeps the
  /// card footprint + says how many days until it draws, instead of leaving a blank gap.
  @ViewBuilder func dailySkeleton(_ icon: String, _ title: String, _ count: Int) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      SectionHeader(icon, title)
      SkeletonChart(remaining: max(1, 2 - count), unit: "days")
    }.frame(maxWidth: .infinity, alignment: .leading).glassCard()
  }
  var body: some View {
    let h = ble.historyDays
    let (title, value, pts): (String, String, [Double]) = info(h)
    let tint: Color = metric == .recovery ? Brand.high : (metric == .strain ? Brand.strain : Brand.accent)
    let bars = [MetricKind.strain, .steps, .kcal].contains(metric)        // discrete daily magnitude → bars
    let coachP = String(format: L("Walk me through my %@ — what's driving the trend and what should I do about it?"), L(title))
    ScrollView {
      VStack(spacing: 16) {
        VStack(spacing: 4) {
          Text(value).font(.system(size: 44, weight: .bold, design: .rounded))
          Text(L(title)).font(.subheadline).foregroundStyle(.secondary)
        }.frame(maxWidth: .infinity).glassCard()
        .overlay(alignment: .topTrailing) { InfoButton(key: "\(metric)").padding(14) }
        if ["hrv", "rhr", "recovery", "strain", "sleep", "vo2", "temp", "resp", "tsb", "weight", "steps", "kcal", "spo2", "readiness"].contains("\(metric)") {
          SummaryCardView(ble: ble, key: "\(metric)")
        }
        GuideCard(key: "\(metric)")
        if metric == .recovery {
          VStack(alignment: .leading, spacing: 8) {
            SectionHeader(Sym.recovery, "Contributors")
            if let c = ble.recoveryContributors() {                  // data-driven: actual boost/drag tonight
              ContribBars(items: c.map { ($0.key, $0.weighted) })
              if let drag = c.filter({ $0.weighted < -0.05 }).min(by: { $0.weighted < $1.weighted }) {
                Text(L("Dragging today: ") + drag.key + String(format: " (z %.1f)", drag.z))
                  .font(.caption2).foregroundStyle(Brand.low)
              } else if let boost = c.max(by: { $0.weighted < $1.weighted }), boost.weighted > 0.05 {
                Text(L("Lifting today: ") + boost.key + String(format: " (z %.1f)", boost.z))
                  .font(.caption2).foregroundStyle(Brand.high)
              }
            } else {
              ContribBars(items: [("HRV", 0.55), ("RHR", -0.20), ("Resp", -0.10), ("Sleep", 0.15)])
              Text(L("Showing model weights — nightly data will personalize this."))
                .font(.caption2).foregroundStyle(.tertiary)
            }
          }.glassCard()
        }
        if metric == .recovery, let res = ble.live.resilience, let lvl = ble.live.resilienceLevel {
          let rc: Color = res >= 65 ? Brand.high : (res >= 50 ? Brand.mid : Brand.low)
          VStack(alignment: .leading, spacing: 8) {
            SectionHeader(Sym.recovery, "Resilience (14-day)")
            HStack {
              Text(L(lvl)).font(.title3.weight(.bold)).foregroundStyle(rc)
              Spacer(); Text(String(format: "%.0f", res)).font(.title3.weight(.bold)).foregroundStyle(rc)
            }
            GeometryReader { g in
              ZStack(alignment: .leading) {
                Capsule().fill(Brand.hairline).frame(height: 6)
                Capsule().fill(rc).frame(width: g.size.width * CGFloat(res / 100), height: 6)
              }
            }.frame(height: 6)
            Text(L("Your 14-day balance of stress and recovery — how robustly you bounce back (Oura-style)."))
              .font(.caption2).foregroundStyle(.secondary)
          }.glassCard()
        }
        if metric == .strain {                                   // Tier 3: Firstbeat-style training effect + recovery time
          let rec = ble.recovery?.recovery ?? ble.historyDays.last?.recovery ?? 50
          let hrs = Physiology.recoveryHours(strain: ble.todayStrain, recovery: rec)
          VStack(alignment: .leading, spacing: 6) {
            SectionHeader(Sym.strainIcon, "Training Effect")
            HStack {
              Text(L(Physiology.trainingEffect(strain: ble.todayStrain))).font(.title3.weight(.bold)).foregroundStyle(Brand.strain)
              Spacer(); Text(String(format: L("Recovery time ~%.0f h"), hrs)).font(.caption).foregroundStyle(.secondary)
            }
            Text(L("Estimated training effect and time to bounce back from today's load (Firstbeat-style)."))
              .font(.caption2).foregroundStyle(.secondary)
          }.glassCard()
        }
        // primary chart, chosen by what the metric is (bars for events, line+band for trends)
        if let rm = readyMetric, ble.isLocked(rm) {                  // skeleton chart until this metric has enough history
          VStack(alignment: .leading, spacing: 8) {
            SectionHeader(Sym.trends, L(title))
            SkeletonChart(remaining: ble.lockRemaining(rm), unit: rm.unit.rawValue)
          }.frame(maxWidth: .infinity, alignment: .leading).glassCard()
        } else if metric == .kcal {
          CaloriesPanel(ble: ble)                                          // C1-C6: active/resting/total, EPOC, rates, balance
          let totals = h.series(\.kcal)
          if totals.count > 1 {
            ChartCoachCard(icon: Sym.calories, title: "Daily energy", prompt: coachP) {
              StackedCalories(totals: totals, bmr: ble.profile.bmr) }
          } else { dailySkeleton(Sym.calories, "Daily energy", totals.count) }
        } else if metric == .steps {
          let s = h.compactMap { $0.steps.map(Double.init) }
          if s.count > 1 { ChartCoachCard(icon: Sym.steps, title: "Daily steps", prompt: coachP) {
            DailyBars(points: s, tint: Brand.accent) } }
          else { dailySkeleton(Sym.steps, "Daily steps", s.count) }
        } else if metric == .strain {
          if pts.count > 1 { ChartCoachCard(icon: Sym.strainIcon, title: "Daily strain", prompt: coachP) {
            DailyBars(points: pts, tint: Brand.strain) } }
          else { dailySkeleton(Sym.strainIcon, "Daily strain", pts.count) }
        } else if pts.count > 1 {
          let control = [.hrv, .rhr, .temp].contains(metric)
          let crossover = [.hrv, .rhr].contains(metric)
          let cusum = [.hrv, .rhr, .temp].contains(metric)
          ChartCoachCard(prompt: coachP) {
            DetailTrendChart(title: title, points: pts, tint: tint, control: control, crossover: crossover, cusum: cusum) }
        } else if [.sdnn, .readiness].contains(metric) {            // daily-trend metric, not yet enough days → skeleton
          dailySkeleton(Sym.trends, title, pts.count)
        } else if metric == .stress {                               // live intraday → empty-state, not a day-skeleton
          EmptyHint(icon: "wave.3.right", text: "Streams live while you wear the strap — connect to see today's trend.")
        } else if metric == .weight {                               // manual entry → prompt to log
          Button { showWeight = true } label: {
            EmptyHint(icon: "plus.circle", text: "Tap to log your weight — used for BMI, calories and the trend.")
          }.buttonStyle(.plain)
        }
        if pts.count > 1 && !bars {
          StatRow(stats: [("min", f(pts.min())), ("avg", f(pts.reduce(0,+)/Double(pts.count))),
                          ("max", f(pts.max())), ("CV%", String(format: "%.0f", cv(pts) * 100))]).glassCard()
        }
        // metric-specific extras
        if metric == .temp && pts.count > 1 { DeltaBars(points: pts, unit: "°").glassCard() }
        if metric == .rhr, let v = h.last?.rhr {
          VStack(alignment: .leading, spacing: 8) { SectionHeader(Sym.rhr, "Where you sit")
            BulletChart(value: v, lo: 40, hi: 100,
              bands: [(40, 60, Brand.high), (60, 80, Brand.mid), (80, 100, Brand.low)]) }.glassCard()
        }
        if metric == .vo2, let v = ble.live.vo2max {                  // VO₂max: button only when there's a value
          ChartCoachCard(icon: Sym.vo2, title: "Fitness band", prompt: coachP) {
            BulletChart(value: v, lo: 20, hi: 70,
              bands: [(20, 38, Brand.low), (38, 48, Brand.mid), (48, 70, Brand.high)]) }
        }
        if metric == .recovery && pts.count > 1 {
          ColorTIRBar(recoveries: pts).glassCard()
          VStack(alignment: .leading, spacing: 8) { SectionHeader(Sym.recovery, "Consistency (last 35 days)")
            CalendarHeatmap(values: pts) { Brand.recovery($0) } }.glassCard()
        }
        if metric == .hrv && pts.count > 1 { LagScatter(series: pts, label: "HRV night-to-night (RMSSD)").glassCard() }
        let ctx = HealthContext.read(h, thai: Loc.shared.lang == .th)        // cross-metric synthesis
        if metric == .spo2 {
          if let sp = h.last?.spo2Trend, sp.count > 1 {               // SpO₂: button only when a night's trend exists
            ChartCoachCard(icon: Sym.spo2, title: "Last night", prompt: coachP) {
              VStack(alignment: .leading, spacing: 8) {
                DetailTrendChart(title: "Relative index (100 = baseline)", points: sp, tint: Brand.accent)
                Text(L("Relative — not a clinical %. Dips may indicate desaturation; verify with an oximeter."))
                  .font(.caption2).foregroundStyle(.tertiary)
              }
            }
            ChartReadingView(series: sp, higherBetter: nil, metricKey: "spo2", unit: .overnight,
                             onRefresh: { ble.refreshMetrics() })
          } else if ble.spo2LiveSeries.count > 1 {                   // live in-session trend until the overnight one is built
            VStack(alignment: .leading, spacing: 8) {
              SectionHeader(Sym.spo2, "Live SpO₂ (rel)")
              DetailTrendChart(title: L("Relative index (100 = baseline)"), points: ble.spo2LiveSeries, tint: Brand.accent,
                baseline: 100,
                yDomain: (min(ble.spo2LiveSeries.min() ?? 100, 100) - 1)...(max(ble.spo2LiveSeries.max() ?? 100, 100) + 1))
              Text(L("Relative — not a clinical %. Sits near 100 when stable; dips flag possible desaturation. Overnight trend appears after a night's wear."))
                .font(.caption2).foregroundStyle(.tertiary)
            }.glassCard()
          } else {
            EmptyHint(icon: "wave.3.right", text: ble.bleLabModeEnabled
              ? "Keep the strap worn and connected — the relative SpO₂ trend builds while it streams (best overnight). Relative index, not a clinical %."
              : "SpO₂ needs the optical stream, which is off. Turn on \"Enable live-device writes\" in Settings → Lab tools, then wear the strap. Relative index, not a clinical %.")
          }
        }
        if metric == .temp && ble.tempSeries.count > 1 {                      // live intraday temp (daily history fills in over days)
          VStack(alignment: .leading, spacing: 8) {
            SectionHeader(Sym.temp, "Live skin temp")
            DetailTrendChart(title: L("Live skin temp (°C)"), points: ble.tempSeries, tint: Brand.accent)
          }.glassCard()
        }
        if metric == .hr && ble.hrSeries.count > 1 {                          // HR has no daily series → read the live trend
          VStack(alignment: .leading, spacing: 8) {
            SectionHeader(Sym.heart, "Heart Rate")
            DetailTrendChart(title: L("Live HR"), points: ble.hrSeries, tint: Brand.accent)
          }.glassCard()
          ChartReadingView(series: ble.hrSeries, higherBetter: nil, metricKey: "hr", unit: .live,
                           onRefresh: { ble.refreshMetrics() }, cross: ctx)
        } else if metric == .hr {
          EmptyHint(icon: "wave.3.right", text: "Streams live while you wear the strap — connect to see today's trend.")
        }
        // "reads the chart" for this metric (condition: chart narration)
        let readSeries: [Double] = metric == .steps ? h.compactMap { $0.steps.map(Double.init) }
                                 : (metric == .kcal ? h.series(\.kcal) : pts)
        let upMetrics: [MetricKind] = [.hrv, .recovery, .vo2, .steps, .readiness]
        let downMetrics: [MetricKind] = [.rhr, .stress, .resp, .temp]
        let higher: Bool? = upMetrics.contains(metric) ? true : (downMetrics.contains(metric) ? false : nil)
        let crossMetrics: [MetricKind] = [.hrv, .rhr, .temp, .resp, .recovery]
        if readSeries.count >= 4 {
          ChartReadingView(series: readSeries, higherBetter: higher, metricKey: "\(metric)", unit: .day,
                           onRefresh: { ble.refreshMetrics() }, cross: crossMetrics.contains(metric) ? ctx : nil)
        }
      }.padding()
    }.navigationTitle(L(title)).brandCanvas()
    .sheet(isPresented: $showWeight) { WeightEntrySheet(ble: ble) }
  }
  func f(_ v: Double?) -> String { v.map { String(format: "%.0f", $0) } ?? "--" }
  func cv(_ a: [Double]) -> Double { let m = a.reduce(0,+)/Double(a.count); guard m != 0 else { return 0 }
    let sd = (a.map { ($0-m)*($0-m) }.reduce(0,+)/Double(a.count)).squareRoot(); return sd/m }
  func info(_ h: [DailyRecord]) -> (String, String, [Double]) {
    switch metric {
    case .hr: return ("Heart Rate", ble.live.hr.map { "\($0)" } ?? "--", [])
    case .rhr: return ("Resting HR", h.last?.rhr.map { String(format: "%.0f", $0) } ?? "--", h.series(\.rhr))
    case .hrv: return ("HRV (RMSSD)", ble.live.rmssd.map { String(format: "%.0f", $0) } ?? "--", h.rmssd)
    case .sdnn: return ("SDNN", ble.live.sdnn.map { String(format: "%.0f", $0) } ?? "--", h.series(\.sdnn))
    case .stress: return ("Stress", String(format: "%.1f/3 %@", ble.live.stressLevel, ble.live.stressLabel), [])
    case .resp: return ("Respiratory", h.last?.resp.map { String(format: "%.1f", $0) } ?? "--", h.series(\.resp))
    case .temp: return ("Skin Temp", ble.live.tempC.map { String(format: "%.2f", $0) } ?? "--", h.series(\.skinTemp))
    case .vo2: return ("VO₂max", ble.live.vo2max.map { String(format: "%.1f", $0) } ?? "--", [])
    case .ctl: return ("Fitness (CTL)", ble.live.ctl.map { String(format: "%.1f", $0) } ?? "--", Scores.performanceModel(dailyLoads: h.series(\.dayStrain)).map(\.ctl))
    case .atl: return ("Fatigue (ATL)", ble.live.atl.map { String(format: "%.1f", $0) } ?? "--", Scores.performanceModel(dailyLoads: h.series(\.dayStrain)).map(\.atl))
    case .tsb: return ("Form (TSB)", ble.live.tsb.map { String(format: "%+.1f", $0) } ?? "--", Scores.performanceModel(dailyLoads: h.series(\.dayStrain)).map(\.tsb))
    case .strain: return ("Day Strain", String(format: "%.1f", ble.todayStrain), h.series(\.dayStrain))
    case .steps: return ("Steps", "\(ble.todaySteps)", [])   // durable (matches the Today/Vitals cards)
    case .kcal: return ("Calories", String(format: "%.0f", ble.burnedToday), [])
    case .recovery: return ("Recovery", ble.recovery?.recovery.map { "\(Int($0))" } ?? "--", h.series(\.recovery))
    case .weight:
      let w = h.compactMap { $0.weight }.last
      return ("Weight", w.map { String(format: "%.1f kg", $0) } ?? "--", h.series(\.weight))
    case .spo2:
      return ("SpO₂ trend (rel)", ble.live.spo2.map { String(format: "%.0f", $0) } ?? "--", [])
    case .readiness:
      return ("Readiness", ble.live.readiness.map { String(format: "%.0f", $0) } ?? "--", h.series(\.readiness))
    }
  }
}

// MARK: - ③ TRENDS
struct TrendsView: View {
  @ObservedObject var ble: WhoopBLE
  @ObservedObject private var loc = Loc.shared
  var body: some View {
    let h = ble.historyDays
    let loads = Scores.performanceModel(dailyLoads: h.series(\.dayStrain))
    ScrollView {
      VStack(spacing: 16) {
        VStack(alignment: .leading, spacing: 8) {
          HStack { SectionHeader(Sym.fitness, "Fitness / Fatigue / Form (PMC)"); InfoButton(key: "pmc") }
          if ble.isLocked(.trends) {
            SkeletonChart(remaining: ble.lockRemaining(.trends), unit: ReadyMetric.trends.unit.rawValue)
          } else {
            Chart {
              ForEach(Array(loads.enumerated()), id: \.offset) { i, ld in
                LineMark(x: .value("d", i), y: .value("v", ld.ctl), series: .value("s", "Fitness")).foregroundStyle(Brand.high)
                LineMark(x: .value("d", i), y: .value("v", ld.atl), series: .value("s", "Fatigue")).foregroundStyle(Brand.mid)
                LineMark(x: .value("d", i), y: .value("v", ld.tsb), series: .value("s", "Form")).foregroundStyle(Brand.strain)
              }
            }.frame(height: 170).chartXAxis(.hidden)
          }
          if !ble.isLocked(.trends), loads.count > 1 {                 // coach button INSIDE the PMC card
            Divider().overlay(Color.white.opacity(0.08))
            AskCoachButton(prompt: L("Read my fitness, fatigue and form (PMC) trend — am I building fitness or heading toward burnout?")) {
              Chart {
                ForEach(Array(loads.enumerated()), id: \.offset) { i, ld in
                  LineMark(x: .value("d", i), y: .value("v", ld.ctl), series: .value("s", "Fitness")).foregroundStyle(Brand.high)
                  LineMark(x: .value("d", i), y: .value("v", ld.atl), series: .value("s", "Fatigue")).foregroundStyle(Brand.mid)
                  LineMark(x: .value("d", i), y: .value("v", ld.tsb), series: .value("s", "Form")).foregroundStyle(Brand.strain)
                }
              }.frame(height: 170).chartXAxis(.hidden)
            }
          }
        }.glassCard()
        GuideCard(key: "pmc")
        if loads.count >= 4 {
          ChartReadingView(series: loads.map { $0.tsb }, higherBetter: nil, metricKey: "tsb", unit: .day)
        }
        if ble.isLocked(.trends) {
          VStack(alignment: .leading, spacing: 8) {
            SectionHeader(Sym.recovery, "Recovery")
            SkeletonChart(remaining: ble.lockRemaining(.trends), unit: ReadyMetric.trends.unit.rawValue)
          }.frame(maxWidth: .infinity, alignment: .leading).glassCard()
        } else if h.series(\.recovery).count >= 3 {
          ChartCoachCard(prompt: L("How's my recovery trending over time, and what should I change?")) {
            TrendChartView(title: "Recovery", points: h.series(\.recovery), tint: Brand.high)
          }
        } else {
          VStack(alignment: .leading, spacing: 8) {
            SectionHeader(Sym.recovery, "Recovery")
            RecoveryBuildingHint(nights: ble.recoveryNightsCaptured)
          }.frame(maxWidth: .infinity, alignment: .leading).glassCard()
        }
        if h.series(\.recovery).count >= 4 {
          ChartReadingView(series: h.series(\.recovery), higherBetter: true, metricKey: "recovery", unit: .day,
                           cross: HealthContext.read(h, thai: Loc.shared.lang == .th))
        }
        VStack(alignment: .leading, spacing: 8) {
          HStack { SectionHeader(Sym.bolt, "Strain × Recovery"); InfoButton(key: "scatter") }
          if ble.isLocked(.trends) {
            SkeletonChart(remaining: ble.lockRemaining(.trends), unit: ReadyMetric.trends.unit.rawValue)
          } else {
            Chart(Array(h.suffix(30)), id: \.date) { r in
              if let rec = r.recovery {
                PointMark(x: .value("Recovery", rec), y: .value("Strain", r.dayStrain)).foregroundStyle(Brand.recovery(rec))
              }
            }.frame(height: 170)
          }
          let pairs = h.suffix(30).compactMap { r -> (Double, Double)? in r.recovery.map { ($0, r.dayStrain) } }
          if pairs.count >= 6 {
            let rr = Indicators.pearson(pairs.map { $0.0 }, pairs.map { $0.1 })
            let txt = rr > 0.3 ? L("You tend to push harder on higher-recovery days — good listening to your body.")
                    : (rr < -0.3 ? L("You strain more on LOW-recovery days — consider easing on red days.")
                    : L("No strong link — your strain is driven more by schedule than by recovery."))
            HStack(alignment: .top, spacing: 6) {
              Image(systemName: "point.3.connected.trianglepath.dotted").font(.caption).foregroundStyle(Brand.accent)
              VStack(alignment: .leading, spacing: 2) {
                Text(String(format: L("Correlation r = %.2f"), rr)).font(.caption.weight(.semibold))
                Text(txt).font(.caption2).foregroundStyle(.secondary)
              }
            }
          }
          GuideCard(key: "scatter")
        }.glassCard()
        let recs = Analytics.records(ble.historyStore)
        VStack(alignment: .leading, spacing: 10) {
          SectionHeader(Sym.bolt, "Records")
          recordRow("Max strain", recs.maxStrain.map { String(format: "%.1f", $0) })
          recordRow("Lowest RHR", recs.lowestRHR.map { String(format: "%.0f bpm", $0) })
          recordRow("Highest HRV", recs.highestHRV.map { String(format: "%.0f ms", $0) })
          recordRow("Best sleep", recs.bestSleep.map { "\(Int($0))" })
          recordRow("Most steps", recs.mostSteps.map { String(format: "%.0f", $0) })
        }.frame(maxWidth: .infinity, alignment: .leading).glassCard()
        let deltas = Analytics.weeklyDeltas(ble.historyStore)
        if !deltas.isEmpty {
          VStack(alignment: .leading, spacing: 10) {
            SectionHeader(Sym.trends, "This week vs last")
            ForEach(deltas) { d in
              HStack {
                Text(d.label).foregroundStyle(.secondary); Spacer()
                Text(String(format: "%.1f", d.now)).font(.system(.body, design: .rounded).weight(.semibold)).monospacedDigit()
                Image(systemName: d.delta >= 0 ? "arrow.up.right" : "arrow.down.right")
                  .font(.caption2).foregroundStyle(d.delta >= 0 ? Brand.high : Brand.low)
              }
            }
          }.glassCard()
        }
      }.padding()
    }.navigationTitle(L("Trends"))
    .refreshable { ble.refreshLoadNow() }                        // pull-to-refresh
    .onAppear { ble.refreshLoadNow() }                           // auto-refresh when the tab appears
  }
  func recordRow(_ label: String, _ value: String?) -> some View {
    HStack {
      Text(label).foregroundStyle(.secondary); Spacer()
      Text(value ?? "--").font(.system(.body, design: .rounded).weight(.semibold)).monospacedDigit()
    }
  }
}

// MARK: - ④ COACH
/// Shown in place of a recovery chart while the score is still warming up — makes a sparse-recovery card read as
/// "building (N of 7 nights)" instead of looking broken. (Recovery needs ≥7 nights of overnight HRV+RHR.)
struct RecoveryBuildingHint: View {
  let nights: Int
  var body: some View {
    HStack(spacing: 8) {
      Image(systemName: "hourglass").foregroundStyle(Brand.accent)
      VStack(alignment: .leading, spacing: 2) {
        Text(String(format: L("Recovery builds after 7 nights of overnight HRV — %d of 7 captured."), nights))
          .font(.caption.weight(.semibold))
        Text(L("Wear the strap overnight (lab mode on) so it captures HRV each night; the trend fills in from here."))
          .font(.caption2).foregroundStyle(.secondary)
      }
      Spacer(minLength: 0)
    }.frame(maxWidth: .infinity, alignment: .leading).padding(12)
      .background(Brand.accent.opacity(0.10), in: RoundedRectangle(cornerRadius: 14))
  }
}

struct CoachView: View {
  @ObservedObject var ble: WhoopBLE
  @ObservedObject private var loc = Loc.shared
  @ObservedObject private var router = AppRouter.shared
  func icon(_ k: Insight.Kind) -> String {
    switch k { case .recovery: return Sym.recovery; case .strain: return Sym.strainIcon
    case .sleep: return Sym.sleep; case .form: return Sym.fitness; case .general: return Sym.coach }
  }
  var body: some View {
    ScrollView {
      VStack(spacing: 14) {
        askCoachCard()
        healthWatchCard()        // alert / all-clear strip
        readinessCard()          // ScoreRing + what's-driving-it contributors
        coachingInsights()       // rule-based text tips
        recoveryTrendCard()      // 30-day recovery + baseline band
        trainingBalanceCard()    // PMC (CTL/ATL) + ACWR injury-risk gauge
        sleepConsistencyCard()   // 7-night sleep bars + debt + regularity
        strainRecoveryCard()     // do you push on green days? (scatter)
        recoverySpeedCard()      // recovery-index trend + resilience
        behaviorImpactsCard()    // which habits move YOUR recovery (Journal input lives in the chat sheet now)
        weeklyReportCard()       // this week vs last
        heatmapCard()            // consistency calendar
      }.padding()
    }.navigationTitle(L("Coach"))
    .navigationDestination(isPresented: $router.openChat) { ChatView(ble: ble) }   // deep-link from a notification tap
    .refreshable { ble.refreshLoadNow() }
    .onAppear { ble.refreshLoadNow() }
  }

  // MARK: - cards

  @ViewBuilder func askCoachCard() -> some View {
    if ble.llmConfig.hasKey {
      NavigationLink { ChatView(ble: ble) } label: {
        HStack { Label(L("Ask the coach"), systemImage: Sym.coach); Spacer()
          Image(systemName: Sym.chevron).foregroundStyle(.tertiary) }.glassCard(18)
      }.buttonStyle(.plain)
    } else {                                                  // no API key → locked; tap routes to the API-key section
      Button { AppRouter.shared.openSettingsToAI() } label: {
        VStack(alignment: .leading, spacing: 4) {
          HStack { Label(L("Ask the coach"), systemImage: Sym.coach); Spacer()
            Image(systemName: "lock.fill").foregroundStyle(.secondary) }
          Text(L("Add an API key in Settings to chat with the AI coach.")).font(.caption2).foregroundStyle(.secondary)
        }.glassCard(18)
      }.buttonStyle(.plain)
    }
  }

  @ViewBuilder func healthWatchCard() -> some View {
    let alert = ble.live.alerts.first { $0.severity != .info } ?? ble.live.alerts.first
    let c = alert.map { Brand.severity($0.severity) } ?? Brand.high
    let msg = alert?.message ?? L("No red flags — your baselines look normal.")
    let warn = alert.map { $0.severity != .info } ?? false
    HStack(spacing: 10) {
      Image(systemName: warn ? "exclamationmark.triangle.fill" : "checkmark.seal.fill").foregroundStyle(c)
      Text(msg).font(.caption).foregroundStyle(.primary); Spacer(minLength: 0)
    }.frame(maxWidth: .infinity, alignment: .leading).padding(13)
      .background(c.opacity(0.12), in: RoundedRectangle(cornerRadius: 16))
      .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(c.opacity(0.30), lineWidth: 1))
  }

  @ViewBuilder func readinessCard() -> some View {
    VStack(alignment: .leading, spacing: 10) {
      SectionHeader(Sym.recovery, "Today's readiness")
      if ble.isLocked(.recovery) {
        LockedCard(metric: .recovery, remaining: ble.lockRemaining(.recovery))
      } else if let rec = ble.recovery?.recovery ?? ble.historyDays.last?.recovery {   // fall back to last night
        HStack(spacing: 14) {
          ScoreRing(score: rec, color: Brand.recovery(rec))
          VStack(alignment: .leading, spacing: 7) {
            Text(L("What's driving it")).font(.caption2).foregroundStyle(.tertiary)
            if let cs = ble.recoveryContributors(), !cs.isEmpty {
              let maxAbs = max(0.3, cs.map { abs($0.weighted) }.max() ?? 0.3)
              ForEach(cs, id: \.key) { c in divBar(c.key, c.weighted, maxAbs, valueText: String(format: "z %+.1f", c.z)) }
            } else {
              Text(L("Wear the strap overnight to see what's driving your recovery.")).font(.caption2).foregroundStyle(.secondary)
            }
          }
          Spacer(minLength: 0)
        }
      } else {
        Text(L("Recovery appears after your first finalized night.")).font(.caption2).foregroundStyle(.secondary)
      }
    }.frame(maxWidth: .infinity, alignment: .leading).glassCard()
  }

  @ViewBuilder func coachingInsights() -> some View {
    let insights = InsightEngine.daily(recovery: ble.recovery?.recovery, tsb: ble.live.tsb,
      sleepScore: ble.historyDays.last?.sleepScore, sleepDebt: ble.live.sleepDebt)
    if !ble.isLocked(.recovery) && !insights.isEmpty {
      ForEach(insights.indices, id: \.self) { i in InsightCard(icon: icon(insights[i].kind), text: insights[i].text) }
    }
  }

  @ViewBuilder func recoveryTrendCard() -> some View {
    let s = Array(ble.historyDays.series(\.recovery).suffix(30))
    if CoachCards.isPopulated(.recoveryTrend, history: ble.historyStore, acwr: ble.live.acwr) {
      VStack(alignment: .leading, spacing: 8) {
        SectionHeader(Sym.trends, "Recovery trend")
        DetailTrendChart(title: L("Recovery — last 30 days (band = your normal)"), points: s, tint: Brand.high, control: true)
      }.frame(maxWidth: .infinity, alignment: .leading).glassCard()
    } else {
      VStack(alignment: .leading, spacing: 8) {
        SectionHeader(Sym.trends, "Recovery trend")
        RecoveryBuildingHint(nights: ble.recoveryNightsCaptured)
      }.frame(maxWidth: .infinity, alignment: .leading).glassCard()
    }
  }

  @ViewBuilder func trainingBalanceCard() -> some View {
    let model = Scores.performanceModel(dailyLoads: ble.historyDays.series(\.dayStrain))
    let l = ble.live
    if CoachCards.isPopulated(.trainingBalance, history: ble.historyStore, acwr: l.acwr) {
      VStack(alignment: .leading, spacing: 10) {
        SectionHeader(Sym.fitness, "Training balance")
        if model.count > 1 {
          LoadTrendChart(ctl: model.map(\.ctl), atl: model.map(\.atl))
          HStack(spacing: 12) {
            legendDot(Brand.high, L("Fitness")); legendDot(Brand.mid, L("Fatigue")); Spacer()
            Text(l.tsb.map { String(format: L("Form %+.0f"), $0) } ?? "").font(.caption2).foregroundStyle(.tertiary)
          }
        }
        if let acwr = l.acwr {
          Text(L("Injury risk (ACWR)")).font(.caption).foregroundStyle(.secondary)
          BulletChart(value: acwr, lo: 0, hi: 2, bands: [(0, 0.8, Brand.mid), (0.8, 1.3, Brand.high), (1.3, 2, Brand.low)], target: 1.0)
          Text(acwr > 1.5 ? L("Above 1.5 — high injury-risk zone; ease off.")
            : (acwr < 0.8 ? L("Below 0.8 — detraining; you can add load.") : L("In the safe 0.8–1.3 zone."))).font(.caption2).foregroundStyle(.tertiary)
        }
      }.frame(maxWidth: .infinity, alignment: .leading).glassCard()
    }
  }

  @ViewBuilder func sleepConsistencyCard() -> some View {
    let last7 = Array(ble.historyDays.suffix(7))
    let tst = last7.map { Double(($0.deep ?? 0) + ($0.rem ?? 0) + ($0.light ?? 0)) / 60 }
    VStack(alignment: .leading, spacing: 10) {
      SectionHeader(Sym.sleep, "Sleep consistency")
      if CoachCards.isPopulated(.sleepConsistency, history: ble.historyStore, acwr: ble.live.acwr) {
        DailyBars(points: tst, tint: Brand.accent)
        HStack(spacing: 10) {
          stat(L("Sleep debt"), String(format: "%.1f h", ble.live.sleepDebt))
          if let sri = ble.live.sri { stat(L("Regularity"), String(format: "%.0f", sri)) }
          stat(L("Avg sleep"), String(format: "%.1f h", tst.reduce(0, +) / Double(max(1, tst.count))))
        }
      } else {
        Text(L("Sleep stages fill in after finalized nights — wear the strap overnight.")).font(.caption2).foregroundStyle(.secondary)
      }
    }.frame(maxWidth: .infinity, alignment: .leading).glassCard()
  }

  @ViewBuilder func strainRecoveryCard() -> some View {
    let pairs = ble.historyDays.compactMap { d -> (Double, Double)? in d.recovery.map { ($0, d.dayStrain) } }
    VStack(alignment: .leading, spacing: 8) {
      SectionHeader(Sym.strainIcon, "Strain vs recovery")
      if CoachCards.isPopulated(.strainVsRecovery, history: ble.historyStore, acwr: ble.live.acwr) {
        Chart(Array(pairs.enumerated()), id: \.offset) { _, p in
          PointMark(x: .value("Recovery", p.0), y: .value("Strain", p.1)).foregroundStyle(Brand.accent.opacity(0.7)).symbolSize(40)
        }.frame(height: 130).chartXAxisLabel(L("Recovery")).chartYAxisLabel(L("Strain"))
        Text(L("Pushing harder on green-recovery days = listening to your body.")).font(.caption2).foregroundStyle(.tertiary)
      } else {
        RecoveryBuildingHint(nights: ble.recoveryNightsCaptured)
      }
    }.frame(maxWidth: .infinity, alignment: .leading).glassCard()
  }

  @ViewBuilder func recoverySpeedCard() -> some View {
    let ri = Array(ble.historyDays.compactMap { $0.recoveryIndexScore.map(Double.init) }.suffix(30))
    VStack(alignment: .leading, spacing: 8) {
      SectionHeader(Sym.recovery, "Recovery speed & resilience")
      if CoachCards.isPopulated(.recoverySpeed, history: ble.historyStore, acwr: ble.live.acwr) {
        DailyBars(points: ri, tint: Brand.high)
        HStack(spacing: 10) {
          if let r = ble.live.resilience { stat(L("Resilience"), "\(Int(r))") }
          if let lvl = ble.live.resilienceLevel { stat(L("Level"), L(lvl)) }
          stat(L("Recovery Index"), ri.last.map { String(format: "%.0f", $0) } ?? "--")
        }
      } else {
        Text(L("Recovery-speed history builds over a few nights.")).font(.caption2).foregroundStyle(.secondary)
      }
    }.frame(maxWidth: .infinity, alignment: .leading).glassCard()
  }

  @ViewBuilder func behaviorImpactsCard() -> some View {
    let impacts = ble.behaviorImpacts()
    VStack(alignment: .leading, spacing: 10) {
      SectionHeader(Sym.trends, "Impacts on Recovery")
      if !impacts.isEmpty {
        let maxAbs = max(1, impacts.map { abs($0.d) }.max() ?? 1)
        Text(L("Association, not proof — more logs make it clearer.")).font(.caption2).foregroundStyle(.tertiary)
        ForEach(impacts, id: \.behavior) { im in divBar(im.behavior, im.d, maxAbs, valueText: im.label) }
      } else {
        Text(L("Log a few behaviors above over several days to see what moves your recovery.")).font(.caption2).foregroundStyle(.secondary)
      }
    }.frame(maxWidth: .infinity, alignment: .leading).glassCard()
  }

  @ViewBuilder func weeklyReportCard() -> some View {
    let deltas = Analytics.weeklyDeltas(ble.historyStore)
    if CoachCards.isPopulated(.weeklyReport, history: ble.historyStore, acwr: ble.live.acwr) {
      VStack(alignment: .leading, spacing: 8) {
        SectionHeader(Sym.trends, "This week vs last")
        ForEach(deltas) { d in
          HStack {
            Text(L(d.label)).font(.caption).foregroundStyle(.secondary); Spacer()
            Text(String(format: "%.0f", d.now)).font(.caption.weight(.semibold))
            Text(String(format: "(%+.0f)", d.delta)).font(.caption2).foregroundStyle(d.delta >= 0 ? Brand.high : Brand.low)
          }
        }
      }.frame(maxWidth: .infinity, alignment: .leading).glassCard()
    }
  }

  @ViewBuilder func heatmapCard() -> some View {
    let s = ble.historyDays.series(\.recovery)
    VStack(alignment: .leading, spacing: 10) {
      SectionHeader(Sym.trends, "Consistency (last 35 days)")
      if CoachCards.isPopulated(.heatmap, history: ble.historyStore, acwr: ble.live.acwr) {
        CalendarHeatmap(values: s, colorFor: { Brand.recovery($0) })
        Text(L("Brighter = better recovery that day.")).font(.caption2).foregroundStyle(.tertiary)
      } else {
        RecoveryBuildingHint(nights: ble.recoveryNightsCaptured)
      }
    }.frame(maxWidth: .infinity, alignment: .leading).glassCard()
  }

  // MARK: - small helpers
  func legendDot(_ c: Color, _ t: String) -> some View {
    HStack(spacing: 4) { Circle().fill(c).frame(width: 6, height: 6); Text(t).font(.caption2).foregroundStyle(.secondary) }
  }
  func stat(_ label: String, _ value: String) -> some View {
    VStack(spacing: 2) { Text(value).font(.callout.weight(.semibold)); Text(label).font(.caption2).foregroundStyle(.tertiary) }.frame(maxWidth: .infinity)
  }
  // center-zero diverging bar (left/red = drags, right/green = lifts) — used by contributors + behavior impacts
  func divBar(_ label: String, _ value: Double, _ maxAbs: Double, valueText: String) -> some View {
    let pos = value >= 0
    let mag = min(abs(value), maxAbs) / max(maxAbs, 0.0001)
    return VStack(alignment: .leading, spacing: 3) {
      HStack(spacing: 6) { Text(L(label)).font(.caption2); Spacer(minLength: 4)
        Text(valueText).font(.caption2.weight(.semibold)).foregroundStyle(pos ? Brand.high : Brand.low) }
      GeometryReader { geo in
        let w = geo.size.width; let half = w / 2
        ZStack(alignment: .leading) {
          Capsule().fill(Brand.hairline).frame(height: 5)
          Rectangle().fill(Color.secondary.opacity(0.4)).frame(width: 1, height: 9).offset(x: half)
          Capsule().fill(pos ? Brand.high : Brand.low).frame(width: max(3, half * mag), height: 5).offset(x: pos ? half : half - half * mag)
        }
      }.frame(height: 9)
    }
  }
}

/// Wrapping behavior chips (toggle).
struct FlowChips: View {
  let options: [String]; let selected: Set<String>; let tap: (String) -> Void
  var body: some View {
    LazyVGrid(columns: [GridItem(.adaptive(minimum: 96), spacing: 8)], spacing: 8) {
      ForEach(options, id: \.self) { o in
        let on = selected.contains(o)
        Button { tap(o) } label: {
          Text(o.replacingOccurrences(of: "_", with: " "))
            .font(.caption).padding(.horizontal, 12).padding(.vertical, 7)
            .background(on ? Brand.accent.opacity(0.25) : Color.white.opacity(0.06), in: Capsule())
            .overlay(Capsule().strokeBorder(on ? Brand.accent : Brand.hairline))
        }.buttonStyle(.plain)
      }
    }
  }
}

// MARK: - ⑥ SLEEP DETAIL
// Phase B+C — ONE card: "key moments" (when deep/wake/REM happened) on top + a plain-language summary with
// rule-based keep/improve, plus an on-demand AI tip grounded in tonight's data (hybrid).
struct KeyMomentRow: View {
  @ObservedObject private var loc = Loc.shared
  let moment: SleepArchitecture.KeyMoment
  let startMin: Double, epochMin: Double
  private func clk(_ idx: Int) -> String { let v = ((Int(startMin + Double(idx) * epochMin) % 1440) + 1440) % 1440; return String(format: "%02d:%02d", v / 60, v % 60) }
  var body: some View {
    let meta: (icon: String, color: Color, title: String) = {
      switch moment.kind {
      case .deep: return ("moon.zzz.fill", Brand.sleepLight, "Longest deep block")
      case .rem: return ("brain.head.profile", Brand.sleepREM, "REM-rich window")
      case .awakening: return ("eye.fill", Brand.sleepWake, "Awakening")
      }
    }()
    let dur = max(1, Int((Double(moment.epochs) * epochMin).rounded()))
    return HStack(spacing: 10) {
      Image(systemName: meta.icon).font(.caption).foregroundStyle(meta.color).frame(width: 18)
      Text(L(meta.title)).font(.caption).foregroundStyle(.primary).frame(width: 132, alignment: .leading)
      Spacer()
      Text(moment.kind == .awakening ? "\(clk(moment.startIdx)) · \(dur)m"
                                     : "\(clk(moment.startIdx))–\(clk(moment.endIdx + 1)) · \(dur)m")
        .font(.caption2).foregroundStyle(.secondary)
    }
  }
}

struct SleepInsightCard: View {
  @ObservedObject var ble: WhoopBLE
  @ObservedObject private var loc = Loc.shared
  let rec: DailyRecord
  @State private var aiTip: String? = nil
  @State private var aiLoading = false
  private func adviceRow(_ icon: String, _ color: Color, _ text: String) -> some View {
    HStack(alignment: .top, spacing: 8) {
      Image(systemName: icon).font(.caption).foregroundStyle(color).padding(.top, 1)
      Text(text).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
  }
  var body: some View {
    let hyp = rec.hypnogram ?? []
    let d = rec.deep ?? 0, rm = rec.rem ?? 0, lt = rec.light ?? 0, wk = rec.wake ?? 0
    let cycles = SleepArchitecture.cycles(hyp), awak = SleepArchitecture.awakenings(hyp)
    let tstH = Double(d + rm + lt) / 60
    let insight = SleepNarrative.build(deep: d, rem: rm, light: lt, wake: wk, cycles: cycles,
                                       awakenings: awak, tstH: tstH, needH: ble.live.sleepNeedH ?? 8, age: ble.profile.ageD)
    let moments = SleepArchitecture.keyMoments(hyp)
    return VStack(alignment: .leading, spacing: 12) {
      SectionHeader("lightbulb.fill", "What your sleep means")
      if !moments.isEmpty, let st = rec.hypnoStartMin, let ep = rec.hypnoEpochMin {
        VStack(alignment: .leading, spacing: 7) { ForEach(moments) { KeyMomentRow(moment: $0, startMin: st, epochMin: ep) } }
        Divider().overlay(Color.white.opacity(0.08))
      }
      Text(insight.summary).font(.subheadline).foregroundStyle(.primary).fixedSize(horizontal: false, vertical: true)
      ForEach(insight.keep, id: \.self) { adviceRow("checkmark.circle.fill", Brand.high, $0) }
      ForEach(insight.improve, id: \.self) { adviceRow("arrow.up.right.circle.fill", Brand.mid, $0) }
      Divider().overlay(Color.white.opacity(0.08))
      if let tip = aiTip {
        adviceRow("sparkles", Brand.accent, tip)
      } else if ble.aiEnabled && ble.aiShareHistoryOptIn {
        Button {
          aiLoading = true
          Task { let t = await ble.sleepTip(deep: d, rem: rm, light: lt, wake: wk, cycles: cycles, awakenings: awak, tstH: tstH)
            await MainActor.run { aiTip = t ?? L("AI tip unavailable — check Settings."); aiLoading = false } }
        } label: {
          Label(aiLoading ? L("Thinking…") : L("AI tip for tonight"), systemImage: "sparkles").font(.caption.weight(.semibold))
        }.buttonStyle(.bordered).controlSize(.small).tint(Brand.accent).disabled(aiLoading)
      } else if ble.aiEnabled {
        Text("Turn on Share recent health history in Settings for an AI tip tailored to tonight.").font(.caption2).foregroundStyle(.tertiary)
      } else {
        Text(L("Turn on AI in Settings for a tip tailored to tonight.")).font(.caption2).foregroundStyle(.tertiary)
      }
      Button {                                                        // Phase D: seed the coach chat (draft + graph), don't send
        guard ble.dataUnlocked else { AppRouter.shared.requestSignIn = true; return }   // login gate → sign-in
        guard ble.hasAPIKey else { AppRouter.shared.openSettingsToAI(); return }   // AI not set up → Settings (API-key section)
        let prompt = ble.aiShareHistoryOptIn
          ? L("How was my sleep last night? Here's my hypnogram — what should I keep doing, and what should I improve tonight?")
          : "How should I think about tonight's sleep? If you need my sleep details, tell me to enable Share recent health history in Settings."
        ChatStore.shared.seed(prompt, image: ble.aiShareHistoryOptIn ? hypnogramSnapshot() : nil)
        AppRouter.shared.tab = 4
        DispatchQueue.main.async { AppRouter.shared.openChat = true }  // push the chat screen itself, not just the Coach tab
      } label: {
        Label(!ble.dataUnlocked ? L("Sign in to use the coach") : (ble.hasAPIKey ? L("Ask the coach about tonight") : L("Set up the AI coach")),
              systemImage: ble.dataUnlocked && ble.hasAPIKey ? "message.fill" : "lock.fill").font(.caption2)
      }.buttonStyle(.plain).foregroundStyle(ble.hasAPIKey ? Brand.accent : Color.secondary)
    }.frame(maxWidth: .infinity, alignment: .leading).glassCard()
  }
  /// Render the hypnogram to a JPEG (base64) so the coach can SEE the graph. iOS-only (ImageRenderer + UIImage).
  @MainActor private func hypnogramSnapshot() -> String? {
    #if canImport(UIKit)
    guard let hyp = rec.hypnogram, hyp.count > 1 else { return nil }
    let card = VStack(alignment: .leading, spacing: 6) {
      Text("Hypnogram — last night").font(.caption).foregroundStyle(.white)
      HypnogramView(codes: SleepArchitecture.smooth(hyp),
                    hr: rec.hypnoHR.flatMap { $0.count == hyp.count ? $0 : nil },
                    cycleMarks: SleepArchitecture.remOnsets(hyp),
                    startMin: rec.hypnoStartMin, epochMin: rec.hypnoEpochMin)
    }.padding(14).frame(width: 380).background(Color.black).environment(\.colorScheme, .dark)
    let renderer = ImageRenderer(content: card)
    renderer.scale = 2
    guard let ui = renderer.uiImage, let data = ui.jpegData(compressionQuality: 0.7) else { return nil }
    return data.base64EncodedString()
    #else
    return nil
    #endif
  }
}

// Nap detail — naps aren't sleep-staged (too short/light), so this is a lighter view than SleepDetailView:
// duration + clock, the HR trend through the nap vs resting, and a plain-language "what this nap means".
struct NapDetailView: View {
  @ObservedObject var ble: WhoopBLE
  let nap: Nap
  @ObservedObject private var loc = Loc.shared
  @Environment(\.dismiss) private var dismiss
  @State private var showDismissConfirm = false
  var body: some View {
    let series = ble.napHRSeries(nap)
    let hrs = series.map { $0.hr }
    let minHR = hrs.min() ?? nap.avgHR
    let maxHR = hrs.max() ?? nap.avgHR
    let rest = ble.restingHRNow
    ScrollView {
      VStack(spacing: 16) {
        VStack(spacing: 6) {
          Image(systemName: "moon.zzz.fill").font(.title).foregroundStyle(Brand.accent)
          Text(String(format: L("%d min nap"), nap.durationMin)).font(.title.bold())
          Label("\(clockMin(WhoopBLE.minuteOfDay(nap.start))) → \(clockMin(WhoopBLE.minuteOfDay(nap.end)))", systemImage: Sym.clock)
            .font(.subheadline).foregroundStyle(.secondary)
        }.frame(maxWidth: .infinity).glassCard()

        if nap.confidence == .low {                              // borderline detection → tell the user it might be quiet rest
          HStack(alignment: .top, spacing: 8) {
            Image(systemName: "questionmark.circle.fill").foregroundStyle(Brand.mid)
            Text(L("Unconfirmed nap — your heart rate didn't fully settle, so this may have been quiet rest rather than sleep. If you weren't asleep, tap \"Not a nap\" below."))
              .font(.caption).foregroundStyle(.secondary)
          }.frame(maxWidth: .infinity, alignment: .leading).padding(12)
            .background(Brand.mid.opacity(0.12), in: RoundedRectangle(cornerRadius: 14))
        }

        StatRow(stats: [("Avg HR", "\(nap.avgHR)"), ("Min HR", "\(minHR)"), ("Max HR", "\(maxHR)")])
        if nap.hrVolatility > 0 {
          StatRow(stats: [("Steadiness", String(format: "±%.1f bpm", nap.hrVolatility)),
                          ("Confidence", nap.confidence == .high ? L("High") : L("Low"))])
        }

        if series.count > 1 {
          VStack(alignment: .leading, spacing: 8) {
            SectionHeader(Sym.heart, "Heart rate during nap")
            Chart {
              ForEach(Array(series.enumerated()), id: \.offset) { i, p in
                AreaMark(x: .value("t", i), y: .value("hr", p.hr)).foregroundStyle(Brand.accent.opacity(0.15))
                LineMark(x: .value("t", i), y: .value("hr", p.hr)).foregroundStyle(Brand.accent).interpolationMethod(.catmullRom)
              }
              if rest > 0 {
                RuleMark(y: .value("rest", rest)).foregroundStyle(Brand.mid.opacity(0.7))
                  .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                  .annotation(position: .top, alignment: .leading) {
                    Text(String(format: L("resting %d"), rest)).font(.caption2).foregroundStyle(.secondary)
                  }
              }
            }.frame(height: 150).chartXAxis(.hidden)
          }.frame(maxWidth: .infinity, alignment: .leading).glassCard()
        }

        VStack(alignment: .leading, spacing: 6) {
          SectionHeader(Sym.sleep, "What this nap means")
          Text(napNote(minHR: minHR, rest: rest)).font(.subheadline).foregroundStyle(.secondary)
        }.frame(maxWidth: .infinity, alignment: .leading).glassCard()

        Button(role: .destructive) { showDismissConfirm = true } label: {        // remove a false detection
          Label(L("Not a nap — remove this"), systemImage: "trash").font(.subheadline.weight(.semibold))
            .frame(maxWidth: .infinity).padding(.vertical, 10)
        }.buttonStyle(.bordered).tint(Brand.low)
      }.padding()
    }
    .navigationTitle(L("Nap")).brandCanvas()
    .confirmationDialog(L("Remove this nap?"), isPresented: $showDismissConfirm, titleVisibility: .visible) {
      Button(L("Not a nap — remove this"), role: .destructive) { ble.dismissNap(nap); dismiss() }
      Button(L("Cancel"), role: .cancel) {}
    } message: {
      Text(L("Removes this detected nap so it won't reappear today. It doesn't change any other data."))
    }
    #if os(iOS)
    .navigationBarTitleDisplayMode(.inline)
    #endif
  }
  private func napNote(minHR: Int, rest: Int) -> String {
    let mins = nap.durationMin
    let dur = mins >= 90 ? L("This was a long nap — a full sleep cycle or more.")
            : (mins >= 30 ? L("A solid power nap — long enough to feel restored without much grogginess.")
                          : L("A short cat-nap."))
    let hr = (rest > 0 && nap.avgHR <= rest + 8)
      ? L("Your heart rate settled near your resting rate, so this was genuine restful sleep.")
      : L("Your heart rate stayed a little above resting — lighter, drowsy rest more than deep sleep.")
    return dur + " " + hr
  }
}

// T1b — on-demand Heart Rhythm Check (RR-interval based, NON-diagnostic wellness feature).
struct RhythmCheckView: View {
  @ObservedObject var ble: WhoopBLE
  @ObservedObject private var loc = Loc.shared
  var body: some View {
    ScrollView {
      VStack(spacing: 16) {
        screeningSection
        if ble.rhythmCapturing {
          capturingCard
        } else if let r = ble.rhythm, r.category == .noisy {
          noisyCard
        } else if let r = ble.rhythm, [.regular, .variable, .irregular].contains(r.category) {
          resultCards(r)
        } else {
          introCard
          if let r = ble.rhythm, r.category == .insufficient {
            Text(L("Not enough clean heartbeats were collected. Wear the strap, stay still, and try again."))
              .font(.subheadline).foregroundStyle(.secondary)
              .frame(maxWidth: .infinity, alignment: .leading).glassCard()
          }
        }
        disclaimerCard
      }.padding()
    }
    .navigationTitle(L("Rhythm Check")).brandCanvas()
    #if os(iOS)
    .navigationBarTitleDisplayMode(.inline)
    #endif
  }

  private var introCard: some View {
    VStack(spacing: 12) {
      Image(systemName: "waveform.path.ecg").font(.largeTitle).foregroundStyle(Brand.accent)
      Text(L("Heart Rhythm Check")).font(.title3.bold())
      Text(L("Sit still for about a minute. We'll read ~60 heartbeats from the strap and summarise how regular your rhythm is."))
        .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
      Button { ble.startRhythmCheck() } label: {
        Text(L("Start check")).font(.headline).frame(maxWidth: .infinity)
      }.buttonStyle(.borderedProminent).tint(Brand.accent).disabled(ble.live.hr == nil)
      if ble.live.hr == nil {
        Text(L("Connect and wear the strap to begin.")).font(.caption).foregroundStyle(.secondary)
      }
    }.frame(maxWidth: .infinity).glassCard()
  }

  private var capturingCard: some View {
    VStack(spacing: 12) {
      ProgressView().scaleEffect(1.3)
      Text(String(format: L("Collecting heartbeats… %d/%d"), ble.rhythmBeats, 60)).font(.headline)
      if let hr = ble.live.hr { Text("\(hr) bpm").font(.subheadline).foregroundStyle(.secondary) }
      Text(L("Stay still — movement adds noise.")).font(.caption).foregroundStyle(.secondary)
      Button(role: .cancel) { ble.cancelRhythmCheck() } label: { Text(L("Cancel")) }
    }.frame(maxWidth: .infinity).glassCard()
  }

  @ViewBuilder private func resultCards(_ r: RhythmResult) -> some View {
    VStack(spacing: 6) {
      Image(systemName: "waveform.path.ecg").font(.title).foregroundStyle(catColor(r.category))
      Text(catTitle(r.category)).font(.title.bold()).foregroundStyle(catColor(r.category))
      Text(catBlurb(r.category)).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
    }.frame(maxWidth: .infinity).glassCard()

    StatRow(stats: [("Avg HR", "\(r.meanHR)"), ("Beats", "\(r.beats)"), ("RMSSD", String(format: "%.0f ms", r.rmssd))])
    StatRow(stats: [("Variation", String(format: "%.0f%%", r.cv * 100)),
                    ("Irregular beats", String(format: "%.0f%%", r.ectopicFraction * 100)),
                    ("SDNN", String(format: "%.0f ms", r.sdnn))])

    if r.rr.count > 2 {
      VStack(alignment: .leading, spacing: 8) {
        SectionHeader(Sym.heart, "Your heartbeats")
        Chart {
          ForEach(Array(r.rr.enumerated()), id: \.offset) { i, v in
            LineMark(x: .value("beat", i), y: .value("ms", v))
              .foregroundStyle(catColor(r.category)).interpolationMethod(.catmullRom)
            PointMark(x: .value("beat", i), y: .value("ms", v))
              .foregroundStyle(catColor(r.category).opacity(0.55)).symbolSize(16)
          }
        }.frame(height: 120).chartXAxis(.hidden)
        Text(L("Each point is the gap between two heartbeats (ms). A flat, even line = steady; big up-and-down swings = irregular or a noisy signal."))
          .font(.caption).foregroundStyle(.secondary)
      }.frame(maxWidth: .infinity, alignment: .leading).glassCard()
    }

    VStack(alignment: .leading, spacing: 6) {
      SectionHeader("info.circle", "What the numbers mean")
      Text(L("Variation = how much your beat-to-beat timing swings (higher = more variable). RMSSD and SDNN are heart-rate variability in milliseconds. Irregular beats = the share that fell far from your typical interval."))
        .font(.caption).foregroundStyle(.secondary)
    }.frame(maxWidth: .infinity, alignment: .leading).glassCard()

    ChartCoachCard(icon: Sym.heart, title: "Beat-to-beat scatter", prompt: coachPrompt(r)) {
      HStack(spacing: 14) {
        RRScatterView(rr: r.rr).frame(width: 116, height: 116)
        Text(L("Each dot is one beat against the next. A tight cluster means a steady rhythm; a wide cloud means it's irregular."))
          .font(.caption).foregroundStyle(.secondary)
        Spacer(minLength: 0)
      }
    }

    Button { ble.startRhythmCheck() } label: { Text(L("Run again")).frame(maxWidth: .infinity) }
      .buttonStyle(.bordered).tint(Brand.accent)
  }

  private var noisyCard: some View {
    VStack(spacing: 12) {
      Image(systemName: "waveform.path.ecg").font(.title).foregroundStyle(Brand.mid)
      Text(L("Couldn't get a clean reading")).font(.title3.bold())
      Text(L("The heartbeat signal was too noisy to judge — usually a loose strap or movement. Tighten the strap, rest your arm still, and try again."))
        .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
      Button { ble.startRhythmCheck() } label: {
        Text(L("Try again")).font(.headline).frame(maxWidth: .infinity)
      }.buttonStyle(.borderedProminent).tint(Brand.accent)
    }.frame(maxWidth: .infinity).glassCard()
  }

  private func coachPrompt(_ r: RhythmResult) -> String {
    String(format: L("My heart rhythm check came out \"%@\": average HR %d bpm, RMSSD %.0f ms, SDNN %.0f ms, variation %.0f%%, irregular beats %.0f%%. What does this mean for me, and is there anything I should do?"),
           catTitle(r.category), r.meanHR, r.rmssd, r.sdnn, r.cv * 100, r.ectopicFraction * 100)
  }

  private var disclaimerCard: some View {
    HStack(alignment: .top, spacing: 8) {
      Image(systemName: "info.circle").foregroundStyle(.secondary)
      Text(L("This is a wellness check, not a medical device. It does not diagnose atrial fibrillation or any condition. For medical concerns, see a clinician."))
        .font(.caption).foregroundStyle(.secondary)
    }.frame(maxWidth: .infinity, alignment: .leading).glassCard()
  }

  @ViewBuilder private func rhythmHistoryRow(_ e: WhoopBLE.AFLogEntry, _ cat: RhythmResult.Category?, tappable: Bool) -> some View {
    HStack(spacing: 8) {
      Circle().fill(cat.map { catColor($0) } ?? Color.secondary).frame(width: 8, height: 8)
      Text(clockMin(WhoopBLE.minuteOfDay(e.ts))).font(.caption).monospacedDigit()
        .foregroundStyle(.secondary).frame(width: 46, alignment: .leading)
      Text(cat.map { catTitle($0) } ?? e.cat).font(.caption.weight(.medium))
        .foregroundStyle(cat.map { catColor($0) } ?? Color.secondary)
      Spacer()
      if let hr = e.meanHR, hr > 0 { Text("\(hr) bpm").font(.caption).foregroundStyle(.tertiary) }
      if tappable { Image(systemName: Sym.chevron).font(.caption2).foregroundStyle(.tertiary) }
    }.padding(.vertical, 6).contentShape(Rectangle())
  }
  private func catTitle(_ c: RhythmResult.Category) -> String {
    switch c {
    case .regular: return L("Regular")
    case .variable: return L("Some variability")
    case .irregular: return L("Irregular")
    case .noisy: return L("Noisy reading")
    case .insufficient: return L("Inconclusive")
    }
  }
  private func catBlurb(_ c: RhythmResult.Category) -> String {
    switch c {
    case .regular: return L("Your heartbeat looked steady and even.")
    case .variable: return L("Normal beat-to-beat variability — common at rest and with breathing.")
    case .irregular: return L("Your rhythm looked irregular. If you see this repeatedly, consider a clinical ECG.")
    case .noisy: return L("The signal was too noisy to trust — tighten the strap, stay still, and try again.")
    case .insufficient: return L("Not enough clean beats — try again while still and connected.")
    }
  }
  private func catColor(_ c: RhythmResult.Category) -> Color {
    switch c {
    case .regular: return Brand.high        // green = steady
    case .variable: return Brand.mid         // amber = some variability
    case .irregular: return Brand.low        // red = irregular (attention)
    case .noisy: return Brand.mid
    case .insufficient: return Color.secondary
    }
  }

  // MARK: - Passive background screening (Apple-IRN-style, opt-in, non-diagnostic)
  @ViewBuilder private var screeningSection: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack {
        Label(L("Background screening"), systemImage: "waveform.path.ecg.rectangle").font(.subheadline.weight(.semibold))
        Spacer()
        Toggle("", isOn: Binding(get: { ble.afScreenOptIn }, set: { ble.setAFScreenOptIn($0) })).labelsHidden().tint(Brand.accent)
      }
      // active-or-off status (the "is it running?" indicator)
      if ble.afScreenOptIn {
        HStack(spacing: 6) {
          PulseDot(color: Brand.high, active: true)
          Text(L("Active — checks automatically when you're still and wearing the strap")).font(.caption).foregroundStyle(.secondary)
          Spacer(minLength: 4)
          if let last = ble.afOutcome?.lastCheck { Text(String(format: L("last %@"), relTime(last))).font(.caption2).foregroundStyle(.tertiary) }
        }
      } else {
        Text(L("Turn on to passively check your heart rhythm in the background when you're still, and get notified if it looks irregular across several readings. Wellness only — not a diagnosis.")).font(.caption).foregroundStyle(.secondary)
      }

      // ── HISTORY — every recorded check (on-demand + background) ──
      Divider().overlay(Brand.hairline)
      Text(L("Recent checks")).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
      if !ble.rhythmLog.isEmpty, let o = ble.afOutcome {
        HStack(spacing: 8) {
          Image(systemName: afIcon(o.status)).foregroundStyle(afColor(o.status))
          Text(L(afLabel(o.status))).font(.headline).foregroundStyle(afColor(o.status))
          Spacer()
          if let last = o.lastCheck { Text(relTime(last)).font(.caption).foregroundStyle(.secondary) }
        }
        RhythmTimeline(entries: ble.rhythmLog)
        screeningHRChart                                       // visual HR trend — normal readings sit steady, irregular ones (red) stand out
        Text(String(format: L("%d readings recorded · %d of the last %d looked irregular"),
                    ble.rhythmLog.count, o.recentIrregularCount, min(6, o.validChecksInWindow)))
          .font(.caption).foregroundStyle(.secondary)
        // the actual recorded readings, newest first (time · verdict · HR) — tap any to see its full breakdown
        VStack(spacing: 0) {
          ForEach(Array(ble.rhythmLog.suffix(15).reversed().enumerated()), id: \.offset) { idx, e in
            let cat = RhythmResult.Category(rawValue: e.cat)
            if idx > 0 { Divider().overlay(Brand.hairline) }
            if let res = e.result {
              NavigationLink { RhythmReadingDetailView(ble: ble, ts: e.ts, r: res) } label: {
                rhythmHistoryRow(e, cat, tappable: true)
              }.buttonStyle(.plain)
            } else {
              rhythmHistoryRow(e, cat, tappable: false)            // older reading without stored detail
            }
          }
        }
      } else if ble.afScreenOptIn {
        Text(L("No readings yet — sit still while wearing the strap for about a minute to take the first one (lab mode must be on for frequent automatic checks).")).font(.caption).foregroundStyle(.secondary)
      } else {
        Text(L("No readings yet. Run a check below, or turn on background screening — readings appear here with the time, result, and heart rate.")).font(.caption).foregroundStyle(.secondary)
      }
      Text(L("Signs of an irregular rhythm are not a diagnosis — see a clinician or take an ECG. For a full beat-to-beat view, tap Check now.")).font(.caption2).foregroundStyle(.tertiary)
    }.frame(maxWidth: .infinity, alignment: .leading).glassCard()
  }

  // HR per recorded check over time — dots colored by the rhythm result (green steady / amber variable / red irregular
  // / grey noisy). Normal readings sit in a steady band; an abnormal one (red) stands out at a glance.
  @ViewBuilder private var screeningHRChart: some View {
    let pts = ble.rhythmLog.suffix(20).filter { ($0.meanHR ?? 0) > 0 }
    if pts.count >= 2 {
      VStack(alignment: .leading, spacing: 4) {
        Text(L("Heart rate per check (dot color = rhythm result)")).font(.caption2).foregroundStyle(.secondary)
        Chart {
          ForEach(Array(pts.enumerated()), id: \.offset) { idx, e in
            LineMark(x: .value("check", idx), y: .value("bpm", e.meanHR ?? 0))
              .foregroundStyle(Brand.accent.opacity(0.4)).interpolationMethod(.catmullRom)
            PointMark(x: .value("check", idx), y: .value("bpm", e.meanHR ?? 0))
              .foregroundStyle((RhythmResult.Category(rawValue: e.cat)).map { catColor($0) } ?? Color.secondary)
              .symbolSize(46)
          }
        }.frame(height: 110).chartXAxis(.hidden)
      }
    }
  }
  private func afLabel(_ s: AFStatus) -> String {
    switch s { case .clear: return "Looking clear"; case .monitoring: return "Monitoring"; case .flagged: return "Irregular rhythm flagged" }
  }
  private func afColor(_ s: AFStatus) -> Color {
    switch s { case .clear: return Brand.high; case .monitoring: return Brand.mid; case .flagged: return Brand.low }
  }
  private func afIcon(_ s: AFStatus) -> String {
    switch s { case .clear: return "checkmark.circle.fill"; case .monitoring: return "waveform.path.ecg"; case .flagged: return "exclamationmark.triangle.fill" }
  }
  private func relTime(_ d: Date) -> String {
    let s = Int(Date().timeIntervalSince(d))
    if s < 120 { return L("just now") }
    if s < 3600 { return String(format: L("%dm ago"), s / 60) }
    if s < 86400 { return String(format: L("%dh ago"), s / 3600) }
    return String(format: L("%dd ago"), s / 86400)
  }
}

/// Detail of ONE past rhythm reading from history — the same breakdown as a fresh check, rendered from the stored
/// RhythmResult (verdict + HR/RMSSD/SDNN/variation + the beat-to-beat graph + Poincaré scatter + plain-language note).
struct RhythmReadingDetailView: View {
  @ObservedObject var ble: WhoopBLE
  let ts: Double
  let r: RhythmResult
  @ObservedObject private var loc = Loc.shared
  var body: some View {
    ScrollView {
      VStack(spacing: 16) {
        VStack(spacing: 6) {
          Image(systemName: "waveform.path.ecg").font(.title).foregroundStyle(catColor(r.category))
          Text(catTitle(r.category)).font(.title.bold()).foregroundStyle(catColor(r.category))
          Text(whenText).font(.caption).foregroundStyle(.secondary)
          Text(catBlurb(r.category)).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }.frame(maxWidth: .infinity).glassCard()

        StatRow(stats: [("Avg HR", "\(r.meanHR)"), ("Beats", "\(r.beats)"), ("RMSSD", String(format: "%.0f ms", r.rmssd))])
        StatRow(stats: [("Variation", String(format: "%.0f%%", r.cv * 100)),
                        ("Irregular beats", String(format: "%.0f%%", r.ectopicFraction * 100)),
                        ("SDNN", String(format: "%.0f ms", r.sdnn))])

        if r.rr.count > 2 {
          VStack(alignment: .leading, spacing: 8) {
            SectionHeader(Sym.heart, "Your heartbeats")
            Chart {
              ForEach(Array(r.rr.enumerated()), id: \.offset) { i, v in
                LineMark(x: .value("beat", i), y: .value("ms", v)).foregroundStyle(catColor(r.category)).interpolationMethod(.catmullRom)
                PointMark(x: .value("beat", i), y: .value("ms", v)).foregroundStyle(catColor(r.category).opacity(0.55)).symbolSize(16)
              }
            }.frame(height: 120).chartXAxis(.hidden)
            Text(L("Each point is the gap between two heartbeats (ms). A flat, even line = steady; big up-and-down swings = irregular or a noisy signal."))
              .font(.caption).foregroundStyle(.secondary)
            HStack(spacing: 14) {
              RRScatterView(rr: r.rr).frame(width: 116, height: 116)
              Text(L("Each dot is one beat against the next. A tight cluster means a steady rhythm; a wide cloud means it's irregular."))
                .font(.caption).foregroundStyle(.secondary)
              Spacer(minLength: 0)
            }
          }.frame(maxWidth: .infinity, alignment: .leading).glassCard()
        }

        VStack(alignment: .leading, spacing: 6) {
          SectionHeader("info.circle", "What the numbers mean")
          Text(L("Variation = how much your beat-to-beat timing swings (higher = more variable). RMSSD and SDNN are heart-rate variability in milliseconds. Irregular beats = the share that fell far from your typical interval."))
            .font(.caption).foregroundStyle(.secondary)
        }.frame(maxWidth: .infinity, alignment: .leading).glassCard()

        HStack(alignment: .top, spacing: 8) {
          Image(systemName: "info.circle").foregroundStyle(.secondary)
          Text(L("This is a wellness check, not a medical device. It does not diagnose atrial fibrillation or any condition. For medical concerns, see a clinician."))
            .font(.caption).foregroundStyle(.secondary)
        }.frame(maxWidth: .infinity, alignment: .leading).glassCard()
      }.padding()
    }
    .navigationTitle(L("Reading")).brandCanvas()
    #if os(iOS)
    .navigationBarTitleDisplayMode(.inline)
    #endif
  }
  private var whenText: String {
    let f = DateFormatter(); f.dateStyle = .medium; f.timeStyle = .short
    return f.string(from: Date(timeIntervalSince1970: ts))
  }
  private func catTitle(_ c: RhythmResult.Category) -> String {
    switch c { case .regular: return L("Regular"); case .variable: return L("Some variability")
    case .irregular: return L("Irregular"); case .noisy: return L("Noisy reading"); case .insufficient: return L("Inconclusive") }
  }
  private func catBlurb(_ c: RhythmResult.Category) -> String {
    switch c {
    case .regular: return L("Your heartbeat looked steady and even.")
    case .variable: return L("Normal beat-to-beat variability — common at rest and with breathing.")
    case .irregular: return L("Your rhythm looked irregular. If you see this repeatedly, consider a clinical ECG.")
    case .noisy: return L("The signal was too noisy to trust — tighten the strap, stay still, and try again.")
    case .insufficient: return L("Not enough clean beats — try again while still and connected.")
    }
  }
  private func catColor(_ c: RhythmResult.Category) -> Color {
    switch c { case .regular: return Brand.high; case .variable: return Brand.mid; case .irregular: return Brand.low
    case .noisy: return Brand.mid; case .insufficient: return Color.secondary }
  }
}

/// History timeline — recent background screening checks as colored dots (green regular / amber variable / red irregular).
struct RhythmTimeline: View {
  let entries: [WhoopBLE.AFLogEntry]
  var body: some View {
    HStack(spacing: 4) {
      ForEach(Array(entries.suffix(16).enumerated()), id: \.offset) { _, e in
        Circle().fill(dotColor(e.cat)).frame(width: 10, height: 10)
      }
    }
  }
  private func dotColor(_ c: String) -> Color {
    switch c {
    case RhythmResult.Category.irregular.rawValue: return Brand.low
    case RhythmResult.Category.variable.rawValue: return Brand.mid
    case RhythmResult.Category.regular.rawValue: return Brand.high
    default: return Color.secondary                     // noisy / unknown → grey, not a "good" green
    }
  }
}

// Lab RE — blind-probe the MG's ECG enable command from our already-bonded iOS session (PLAN-ECG-INAPP-PROBE.md).
struct EcgProbeView: View {
  @ObservedObject var ble: WhoopBLE
  @ObservedObject private var loc = Loc.shared
  var body: some View {
    ScrollView {
      VStack(spacing: 16) {
        VStack(spacing: 8) {
          Image(systemName: "waveform.path.ecg").font(.largeTitle).foregroundStyle(Brand.accent)
          Text(L("ECG enable probe")).font(.title3.bold())
          Text(L("Lab RE: finds the command that starts the MG's ECG. Just rest your thumb and index finger on the clasp electrodes and hold still — it runs through the steps automatically (~2 min)."))
            .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }.frame(maxWidth: .infinity).glassCard()

        if ble.ecgProbeActive {
          VStack(spacing: 12) {
            Text(String(format: L("Step %d / %d"), ble.ecgProbeStepIndex + 1, ble.ecgProbeStepCount))
              .font(.caption).foregroundStyle(.secondary)
            Text(ble.ecgProbeStepLabel).font(.headline).multilineTextAlignment(.center)
            ZStack {
              Circle().stroke(Brand.hairline, lineWidth: 9)
              Circle().trim(from: 0, to: max(0.0001, CGFloat(ble.ecgProbeSecondsLeft) / 11))
                .stroke(Brand.accent, style: StrokeStyle(lineWidth: 9, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(.linear(duration: 0.9), value: ble.ecgProbeSecondsLeft)
              VStack(spacing: -2) {
                Text("\(ble.ecgProbeSecondsLeft)").font(.system(size: 34, weight: .bold, design: .rounded)).monospacedDigit()
                Text("sec").font(.caption2).foregroundStyle(.secondary)
              }
            }.frame(width: 104, height: 104)
            Text(L("Keep your fingers on the clasp — it advances on its own.")).font(.caption)
              .foregroundStyle(Brand.accent).multilineTextAlignment(.center)
            HStack(spacing: 10) {
              Button { ble.nextEcgStep() } label: { Text(L("Skip")).frame(maxWidth: .infinity) }.buttonStyle(.bordered).tint(Brand.accent)
              Button(role: .destructive) { ble.stopEcgProbe() } label: { Text(L("Stop")).frame(maxWidth: .infinity) }.buttonStyle(.bordered)
            }
          }.frame(maxWidth: .infinity).glassCard()
        }

        if ble.ecgProbeActive || ble.ecgProbeDone {
          VStack(alignment: .leading, spacing: 8) {
            SectionHeader(Sym.heart, "Live raw signal")
            if ble.ecgLiveSamples.count > 8 {
              Chart {
                ForEach(Array(ble.ecgLiveSamples.enumerated()), id: \.offset) { i, v in
                  LineMark(x: .value("t", i), y: .value("v", v)).foregroundStyle(Brand.high).interpolationMethod(.catmullRom)
                }
              }.frame(height: 130).chartXAxis(.hidden).chartYAxis(.hidden)
                .padding(8).background(RoundedRectangle(cornerRadius: 10).fill(Color.black.opacity(0.22)))
            } else {
              HStack(spacing: 10) {
                ProgressView()
                Text(L("Waiting for the ECG signal — hold the clasp.")).font(.caption).foregroundStyle(.secondary)
              }.frame(maxWidth: .infinity, minHeight: 110)
            }
          }.frame(maxWidth: .infinity, alignment: .leading).glassCard()

          VStack(alignment: .leading, spacing: 6) {
            SectionHeader("antenna.radiowaves.left.and.right", "Captured")
            StatRow(stats: [("New domains", "\(ble.ecgProbeNewDomains.count)"),
                            ("Raw frames", "\(ble.ecgK16Raw.count)"),
                            ("Events", "\(ble.ecgProbeEvents.count)")])
            if !ble.ecgK16Raw.isEmpty {
              Label(L("Raw data stream captured — not yet confirmed as ECG."), systemImage: "waveform.badge.magnifyingglass")
                .font(.caption.weight(.semibold)).foregroundStyle(Brand.mid)
            }
            if !ble.ecgProbeNewDomains.isEmpty {
              Text(L("New stream domains (pt/k/len):")).font(.caption).foregroundStyle(.secondary)
              Text(ble.ecgProbeNewDomains.joined(separator: "  ")).font(.caption2.monospaced()).foregroundStyle(Brand.accent)
            }
            if !ble.ecgProbeEvents.isEmpty {
              Text(L("Events: ") + ble.ecgProbeEvents.map(String.init).joined(separator: ", "))
                .font(.caption2.monospaced()).foregroundStyle(.secondary)
            }
          }.frame(maxWidth: .infinity, alignment: .leading).glassCard()
        }

        if !ble.ecgProbeActive {
          Button { ble.startEcgProbe() } label: {
            Text(ble.ecgProbeDone ? L("Run again") : L("Start probe")).font(.headline).frame(maxWidth: .infinity)
          }.buttonStyle(.borderedProminent).tint(Brand.accent).disabled(!ble.live.connected)
          if !ble.ecgProbeStatus.isEmpty { Text(ble.ecgProbeStatus).font(.caption).foregroundStyle(.secondary) }
        }

        Text(L("Sends candidate commands to your own strap and watches for a new data stream. Lab / experimental — non-diagnostic. Turn on Cloud debug payload to capture the data for analysis."))
          .font(.caption2).foregroundStyle(.tertiary).frame(maxWidth: .infinity, alignment: .leading).glassCard()
      }.padding()
    }
    .navigationTitle(L("ECG probe")).brandCanvas()
    #if os(iOS)
    .navigationBarTitleDisplayMode(.inline)
    #endif
  }
}

struct SleepDetailView: View {
  @ObservedObject var ble: WhoopBLE
  @ObservedObject private var loc = Loc.shared
  @State private var editTiming = false
  var body: some View {
    let r = ble.historyDays.last
    ScrollView {
      VStack(spacing: 16) {
        BrandRing(value: r?.sleepScore, label: "Sleep").frame(maxWidth: .infinity).glassCard()
          .overlay(alignment: .topTrailing) { InfoButton(key: "sleep").padding(14) }
        SummaryCardView(ble: ble, key: "sleep")
        GuideCard(key: "sleep")
        if ble.isLocked(.sleepScore) {                              // skeleton stages until the first night is recorded
          VStack(alignment: .leading, spacing: 8) {
            SectionHeader(Sym.sleep, "Stages")
            SkeletonChart(remaining: ble.lockRemaining(.sleepScore), unit: ReadyMetric.sleepScore.unit.rawValue, height: 90)
          }.frame(maxWidth: .infinity, alignment: .leading).glassCard()
        }
        if let hyp = r?.hypnogram, hyp.count > 1 {
          VStack(alignment: .leading, spacing: 10) {
            SectionHeader(Sym.sleep, "Hypnogram (last night)")
            HypnogramView(codes: SleepArchitecture.smooth(hyp), hr: r?.hypnoHR.flatMap { $0.count == hyp.count ? $0 : nil },
                          cycleMarks: SleepArchitecture.remOnsets(hyp),
                          startMin: r?.hypnoStartMin, epochMin: r?.hypnoEpochMin)
            // p14c: a mid-night awakening (a bathroom trip / a lie-awake) is now kept IN the night as a Wake band,
            // so the whole night reads as multiple sleep "rounds" (rounds = awakenings + 1) instead of being cut short.
            let awk = SleepArchitecture.awakenings(hyp)
            StatRow(stats: [("Rounds", "\(awk + 1)"),
                            ("Cycles", "\(SleepArchitecture.cycles(hyp))"),
                            ("Awakenings", "\(awk)")])
            if awk >= 1 {
              Text(String(format: L("Slept in %d rounds — woke %d time(s) overnight and fell back asleep."), awk + 1, awk))
                .font(.caption2).foregroundStyle(.secondary)
            }
          }.glassCard()
        }
        if let rec = r, let hyp = rec.hypnogram, hyp.count > 1 {       // Phase B+C: key moments + summary + AI tip
          SleepInsightCard(ble: ble, rec: rec)
        }
        if let rec = r, let on = rec.onsetMin, let wk = rec.wakeMin {
          VStack(alignment: .leading, spacing: 6) {
            HStack { SectionHeader(Sym.clock, "Sleep timing"); Spacer()
              Button { editTiming = true } label: { Label(L("Edit"), systemImage: "pencil").font(.caption).foregroundStyle(Brand.accent) } }
            RadialClock(onsetMin: on, wakeMin: wk).frame(maxWidth: .infinity)
            let edited = (rec.autoOnsetMin.map { abs($0 - on) > 0.5 } ?? false) || (rec.autoWakeMin.map { abs($0 - wk) > 0.5 } ?? false)
            if edited, let ao = rec.autoOnsetMin, let aw = rec.autoWakeMin {
              Text(String(format: L("%@ → %@ · edited (auto %@ → %@)"), clockMin(on), clockMin(wk), clockMin(ao), clockMin(aw)))
                .font(.caption2).foregroundStyle(.secondary)
            } else {
              Text("\(clockMin(on)) → \(clockMin(wk))").font(.caption2).foregroundStyle(.secondary)
            }
          }.glassCard()
          .sheet(isPresented: $editTiming) {
            SleepEditSheet(ble: ble, date: rec.date, onsetMin: on, wakeMin: wk,
                           autoOnsetMin: rec.autoOnsetMin ?? on, autoWakeMin: rec.autoWakeMin ?? wk)
          }
        }
        if let r = r, let d = r.deep, let rem = r.rem, let lt = r.light, let w = r.wake {
          VStack(alignment: .leading, spacing: 10) {
            SectionHeader(Sym.sleep, "Stages")
            StageBar(deep: d, rem: rem, light: lt, wake: w)
          }.glassCard()
          VStack(alignment: .leading, spacing: 10) {                  // P3: stage % vs healthy range (age-adjusted)
            HStack { SectionHeader(Sym.trends, "Stages vs your normal range"); Spacer()
              Text(L("age/sex band")).font(.caption2).foregroundStyle(.tertiary) }
            StageBenchmarkView(deep: d, rem: rem, light: lt, wake: w, age: ble.profile.ageD)
          }.glassCard()
          let tot = d + rem + lt + w
          StatRow(stats: [("TST", String(format: "%.1fh", Double(d+rem+lt)/60)),
                          ("Eff", "\(tot > 0 ? (d+rem+lt)*100/tot : 0)%"),
                          ("Restor", String(format: "%.1fh", Double(d+rem)/60)),
                          ("Wake", "\(w)m")]).glassCard()
          let restNights = ble.historyDays.suffix(14).compactMap { rec -> (deep: Int, rem: Int)? in
            guard let dp = rec.deep, let rm = rec.rem else { return nil }; return (dp, rm) }
          if restNights.count >= 3 {                                  // P5: restorative (Deep+REM) trend
            VStack(alignment: .leading, spacing: 10) {
              SectionHeader(Sym.trends, "Restorative sleep (Deep + REM)")
              RestorativeTrendView(nights: restNights)
              Text(L("Deep restores the body; REM the mind. Together they're your most recoverable sleep.")).font(.caption2).foregroundStyle(.tertiary)
            }.frame(maxWidth: .infinity, alignment: .leading).glassCard()
          }
          if let tr = r.tstRefinedH {           // 2-pass comparison (actigraphy vs HR-refined)
            VStack(alignment: .leading, spacing: 8) {
              SectionHeader(Sym.heart, "Actigraphy vs HR-refined")
              StatRow(stats: [("TST motion", String(format: "%.1fh", Double(d+rem+lt)/60)),
                              ("TST +HR", String(format: "%.1fh", tr)),
                              ("Eff motion", "\(tot > 0 ? (d+rem+lt)*100/tot : 0)%"),
                              ("Eff +HR", "\(r.effRefined ?? 0)%")])
              Text(L("HR-refined finds true sleep onset & wake (HR dropping to / rising from your sleeping low), trimming still-but-awake time — the approach leading sleep trackers use."))
                .font(.caption2).foregroundStyle(.tertiary)
            }.frame(maxWidth: .infinity, alignment: .leading).glassCard()
          }
        }
        StatRow(stats: [("SRI", ble.live.sri.map { "\(Int($0))" } ?? "--"),
                        ("Sleep debt", String(format: "%.1fh", ble.live.sleepDebt))]).glassCard()
        if let n = ble.live.sleepNeedH {                          // P2: dynamic sleep need (incl. today's strain)
          HStack(spacing: 6) {
            Image(systemName: Sym.sleep).font(.caption).foregroundStyle(Brand.accent)
            Text(String(format: L("Tonight's sleep need ~%.1f h (incl. today's strain)"), n)).font(.caption)
          }.foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading).glassCard()
        }
        if let ri = r?.recoveryIndexScore, let rh = r?.recoveryIndexH {     // Oura-style HR-stabilization timing
          VStack(alignment: .leading, spacing: 6) {
            SectionHeader(Sym.recovery, "Recovery Index")
            HStack(alignment: .firstTextBaseline, spacing: 4) {
              Text("\(ri)").font(.title2.weight(.bold)); Text("/100").foregroundStyle(.secondary)
              Spacer(); Text(String(format: L("HR settled %.1f h after onset"), rh)).font(.caption).foregroundStyle(.secondary)
            }
            Text(L("How soon your heart rate reached its nightly low — earlier = more of the night spent recovering."))
              .font(.caption2).foregroundStyle(.secondary)
          }.glassCard()
        }
        if let sp = r?.spo2Trend, sp.count > 1 {            // overnight SpO₂ relative trend
          VStack(alignment: .leading, spacing: 8) {
            SectionHeader(Sym.spo2, "SpO₂ trend (rel)")
            DetailTrendChart(title: "Relative index (100 = baseline)", points: sp, tint: Brand.accent)
            Text(L("Relative — not a clinical %. Dips may indicate desaturation; verify with an oximeter."))
              .font(.caption2).foregroundStyle(.tertiary)
          }.glassCard()
        }
        TrendChartView(title: "Sleep Score", points: ble.historyDays.series(\.sleepScore), tint: Brand.strain).glassCard()
      }.padding()
    }.navigationTitle(L("Sleep")).brandCanvas()
  }
}

// MARK: - ⑦ WORKOUT ACTIVE (live timer + per-session strain)
func hms(_ t: TimeInterval) -> String { let s = Int(t); return String(format: "%02d:%02d:%02d", s/3600, (s%3600)/60, s%60) }
func clockMin(_ m: Double) -> String { let i = Int(m); return String(format: "%02d:%02d", i / 60 % 24, i % 60) }  // minute-of-day → HH:mm
/// "yyyy-MM-dd" → "Today" / "Yesterday" / "EEE d MMM" for activity-day section headers.
func prettyDay(_ ymd: String) -> String {
  let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"
  guard let d = f.date(from: ymd) else { return ymd }
  if Calendar.current.isDateInToday(d) { return L("Today") }
  if Calendar.current.isDateInYesterday(d) { return L("Yesterday") }
  let out = DateFormatter(); out.dateFormat = "EEE d MMM"; return out.string(from: d)
}
func ymdString(_ d: Date) -> String {
  let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"; return f.string(from: d)
}
/// A timestamp → local clock time, e.g. "18:32" (24h, locale-aware short style).
func clockTime(_ ts: Double) -> String {
  let f = DateFormatter(); f.timeStyle = .short; f.dateStyle = .none
  return f.string(from: Date(timeIntervalSince1970: ts))
}
/// Apple Health write-telemetry one-liner: "142 saved · 09:31 · 2 failed".
func healthWriteLine(_ ble: WhoopBLE) -> String {
  var s = "\(ble.healthWriteOK) " + L("saved")
  if ble.healthLastWriteTS > 0 { s += " · " + clockTime(ble.healthLastWriteTS) }
  if ble.healthWriteFail > 0 { s += " · \(ble.healthWriteFail) " + L("failed") }
  return s
}

// MARK: - Per-sport detail (drill-down from "By sport") — trend + frequency + recommendation
struct SportDetailView: View {
  @ObservedObject var ble: WhoopBLE
  @ObservedObject private var loc = Loc.shared
  let type: String
  var icon: String { ActivityPickerView.types.first { $0.0 == type }?.1 ?? "figure.mixed.cardio" }
  var body: some View {
    let sessions = ble.workouts.filter { $0.type == type }.sorted { $0.start < $1.start }
    let strains = sessions.map(\.strain)
    let totalSec = sessions.reduce(0) { $0 + $1.durationSec }
    let avg = strains.isEmpty ? 0 : strains.reduce(0, +) / Double(strains.count)
    let now = Date().timeIntervalSince1970
    let lastDoneDays = sessions.last.map { Int((now - $0.start) / 86400) }
    let last30 = sessions.filter { $0.start >= now - 30 * 86400 }.count
    let perWeek = Double(last30) / (30.0 / 7.0)
    return ScrollView {
      VStack(spacing: 16) {
        VStack(spacing: 4) {
          Image(systemName: icon).font(.largeTitle).foregroundStyle(Brand.accent)
          Text(L(type)).font(.title2.weight(.bold))
        }.frame(maxWidth: .infinity).glassCard()
        StatRow(stats: [("Sessions", "\(sessions.count)"), ("Total", hms(totalSec)),
                        ("Avg strain", String(format: "%.1f", avg)),
                        ("Per week", String(format: "%.1f", perWeek))]).glassCard()
        if strains.count > 1 {
          ChartCoachCard(icon: Sym.strainIcon, title: "Strain per session", prompt: String(format: L("How's my %@ training trending — frequency, intensity, and what should I adjust?"), L(type))) {
            DailyBars(points: strains, tint: Brand.strain)
          }
        }
        if strains.count >= 4 {
          ChartReadingView(series: strains, higherBetter: nil, metricKey: "strain", unit: .day)
        }
        VStack(alignment: .leading, spacing: 6) {
          HStack(spacing: 6) { Image(systemName: "sparkles").font(.caption).foregroundStyle(Brand.accent)
            Text(L("Recommendation")).font(.subheadline.weight(.semibold)) }
          if let d = lastDoneDays {
            Text(d == 0 ? L("Last done today.") : String(format: L("Last done %d days ago."), d)).font(.caption)
          }
          Text(String(format: L("~%.1f sessions/week over the last month."), perWeek)).font(.caption).foregroundStyle(.secondary)
        }.frame(maxWidth: .infinity, alignment: .leading).glassCard()
      }.padding()
    }.navigationTitle(L(type)).brandCanvas()
  }
}
// Activity type picker — the pre-start selection flow (Apple/Garmin-style: pick type → then track).
struct ActivityPickerView: View {
  @ObservedObject var ble: WhoopBLE
  @ObservedObject private var loc = Loc.shared
  static let types: [(String, String)] = [
    ("Run", "figure.run"), ("Bike", "figure.outdoor.cycle"), ("Walk", "figure.walk"),
    ("Strength", "figure.strengthtraining.traditional"), ("HIIT", "figure.highintensity.intervaltraining"),
    ("Cardio", "figure.mixed.cardio"), ("Yoga", "figure.yoga"), ("Swim", "figure.pool.swim"), ("Other", "ellipsis.circle")]
  var body: some View {
    ScrollView {
      VStack(spacing: 12) {
        if let t = ble.live.strainTarget {
          Text(String(format: L("Recommended strain target today: %.0f / 21"), t))
            .font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
        }
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 100), spacing: 12)], spacing: 12) {
          ForEach(Self.types, id: \.0) { (t, icon) in
            NavigationLink { WorkoutActiveView(ble: ble, type: t) } label: {
              VStack(spacing: 8) {
                Image(systemName: icon).font(.title2).foregroundStyle(Brand.accent)
                Text(L(t)).font(.subheadline)
              }.frame(maxWidth: .infinity).padding(.vertical, 18).glassCard(16)
            }.buttonStyle(.plain)
          }
        }
      }.padding()
    }.navigationTitle(L("Choose activity")).brandCanvas()
  }
}

struct WorkoutActiveView: View {
  @ObservedObject var ble: WhoopBLE
  @ObservedObject private var loc = Loc.shared
  @Environment(\.dismiss) private var dismiss
  @State private var showStopConfirm = false
  @State private var showCustomInterval = false
  @State private var customMin = 1
  @State private var customSec = 0
  var type: String = "Cardio"
  private var cardio: Bool { ["Run", "Walk", "Bike", "Cardio", "HIIT"].contains(type) }
  private func intervalLabel(_ s: Int) -> String {
    if s < 60 { return String(format: L("%d s"), s) }
    if s % 60 == 0 { return String(format: L("%d min"), s / 60) }
    return String(format: "%d:%02d", s / 60, s % 60)            // custom m:ss (e.g. 90 → 1:30)
  }
  @ViewBuilder private func stat(_ icon: String, _ label: String, _ value: String) -> some View {
    VStack(spacing: 3) {
      Image(systemName: icon).font(.caption).foregroundStyle(Brand.accent)
      Text(value).font(.title3.weight(.bold)).monospacedDigit()
      Text(L(label)).font(.caption2).foregroundStyle(.secondary)
    }.frame(maxWidth: .infinity).padding(.vertical, 12).glassCard(14)
  }
  private func ctrlButton(_ label: String, _ icon: String, _ tint: Color, _ action: @escaping () -> Void) -> some View {
    Button(action: action) {
      VStack(spacing: 3) {
        Image(systemName: icon).font(.subheadline)
        Text(L(label)).font(.caption2.weight(.semibold))
      }.frame(maxWidth: .infinity).padding(.vertical, 11).glassCard(14).foregroundStyle(tint)
    }.buttonStyle(.plain)
  }
  var body: some View {
    ScrollView {
      VStack(spacing: 16) {
        Label(L(type), systemImage: Sym.workout).font(.headline).padding(.horizontal, 16).padding(.vertical, 8).glassCard(14)
        Text(hms(ble.workoutElapsed)).font(.system(size: 50, weight: .bold, design: .rounded)).monospacedDigit()
        BrandDial(value: ble.workoutStrain, label: "Strain")
        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
          stat(Sym.calories, "Calories", String(format: "%.0f", ble.workoutKcal))         // live, real-time
          stat(Sym.heart, "Heart Rate", ble.live.hr.map { "\($0)" } ?? "--")
          stat(Sym.heart, "Avg HR", ble.workoutAvgHR > 0 ? "\(ble.workoutAvgHR)" : "--")
          stat(Sym.heart, "Peak HR", ble.workoutPeakHR > 0 ? "\(ble.workoutPeakHR)" : "--")
          if cardio {
            stat(Sym.steps, "Steps", "\(ble.workoutSteps)")
            stat("location.fill", "Distance", String(format: "%.2f km", ble.workoutDistanceKm))
          }
        }
        VStack(spacing: 10) {                                                              // interval timer (HIIT / run intervals)
          HStack {
            Image(systemName: "timer").foregroundStyle(Brand.accent)
            Text(L("Interval timer")).font(.subheadline.weight(.semibold))
            Spacer()
            Menu {
              Button(L("Off")) { ble.setWorkoutInterval(0) }
              ForEach([30, 60, 120, 180, 300], id: \.self) { s in
                Button(intervalLabel(s)) { ble.setWorkoutInterval(s) }
              }
              Button(L("Custom…")) {
                customMin = ble.intervalSec / 60; customSec = ble.intervalSec % 60
                showCustomInterval = true
              }
            } label: {
              Text(ble.intervalSec == 0 ? L("Off") : intervalLabel(ble.intervalSec))
                .font(.subheadline.weight(.semibold)).foregroundStyle(Brand.accent)
            }
          }
          Picker("", selection: Binding(get: { ble.intervalRepeat }, set: { ble.setIntervalRepeat($0) })) {
            Text(L("Repeat")).tag(true); Text(L("Once")).tag(false)
          }.pickerStyle(.segmented)                                                         // always visible so the mode choice never "disappears"
          if ble.intervalSec > 0 {
            if ble.intervalCounting {
              let r = Int(ble.intervalRemaining.rounded())
              Text(String(format: L("Next beep in %d:%02d"), r / 60, r % 60))
                .font(.title3.weight(.bold)).monospacedDigit().foregroundStyle(Brand.accent)
            } else if ble.intervalWaiting {
              Label(L("Knock the strap or press Next to continue"), systemImage: "hand.tap.fill")
                .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
            } else {                                                                       // Once mode, not started yet
              Label(L("Press Next to start the first round"), systemImage: "play.fill")
                .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
          }
        }.frame(maxWidth: .infinity).padding(.horizontal, 14).padding(.vertical, 12).glassCard(14)
        if !ble.workoutLaps.isEmpty {
          VStack(alignment: .leading, spacing: 6) {
            SectionHeader("flag.checkered", "Laps")
            ForEach(ble.workoutLaps.reversed(), id: \.index) { lap in
              HStack(spacing: 10) {
                Text(String(format: L("Lap %d"), lap.index)).foregroundStyle(.secondary)
                Spacer()
                Text(hms(lap.durationSec)).monospacedDigit()
                if lap.distanceKm > 0.01 { Text(String(format: "%.2f km", lap.distanceKm)).font(.caption2).foregroundStyle(.tertiary).monospacedDigit() }
                if lap.avgHR > 0 { Label("\(lap.avgHR)", systemImage: "heart.fill").font(.caption2).foregroundStyle(.tertiary).monospacedDigit() }
              }.font(.subheadline)
            }
          }.frame(maxWidth: .infinity, alignment: .leading).glassCard()
        }
        HStack(spacing: 10) {                                                              // unified controls — same set as the Lock Screen
          ctrlButton(ble.workoutPaused ? "Resume" : "Pause", ble.workoutPaused ? "play.fill" : "pause.fill", ble.workoutPaused ? Brand.accent : .secondary) { ble.toggleWorkoutPause() }
          ctrlButton(ble.intervalSec > 0 ? "Next round" : "Lap", ble.intervalSec > 0 ? "forward.fill" : "flag.fill", Brand.accent) { ble.lapButton() }
          ctrlButton("Stop", "stop.fill", Brand.low) { showStopConfirm = true }                // ends the session → onChange dismisses
        }
        GuideCard(key: "workout")
      }.padding()
    }.frame(maxWidth: .infinity).navigationTitle(L("Workout")).brandCanvas()
      .confirmationDialog("End workout?", isPresented: $showStopConfirm, titleVisibility: .visible) {
        Button("End workout now", role: .destructive) { ble.stopWorkout() }
        Button("Keep recording", role: .cancel) {}
      } message: {
        Text("This finalizes the current session and saves it to your activity history.")
      }
      .sheet(isPresented: $showCustomInterval) {
        NavigationStack {
          VStack(spacing: 16) {
            Text(L("Scroll to set the round length (minutes and seconds).")).font(.subheadline)
              .foregroundStyle(.secondary).multilineTextAlignment(.center)
            HStack(spacing: 0) {
              Picker(L("Minutes"), selection: $customMin) {
                ForEach(0..<60, id: \.self) { Text("\($0)").tag($0) }
              }
              #if os(iOS)
              .pickerStyle(.wheel)
              #endif
              .frame(maxWidth: .infinity)
              Text(L("min")).font(.subheadline).foregroundStyle(.secondary)
              Picker(L("Seconds"), selection: $customSec) {
                ForEach(0..<60, id: \.self) { Text(String(format: "%02d", $0)).tag($0) }
              }
              #if os(iOS)
              .pickerStyle(.wheel)
              #endif
              .frame(maxWidth: .infinity)
              Text(L("sec")).font(.subheadline).foregroundStyle(.secondary)
            }
            Text(String(format: L("Round: %d:%02d"), customMin, customSec))
              .font(.title3.weight(.bold)).monospacedDigit().foregroundStyle(Brand.accent)
            Button {
              let total = customMin * 60 + customSec
              if total > 0 { ble.setWorkoutInterval(total) }
              showCustomInterval = false
            } label: {
              Text(L("Set interval")).font(.headline).frame(maxWidth: .infinity)
            }.buttonStyle(.borderedProminent).tint(Brand.accent)
              .disabled(customMin == 0 && customSec == 0)
            Spacer()
          }.padding().navigationTitle(L("Custom interval")).brandCanvas()
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(L("Cancel")) { showCustomInterval = false } } }
        }
        #if os(iOS)
        .presentationDetents([.medium])
        #endif
        .tint(Brand.accent).preferredColorScheme(.dark)
      }
      .onAppear { if !ble.activeWorkout { ble.startWorkout(type: type) } }
      .onChange(of: ble.activeWorkout) { active in if !active { dismiss() } }              // Stop (here OR on the Lock Screen) → leave this screen
  }
}

// MARK: - ⑨ ACTIVITIES LIST
struct ActivitiesListView: View {
  @ObservedObject var ble: WhoopBLE
  @ObservedObject private var loc = Loc.shared
  @State private var showLog = false
  @State private var sport = "All"
  @State private var selDay: Int? = nil
  @State private var pendingDeleteWorkoutID: String? = nil
  @State private var pendingDeleteWorkoutLabel = ""
  @State private var showDeleteWorkoutConfirm = false
  private func confirmDeleteWorkout(_ w: WorkoutSession) {
    pendingDeleteWorkoutID = w.id
    pendingDeleteWorkoutLabel = "\(L(w.type)) \(clockTime(w.start))"
    showDeleteWorkoutConfirm = true
  }
  func dayFor(_ idx: Int) -> Date? {
    Calendar.current.date(byAdding: .day, value: -(34 - idx), to: Calendar.current.startOfDay(for: Date()))
  }
  func sessionsOn(_ date: Date, _ w: [WorkoutSession]) -> [WorkoutSession] {
    let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"
    let ymd = f.string(from: date)
    return w.filter { f.string(from: Date(timeIntervalSince1970: $0.start)) == ymd }.sorted { $0.start < $1.start }
  }
  func chipBtn(_ t: String) -> some View {
    Button { sport = t } label: {
      Text(L(t)).font(.caption).padding(.horizontal, 12).padding(.vertical, 6)
        .background(sport == t ? Brand.accent.opacity(0.25) : Brand.hairline, in: Capsule())
        .foregroundStyle(sport == t ? Brand.accent : .secondary)
    }.buttonStyle(.plain)
  }
  /// Per-day total active minutes over the last 35 calendar days (oldest→newest) for the heatmap.
  func activityLoads(_ w: [WorkoutSession]) -> [Double] {
    let byDay = Dictionary(uniqueKeysWithValues: Analytics.activityDays(w).map { ($0.id, $0.totalSec / 60) })
    let cal = Calendar.current; let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"
    return (0..<35).reversed().compactMap { off in
      cal.date(byAdding: .day, value: -off, to: cal.startOfDay(for: Date())).map { byDay[f.string(from: $0)] ?? 0 }
    }
  }
  var body: some View {
    ScrollView {
      VStack(spacing: 10) {
        Button { showLog = true } label: {
          Label(L("Log past activity"), systemImage: "plus.circle").font(.subheadline)
            .frame(maxWidth: .infinity).padding(.vertical, 8).glassCard(14)
        }.buttonStyle(.plain)
        if ble.workouts.isEmpty {
          InsightCard(icon: Sym.workout, text: L("No activities yet — start one from Today."))
        } else {
          NavigationLink { TrainingHabitsView(ble: ble) } label: {
            HStack { Label(L("Training Habits"), systemImage: "calendar.badge.clock"); Spacer()
              Image(systemName: Sym.chevron).foregroundStyle(.tertiary) }.glassCard(16)
          }.buttonStyle(.plain)
          let allTypes = Array(Set(ble.workouts.map { $0.type })).sorted()
          let filtered = sport == "All" ? ble.workouts : ble.workouts.filter { $0.type == sport }
          ScrollView(.horizontal, showsIndicators: false) {        // filter by sport
            HStack(spacing: 8) { chipBtn("All"); ForEach(allTypes, id: \.self) { chipBtn($0) } }
          }
          VStack(alignment: .leading, spacing: 8) {                // Strava-style activity heatmap (tap a day)
            SectionHeader(Sym.trends, "Last 5 weeks")
            CalendarHeatmap(values: activityLoads(filtered),
              colorFor: { v in v <= 0 ? Brand.hairline : Brand.accent.opacity(min(1, 0.3 + v / 90 * 0.7)) },
              onTap: { selDay = (selDay == $0 ? nil : $0) }, selected: selDay)
            if let idx = selDay, let d = dayFor(idx) {             // selected-day breakdown
              Divider().overlay(Brand.hairline)
              Text(prettyDay(ymdString(d))).font(.caption.weight(.semibold))
              let sess = sessionsOn(d, filtered)
              if sess.isEmpty { Text(L("No activity that day.")).font(.caption2).foregroundStyle(.secondary) }
              else {
                ForEach(sess) { w in
                  NavigationLink { ActivityDetailView(ble: ble, w: w) } label: {
                    HStack { Text(L(w.type)).font(.caption); Spacer()
                      Text(hms(w.durationSec)).font(.caption2).foregroundStyle(.secondary)
                      Text(String(format: "%.1f", w.strain)).font(.caption.weight(.semibold)) }
                  }.buttonStyle(.plain)
                }
              }
            } else {
              Text(L("Each cell = a day; tap a day to see it.")).font(.caption2).foregroundStyle(.tertiary)
            }
          }.frame(maxWidth: .infinity, alignment: .leading).glassCard()
          let sports = Analytics.activityByType(filtered, sinceDays: 30, now: Date().timeIntervalSince1970)
          if !sports.isEmpty {                                   // per-sport rollup → tap for SportDetail
            VStack(alignment: .leading, spacing: 8) {
              SectionHeader(Sym.trends, "By sport (30 days)")
              ForEach(sports) { s in
                NavigationLink { SportDetailView(ble: ble, type: s.type) } label: {
                  HStack { Text(L(s.type)).font(.subheadline); Spacer()
                    Text("\(s.count)×").font(.caption).foregroundStyle(.secondary)
                    Text(hms(s.totalSec)).font(.caption).foregroundStyle(.secondary)
                    Text(String(format: L("avg %.1f"), s.avgStrain)).font(.caption).foregroundStyle(.secondary)
                    Image(systemName: Sym.chevron).font(.caption2).foregroundStyle(.tertiary) }
                }.buttonStyle(.plain)
              }
            }.frame(maxWidth: .infinity, alignment: .leading).glassCard()
          }
          ForEach(Analytics.activityDays(filtered)) { day in    // grouped by day (newest first)
            VStack(alignment: .leading, spacing: 8) {
              HStack { Text(prettyDay(day.date)).font(.subheadline.weight(.semibold)); Spacer()
                Text("\(day.count) · \(hms(day.totalSec)) · \(Int(day.totalKcal)) kcal").font(.caption2).foregroundStyle(.secondary) }
              ForEach(day.sessions) { w in
                NavigationLink { ActivityDetailView(ble: ble, w: w) } label: {
                  HStack(spacing: 10) {
                    Image(systemName: Sym.workout).foregroundStyle(Brand.accent)
                    VStack(alignment: .leading, spacing: 1) {
                      Text(L(w.type)).font(.subheadline)
                      Text("\(clockTime(w.start)) → \(clockTime(w.end))").font(.caption2).foregroundStyle(.tertiary)
                    }
                    Spacer()
                    Text(hms(w.durationSec)).font(.caption2).foregroundStyle(.secondary)
                    Text(String(format: "%.1f", w.strain)).font(.subheadline.weight(.semibold))
                    Image(systemName: Sym.chevron).font(.caption2).foregroundStyle(.tertiary)
                  }
                }.buttonStyle(.plain)
                .contextMenu { Button(role: .destructive) { confirmDeleteWorkout(w) } label: { Label(L("Delete"), systemImage: "trash") } }
              }
            }.frame(maxWidth: .infinity, alignment: .leading).glassCard()
          }
        }
      }.padding()
    }.navigationTitle(L("Activities")).brandCanvas()
    .sheet(isPresented: $showLog) { ManualLogSheet(ble: ble) }
    .confirmationDialog("Delete workout?", isPresented: $showDeleteWorkoutConfirm, titleVisibility: .visible) {
      Button("Delete workout", role: .destructive) {
        if let id = pendingDeleteWorkoutID { ble.deleteWorkout(id) }
        pendingDeleteWorkoutID = nil
        pendingDeleteWorkoutLabel = ""
      }
      Button("Cancel", role: .cancel) {
        pendingDeleteWorkoutID = nil
        pendingDeleteWorkoutLabel = ""
      }
    } message: {
      Text("This removes\(pendingDeleteWorkoutLabel.isEmpty ? " this workout" : " \(pendingDeleteWorkoutLabel)") from activity history and trends.")
    }
  }
}

// MARK: - Manual activity log (P4) — reconstruct from the all-day HR ring
struct ManualLogSheet: View {
  @ObservedObject var ble: WhoopBLE
  @ObservedObject private var loc = Loc.shared
  @Environment(\.dismiss) private var dismiss
  @State private var type = "Run"
  @State private var start = Date().addingTimeInterval(-3600)
  @State private var end = Date()
  @State private var err = false
  var body: some View {
    NavigationStack {
      VStack(alignment: .leading, spacing: 18) {
        Menu {
          ForEach(ActivityPickerView.types, id: \.0) { (t, _) in
            Button(L(t)) { type = t } }
        } label: { HStack { Text(L("Type")); Spacer(); Text(L(type)).foregroundStyle(Brand.accent)
          Image(systemName: Sym.chevron).font(.caption2).foregroundStyle(.tertiary) }.glassCard(14) }
        DatePicker(L("Start"), selection: $start).glassCard(14)
        DatePicker(L("End"), selection: $end).glassCard(14)
        if err {
          Text(L("No recorded heart-rate in that window — the strap must have been worn & connected then."))
            .foregroundStyle(Brand.low).font(.caption)
        }
        Text(L("Manual log rebuilds strain/zones/calories from the heart-rate recorded during that time."))
          .font(.caption2).foregroundStyle(.tertiary)
        Button {
          if ble.logActivity(type: type, start: start, end: end) { dismiss() } else { err = true }
        } label: { Label(L("Add activity"), systemImage: "checkmark.circle.fill").font(.headline)
          .frame(maxWidth: .infinity).padding(.vertical, 10)
          .background(Brand.accent.opacity(0.15), in: RoundedRectangle(cornerRadius: 14)) }.buttonStyle(.plain)
        Spacer()
      }.padding().brandCanvas().navigationTitle(L("Log activity"))
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button(L("Cancel")) { dismiss() } } }
    }
  }
}

// MARK: - ⑧ ACTIVITY DETAIL
struct ActivityDetailView: View {
  @ObservedObject var ble: WhoopBLE
  let w: WorkoutSession
  @Environment(\.dismiss) private var dismiss
  @State private var showDeleteConfirm = false     // tester bug: an added activity had no delete anywhere but the list's long-press
  func teBar(_ label: String, _ v: Double, _ tint: Color) -> some View {
    HStack(spacing: 8) {
      Text(L(label)).font(.caption2).foregroundStyle(.secondary).frame(width: 72, alignment: .leading)
      GeometryReader { g in
        ZStack(alignment: .leading) {
          Capsule().fill(Brand.hairline).frame(height: 6)
          Capsule().fill(tint).frame(width: g.size.width * CGFloat(v / 5), height: 6)
        }
      }.frame(height: 6)
      Text(String(format: "%.1f", v)).font(.caption2.weight(.semibold)).frame(width: 28, alignment: .trailing)
    }
  }
  var body: some View {
    let zoneMin = w.zoneSec.map { $0 / 60 }
    let aeTE = Physiology.trainingEffectAerobic(zoneMin: zoneMin)
    let anTE = Physiology.trainingEffectAnaerobic(zoneMin: zoneMin)
    let band = Physiology.strainBand(w.strain)
    let rec = ble.recovery?.recovery ?? ble.historyDays.last?.recovery ?? 50
    let recH = Physiology.recoveryHours(strain: w.strain, recovery: rec)
    let moderate = zoneMin.count > 2 ? zoneMin[1] + zoneMin[2] : 0
    let vigorous = zoneMin.count > 4 ? zoneMin[3] + zoneMin[4] : 0
    let hrvDelta: Double? = (w.hrvPre).flatMap { p in w.hrvPost.map { ($0 - p) / max(p, 1) * 100 } }
    // peer comparison vs this user's OTHER sessions
    let others = ble.workouts.filter { $0.id != w.id }.map(\.strain)
    let avgStrain = others.isEmpty ? nil : others.reduce(0, +) / Double(others.count)
    let dominant = vigorous > moderate ? L("anaerobic-dominant (high intensity)") : L("aerobic-dominant (endurance)")
    ScrollView {
      VStack(spacing: 16) {
        VStack(spacing: 4) {
          Text(String(format: "%.1f", w.strain)).font(.system(size: 44, weight: .bold, design: .rounded))
          Text("\(L(w.type)) · \(L(band))").font(.subheadline).foregroundStyle(.secondary)
          Text("\(prettyDay(ymdString(Date(timeIntervalSince1970: w.start)))) · \(clockTime(w.start)) → \(clockTime(w.end))")
            .font(.caption).foregroundStyle(.tertiary)
        }.frame(maxWidth: .infinity).glassCard()
        .overlay(alignment: .topTrailing) { InfoButton(key: "strain").padding(14) }
        StatRow(stats: [("Time", hms(w.durationSec)), ("Avg HR", "\(w.hrAvg)"),
                        ("Max HR", "\(w.hrMax)"), ("Min HR", "\(w.hrMin)")]).glassCard()
        if !w.laps.isEmpty {
          VStack(alignment: .leading, spacing: 6) {
            SectionHeader("flag.checkered", "Laps")
            ForEach(w.laps, id: \.index) { lap in
              HStack(spacing: 10) {
                Text(String(format: L("Lap %d"), lap.index)).foregroundStyle(.secondary)
                Spacer()
                Text(hms(lap.durationSec)).monospacedDigit()
                if lap.distanceKm > 0.01 { Text(String(format: "%.2f km", lap.distanceKm)).font(.caption2).foregroundStyle(.tertiary).monospacedDigit() }
                if lap.avgHR > 0 { Label("\(lap.avgHR)", systemImage: "heart.fill").font(.caption2).foregroundStyle(.tertiary) }
              }.font(.subheadline)
            }
          }.frame(maxWidth: .infinity, alignment: .leading).glassCard()
        }
        ChartCoachCard(icon: Sym.strainIcon, title: "Time in Zones", prompt: L("Break down this workout — how hard was it, and how should I train and recover next?")) {
          VStack(alignment: .leading, spacing: 8) {
            ZoneBarView(minutes: zoneMin)
            HStack { Text(String(format: L("Intensity %.0f pts"), moderate + vigorous * 2)).font(.caption2)
              Spacer(); Text(String(format: "%.0f kcal", w.kcal)).font(.caption2) }.foregroundStyle(.secondary)
          }
        }
        VStack(alignment: .leading, spacing: 6) {                 // D4/D5 — per-activity calories + method + MET
          SectionHeader(Sym.calories, "Calories")
          StatRow(stats: [("kcal", String(format: "%.0f", w.kcal)),
                          ("kcal/min", String(format: "%.1f", w.kcal / max(1, w.durationSec / 60))),
                          ("MET", String(format: "%.1f", Physiology.metForActivity(w.type)))])
          if w.steps > 0 {                                         // G2: movement-based distance/steps (walk/run)
            Text(w.distanceKm > 0 ? String(format: L("%d steps · %.2f km (from cadence)"), w.steps, w.distanceKm)
                                  : String(format: L("%d steps"), w.steps))
              .font(.caption2).foregroundStyle(.secondary)
          }
          Text(w.kcalMethod == "MET"
            ? L("HR stayed near rest → counted by activity-type MET (HR-based burn isn't reliable when HR doesn't rise).")
            : L("Counted from heart rate (steady elevated effort — where HR-based energy is reliable)."))
            .font(.caption2).foregroundStyle(.tertiary)
        }.frame(maxWidth: .infinity, alignment: .leading).glassCard()
        VStack(alignment: .leading, spacing: 8) {
          SectionHeader(Sym.bolt, "Training Effect")
          teBar("Aerobic", aeTE, Brand.high)
          teBar("Anaerobic", anTE, Brand.low)
          Text(String(format: L("Recovery time ~%.0f h"), recH)).font(.caption2).foregroundStyle(.secondary)
        }.frame(maxWidth: .infinity, alignment: .leading).glassCard()
        if let pre = w.hrvPre, let post = w.hrvPost {
          VStack(alignment: .leading, spacing: 4) {
            StatRow(stats: [("HRV pre", String(format: "%.0f", pre)), ("HRV post", String(format: "%.0f", post)),
                            ("Δ", hrvDelta.map { String(format: "%+.0f%%", $0) } ?? "--")])
            Text(L("A larger HRV drop = a bigger autonomic cost from this session.")).font(.caption2).foregroundStyle(.tertiary)
          }.glassCard()
        }
        VStack(alignment: .leading, spacing: 6) {                 // rule-based session analysis
          HStack(spacing: 6) { Image(systemName: "sparkles").font(.caption).foregroundStyle(Brand.accent)
            Text(L("Session analysis")).font(.subheadline.weight(.semibold)) }
          Text("\(L(band)) · \(dominant)").font(.callout.weight(.semibold))
          if let a = avgStrain {
            let rel = w.strain > a + 1 ? L("harder than") : (w.strain < a - 1 ? L("easier than") : L("about the same as"))
            Text("\(L("Strain")) \(String(format: "%.1f", w.strain)) — \(rel) \(L("your average")) \(String(format: "%.1f", a)).")
              .font(.caption).foregroundStyle(.secondary)
          }
          Text(String(format: L("Plan ~%.0f h before your next hard session."), recH)).font(.caption).foregroundStyle(.secondary)
        }.frame(maxWidth: .infinity, alignment: .leading).glassCard()
        GuideCard(key: "strain")
      }.padding()
    }.navigationTitle(L("Activity")).brandCanvas()
    .toolbar {
      ToolbarItem(placement: .primaryAction) {
        Menu {
          Button(role: .destructive) { showDeleteConfirm = true } label: { Label(L("Delete workout"), systemImage: "trash") }
        } label: { Image(systemName: "ellipsis.circle") }
      }
    }
    .confirmationDialog(L("Delete workout?"), isPresented: $showDeleteConfirm, titleVisibility: .visible) {
      Button(L("Delete workout"), role: .destructive) { ble.deleteWorkout(w.id); dismiss() }
      Button(L("Cancel"), role: .cancel) {}
    } message: {
      Text(L("This removes it from activity history and trends."))
    }
  }
}

extension View {
  /// Numeric keypad on iOS; no-op on macOS (keyboardType is iOS-only — WhoopUI builds both platforms).
  @ViewBuilder func numericKeyboard() -> some View {
    #if os(iOS)
    self.keyboardType(.numberPad)
    #else
    self
    #endif
  }
  /// Disable auto-capitalization on iOS (the modifier is iOS-only); no-op on macOS.
  @ViewBuilder func noAutocap() -> some View {
    #if os(iOS)
    self.textInputAutocapitalization(.never)
    #else
    self
    #endif
  }
}

// MARK: - Quick Meal (AI) — minimal-tap logging: describe (type/voice) OR photo → AI estimates kcal → auto-adds.
struct QuickMealView: View {
  @ObservedObject var ble: WhoopBLE
  @ObservedObject private var loc = Loc.shared
  @Environment(\.dismiss) private var dismiss
  @State private var desc = ""
  @State private var busy = false
  @State private var err = false
  @State private var showCamera = false
  @State private var photoItem: PhotosPickerItem? = nil          // upload-from-library (alongside the camera)
  @State private var lastName = ""; @State private var lastKcal = 0.0; @State private var lastId = ""
  @State private var lastEstimate: MealEstimate? = nil
  func handle(_ est: MealEstimate?) {
    busy = false
    guard let est = est else { err = true; return }
    ble.addIntakeEntry(est, meal: ble.mealByTime())
    lastEstimate = est
    lastName = est.name; lastKcal = est.nutrition.kcal; lastId = ble.intakeEntriesToday().last?.id ?? ""
    err = false; desc = ""
  }
  var body: some View {
    NavigationStack {
      ScrollView { VStack(spacing: 18) {
        if !ble.aiEnabled {
          InsightCard(icon: Sym.coach, text: L("Quick Meal uses AI — enable the AI coach and add your API key in Settings."))
        } else {
          VStack(alignment: .leading, spacing: 8) {                  // 1) describe (type / voice)
            Text(L("Describe what you ate")).font(.subheadline.weight(.semibold))
            TextField(L("e.g. chicken rice and an iced coffee"), text: $desc, axis: .vertical).lineLimit(2...4)
              .padding(10).background(Brand.hairline, in: RoundedRectangle(cornerRadius: 10))
            Text(L("Type, or tap the 🎤 on the keyboard to speak.")).font(.caption2).foregroundStyle(.tertiary)
            Button { Task { busy = true; err = false; handle(await ble.estimateMealText(desc)) } } label: {
              Label(L("Estimate with AI"), systemImage: "sparkles").font(.subheadline.weight(.semibold))
                .frame(maxWidth: .infinity).padding(.vertical, 12).background(Brand.accent.opacity(0.18), in: RoundedRectangle(cornerRadius: 12))
            }.buttonStyle(.plain).disabled(desc.isEmpty || busy)
          }.frame(maxWidth: .infinity, alignment: .leading).glassCard()
          if ble.aiVisionEnabled {
            Button { showCamera = true } label: {                    // 2a) take a photo
              Label(L("Take a photo of your meal"), systemImage: "camera.fill").font(.subheadline.weight(.semibold))
                .frame(maxWidth: .infinity).padding(.vertical, 14).background(Brand.accent.opacity(0.18), in: RoundedRectangle(cornerRadius: 14))
            }.buttonStyle(.plain)
            PhotosPicker(selection: $photoItem, matching: .images) {  // 2b) upload from library
              Label(L("Upload a photo from your library"), systemImage: "photo.on.rectangle").font(.subheadline.weight(.semibold))
                .frame(maxWidth: .infinity).padding(.vertical, 14).background(Brand.accent.opacity(0.18), in: RoundedRectangle(cornerRadius: 14))
            }.buttonStyle(.plain)
            Text("Meal photos are sent to your chosen AI provider for calorie estimation and are not stored in the food log.")
              .font(.caption2).foregroundStyle(.tertiary).frame(maxWidth: .infinity, alignment: .leading)
          } else {
            Button { AppRouter.shared.openSettings = true } label: {
              Label("Photo upload is off", systemImage: "lock.fill").font(.headline)
                .frame(maxWidth: .infinity).padding(.vertical, 16).background(Brand.hairline, in: RoundedRectangle(cornerRadius: 14))
            }.buttonStyle(.plain).foregroundStyle(.secondary)
          }
          if busy { HStack { ProgressView(); Text(L("AI is estimating…")).font(.caption).foregroundStyle(.secondary) } }
          if err { Text(L("Couldn't estimate — try describing it differently, or use the Food log.")).font(.caption).foregroundStyle(Brand.low) }
          if !lastId.isEmpty {                                        // auto-added result + breakdown + Undo
            VStack(alignment: .leading, spacing: 12) {
              HStack(spacing: 8) { Image(systemName: "checkmark.circle.fill").foregroundStyle(Brand.high)
                Text(String(format: L("Added %@ — %.0f kcal to %@"), L(lastName), lastKcal, L(ble.mealByTime()))).font(.subheadline) }
              if let est = lastEstimate, est.nutrition.proteinG != nil || est.nutrition.carbsG != nil || est.nutrition.fatG != nil {
                MealBreakdownView(est: est)
              }
              Button(L("Undo")) { ble.removeIntakeEntry(lastId); lastId = ""; lastEstimate = nil }.font(.caption).foregroundStyle(Brand.low)
            }.frame(maxWidth: .infinity, alignment: .leading).glassCard()
          }
          let macros = ble.todayMacros                                // P2: daily macro progress vs target
          if macros.consumed.proteinG != nil || macros.consumed.carbsG != nil || macros.consumed.fatG != nil {
            MacrosTodayView(consumed: macros.consumed, target: macros.target).frame(maxWidth: .infinity, alignment: .leading).glassCard()
          }
          Text(L("Tip: one line is enough — AI handles the rest. No need to pick portions or search a database."))
            .font(.caption2).foregroundStyle(.tertiary)
        }
      }.padding() }
      .navigationTitle(L("Quick Meal")).brandCanvas()
      .toolbar { ToolbarItem(placement: .confirmationAction) { Button(L("Done")) { dismiss() } } }
      .sheet(isPresented: $showCamera) {
        CameraPicker { data in
          showCamera = false
          Task { busy = true; err = false
            if let b64 = jpegBase64(data) { handle(await ble.estimateMealPhoto(jpegBase64: b64)) } else { busy = false; err = true } }
        }
      }
      .onChange(of: photoItem) { _ in                            // uploaded a library photo → same AI estimate as the camera
        guard photoItem != nil else { return }
        Task { busy = true; err = false
          if let data = try? await photoItem?.loadTransferable(type: Data.self), let b64 = jpegBase64(data) {
            handle(await ble.estimateMealPhoto(jpegBase64: b64))
          } else { busy = false; err = true }
          photoItem = nil
        }
      }
    }
  }
}

/// Per-meal nutrition breakdown (s#7 p14c) — a stacked macro bar, P/C/F gram boxes, the FDA-core sub-nutrients
/// (sugar/fiber/sat-fat/sodium), a health-score badge, dietary/allergen tag chips, and the per-ingredient list.
struct MealBreakdownView: View {
  let est: MealEstimate
  private func gram(_ v: Double?) -> String { v.map { String(format: "%.0f g", $0) } ?? "—" }
  var body: some View {
    let n = est.nutrition
    let p = n.proteinG ?? 0, c = n.carbsG ?? 0, f = n.fatG ?? 0
    let pk = p * 4, ck = c * 4, fk = f * 9, mk = max(1, pk + ck + fk)   // macro-kcal shares for the proportion bar
    VStack(alignment: .leading, spacing: 12) {
      if pk + ck + fk > 0 {
        GeometryReader { geo in
          HStack(spacing: 0) {
            Rectangle().fill(Brand.high).frame(width: pk / mk * geo.size.width)
            Rectangle().fill(Brand.accent).frame(width: ck / mk * geo.size.width)
            Rectangle().fill(Brand.low).frame(width: fk / mk * geo.size.width)
          }
        }.frame(height: 8).clipShape(Capsule())
      }
      HStack(spacing: 10) {
        macroBox(L("Protein"), n.proteinG, Brand.high)
        macroBox(L("Carbs"), n.carbsG, Brand.accent)
        macroBox(L("Fat"), n.fatG, Brand.low)
      }
      let subs: [(String, String)] = [("Sugar", n.sugarG.map { gram($0) }), ("Fiber", n.fiberG.map { gram($0) }),
        ("Sat fat", n.satFatG.map { gram($0) }), ("Sodium", n.sodiumMg.map { String(format: "%.0f mg", $0) })]
        .compactMap { (l, v) in v.map { (l, $0) } }
      if !subs.isEmpty {
        HStack(spacing: 8) {
          ForEach(subs, id: \.0) { s in
            VStack(spacing: 1) { Text(s.1).font(.caption.weight(.semibold)); Text(L(s.0)).font(.caption2).foregroundStyle(.secondary) }
              .frame(maxWidth: .infinity)
          }
        }
      }
      if est.healthScore != nil || !est.tags.isEmpty {
        ScrollView(.horizontal, showsIndicators: false) {
          HStack(spacing: 6) {
            if let h = est.healthScore {
              let col = h >= 70 ? Brand.high : (h >= 40 ? Color.orange : Brand.low)
              Label(String(format: L("Health %d"), h), systemImage: "heart.fill").font(.caption2.weight(.bold))
                .foregroundStyle(col).padding(.horizontal, 8).padding(.vertical, 4).background(col.opacity(0.15), in: Capsule())
            }
            ForEach(est.tags, id: \.self) { t in
              Text(L(t)).font(.caption2).padding(.horizontal, 8).padding(.vertical, 4)
                .background(Brand.hairline, in: Capsule()).foregroundStyle(.secondary)
            }
          }
        }
      }
      if est.items.count > 1 {
        Divider()
        ForEach(est.items) { it in
          HStack(spacing: 6) {
            Text(it.name).font(.caption)
            if let a = it.amountG { Text(String(format: "%.0f g", a)).font(.caption2).foregroundStyle(.tertiary) }
            Spacer()
            Text(String(format: "%.0f kcal", it.kcal)).font(.caption.weight(.semibold)).monospacedDigit()
          }
        }
      }
    }
  }
  @ViewBuilder func macroBox(_ l: String, _ v: Double?, _ c: Color) -> some View {
    VStack(spacing: 2) {
      Text(v.map { String(format: "%.0f g", $0) } ?? "—").font(.subheadline.weight(.bold)).foregroundStyle(c)
      Text(l).font(.caption2).foregroundStyle(.secondary)
    }.frame(maxWidth: .infinity).padding(.vertical, 8).background(c.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
  }
}

/// Food-log entry detail — the full breakdown (per-item macros + health + tags), reached by tapping a row in the
/// Food log. Reconstructs a MealEstimate from the stored entry so it renders exactly like the Quick Meal result.
struct FoodEntryDetailView: View {
  let ble: WhoopBLE
  let entry: IntakeEntry
  @ObservedObject private var loc = Loc.shared
  @Environment(\.dismiss) private var dismiss
  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 16) {
        HStack(alignment: .firstTextBaseline) {
          Text(L(entry.name)).font(.title3.weight(.bold))
          Spacer()
          Text(String(format: "%.0f kcal", entry.kcal)).font(.headline).foregroundStyle(.secondary)
        }
        Text(L(entry.meal)).font(.caption).foregroundStyle(.secondary)
        if entry.nutrition != nil || (entry.items?.isEmpty == false) {
          MealBreakdownView(est: entry.mealEstimate).frame(maxWidth: .infinity, alignment: .leading).glassCard()
        } else {
          Text(L("No nutrition breakdown for this entry — it was logged as calories only. Log via Quick Meal (photo) or a barcode to capture macros."))
            .font(.caption).foregroundStyle(.secondary).glassCard()
        }
        Button(role: .destructive) { ble.removeIntakeEntry(entry.id); dismiss() } label: {
          Label(L("Remove from log"), systemImage: "trash").font(.subheadline).frame(maxWidth: .infinity).padding(.vertical, 10)
        }.buttonStyle(.plain).foregroundStyle(Brand.low).glassCard()
      }.padding()
    }
    .navigationTitle(L("Food")).brandCanvas()
    #if os(iOS)
    .navigationBarTitleDisplayMode(.inline)
    #endif
  }
}

/// Today's macros vs the user's targets — P/C/F progress bars (P2). Shown when at least one logged entry carries a
/// nutrition breakdown, so the daily total only counts foods we actually have macros for.
struct MacrosTodayView: View {
  let consumed: NutritionFacts
  let target: MacroTargets
  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      Label(L("Macros today"), systemImage: "fork.knife").font(.subheadline.weight(.semibold))
      bar(L("Protein"), consumed.proteinG, target.proteinG, Brand.high)
      bar(L("Carbs"), consumed.carbsG, target.carbsG, Brand.accent)
      bar(L("Fat"), consumed.fatG, target.fatG, Brand.low)
    }
  }
  @ViewBuilder func bar(_ l: String, _ c: Double?, _ t: Double, _ color: Color) -> some View {
    let cv = c ?? 0
    VStack(alignment: .leading, spacing: 3) {
      HStack { Text(l).font(.caption.weight(.semibold)); Spacer()
        Text(String(format: "%.0f / %.0f g", cv, t)).font(.caption2).foregroundStyle(.secondary).monospacedDigit() }
      GeometryReader { geo in
        ZStack(alignment: .leading) {
          Capsule().fill(color.opacity(0.15)).frame(height: 6)
          Capsule().fill(color).frame(width: (t > 0 ? min(1, cv / t) : 0) * geo.size.width, height: 6)
        }
      }.frame(height: 6)
    }
  }
}

#if os(iOS)
struct CameraPicker: UIViewControllerRepresentable {
  var onImage: (Data) -> Void
  func makeUIViewController(context: Context) -> UIImagePickerController {
    let p = UIImagePickerController()
    p.sourceType = UIImagePickerController.isSourceTypeAvailable(.camera) ? .camera : .photoLibrary
    p.delegate = context.coordinator
    return p
  }
  func updateUIViewController(_ vc: UIImagePickerController, context: Context) {}
  func makeCoordinator() -> Coord { Coord(onImage: onImage) }
  class Coord: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
    let onImage: (Data) -> Void
    init(onImage: @escaping (Data) -> Void) { self.onImage = onImage }
    func imagePickerController(_ picker: UIImagePickerController,
                               didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
      if let img = info[.originalImage] as? UIImage, let d = img.jpegData(compressionQuality: 0.5) { onImage(d) }
      picker.dismiss(animated: true)
    }
    func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { picker.dismiss(animated: true) }
  }
}
#else
struct CameraPicker: View { var onImage: (Data) -> Void; var body: some View { Text("Camera needs iOS.") } }
#endif

// MARK: - F1-F3 — low-friction food logging: meal buckets + one-tap (recents/favorites/common) + barcode + AI photo.
struct MealLogView: View {
  @ObservedObject var ble: WhoopBLE
  @ObservedObject private var loc = Loc.shared
  @Environment(\.dismiss) private var dismiss
  @State private var addMeal = ""
  @State private var showAdd = false
  @State private var pendingDeleteFoodID: String? = nil
  @State private var pendingDeleteFoodLabel = ""
  @State private var showDeleteFoodConfirm = false
  func mealSum(_ meal: String) -> Double { ble.intakeEntriesToday().filter { $0.meal == meal }.reduce(0) { $0 + $1.kcal } }
  /// One-line P/C/F summary for an entry that carries a macro breakdown.
  func macroLine(_ n: NutritionFacts) -> String {
    var parts: [String] = []
    if let p = n.proteinG { parts.append(String(format: "P %.0f", p)) }
    if let c = n.carbsG { parts.append(String(format: "C %.0f", c)) }
    if let f = n.fatG { parts.append(String(format: "F %.0f", f)) }
    return parts.isEmpty ? "" : parts.joined(separator: " · ") + " g"
  }
  var body: some View {
    NavigationStack {
      List {
        Section { HStack { Text(L("Total today")).font(.headline); Spacer()
          Text(String(format: "%.0f kcal", ble.intakeToday ?? 0)).font(.headline) } }
        let macros = ble.todayMacros                              // P2: daily macro progress vs target
        if macros.consumed.proteinG != nil || macros.consumed.carbsG != nil || macros.consumed.fatG != nil {
          Section { MacrosTodayView(consumed: macros.consumed, target: macros.target) }
        }
        ForEach(Meal.all, id: \.self) { meal in
          Section {
            ForEach(ble.intakeEntriesToday().filter { $0.meal == meal }) { e in
              NavigationLink { FoodEntryDetailView(ble: ble, entry: e) } label: {
                HStack(alignment: .top) {
                  VStack(alignment: .leading, spacing: 2) {
                    Text(e.name)
                    if let n = e.nutrition, !macroLine(n).isEmpty {
                      HStack(spacing: 6) {
                        Text(macroLine(n)).font(.caption2).foregroundStyle(.secondary)
                        if let h = e.healthScore {
                          let col = h >= 70 ? Brand.high : (h >= 40 ? Color.orange : Brand.low)
                          Circle().fill(col).frame(width: 6, height: 6)
                        }
                      }
                    }
                  }
                  Spacer()
                  Text(String(format: "%.0f", e.kcal)).foregroundStyle(.secondary)
                }
              }
                .swipeActions {
                  Button(role: .destructive) {
                    pendingDeleteFoodID = e.id
                    pendingDeleteFoodLabel = e.name
                    showDeleteFoodConfirm = true
                  } label: { Label(L("Delete"), systemImage: "trash") }
                }
            }
            Button { addMeal = meal; showAdd = true } label: { Label(L("Add food"), systemImage: "plus.circle") }
          } header: {
            HStack { Text(L(meal)); Spacer(); if mealSum(meal) > 0 { Text(String(format: "%.0f kcal", mealSum(meal))).foregroundStyle(.secondary) } }
          }
        }
      }
      .navigationTitle(L("Food log")).brandCanvas().toolbar { ToolbarItem(placement: .confirmationAction) { Button(L("Done")) { dismiss() } } }
      .sheet(isPresented: $showAdd) { AddFoodSheet(ble: ble, meal: addMeal) }
      .confirmationDialog("Delete food entry?", isPresented: $showDeleteFoodConfirm, titleVisibility: .visible) {
        Button("Delete food entry", role: .destructive) {
          if let id = pendingDeleteFoodID { ble.removeIntakeEntry(id) }
          pendingDeleteFoodID = nil
          pendingDeleteFoodLabel = ""
        }
        Button("Cancel", role: .cancel) {
          pendingDeleteFoodID = nil
          pendingDeleteFoodLabel = ""
        }
      } message: {
        Text("This removes\(pendingDeleteFoodLabel.isEmpty ? " this food entry" : " \(pendingDeleteFoodLabel)") from today's intake log.")
      }
    }
  }
}

struct AddFoodSheet: View {
  @ObservedObject var ble: WhoopBLE
  @ObservedObject private var loc = Loc.shared
  let meal: String
  @Environment(\.dismiss) private var dismiss
  @State private var name = ""
  @State private var kcalText = ""
  @State private var showScanner = false
  @State private var photoItem: PhotosPickerItem? = nil
  @State private var busy = false
  @State private var err = false
  func add(_ n: String, _ k: Double) { ble.addIntakeEntry(meal: meal, name: n, kcal: k); dismiss() }
  func addEstimate(_ est: MealEstimate) { ble.addIntakeEntry(est, meal: meal); dismiss() }
  func addEntry(_ e: IntakeEntry) {                          // re-add a chip preserving its nutrition (if any)
    if e.nutrition != nil || (e.items?.isEmpty == false) { ble.addIntakeEntry(e.mealEstimate, meal: meal) }
    else { ble.addIntakeEntry(meal: meal, name: e.name, kcal: e.kcal) }
    dismiss()
  }
  func macroMini(_ n: NutritionFacts) -> String? {
    var p: [String] = []
    if let v = n.proteinG { p.append(String(format: "P%.0f", v)) }
    if let v = n.carbsG { p.append(String(format: "C%.0f", v)) }
    if let v = n.fatG { p.append(String(format: "F%.0f", v)) }
    return p.isEmpty ? nil : p.joined(separator: " ")
  }
  func chips(_ title: String, _ items: [IntakeEntry]) -> some View {
    Group {
      if !items.isEmpty {
        VStack(alignment: .leading, spacing: 6) {
          Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
          LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 8)], spacing: 8) {
            ForEach(items) { e in
              Button { addEntry(e) } label: {
                VStack(alignment: .leading, spacing: 2) {
                  HStack { Text(L(e.name)).font(.caption).lineLimit(1); Spacer()
                    Text(String(format: "%.0f", e.kcal)).font(.caption2).foregroundStyle(.secondary) }
                  if let n = e.nutrition, let line = macroMini(n) { Text(line).font(.caption2).foregroundStyle(.tertiary) }
                }.padding(.horizontal, 10).padding(.vertical, 8).glassCard(10)
              }.buttonStyle(.plain)
            }
          }
        }
      }
    }
  }
  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(alignment: .leading, spacing: 16) {
          HStack {                                                   // quick manual
            TextField(L("Food name"), text: $name).padding(8).background(Brand.hairline, in: RoundedRectangle(cornerRadius: 8))
            TextField(L("kcal"), text: $kcalText).numericKeyboard().frame(width: 64)
              .padding(8).background(Brand.hairline, in: RoundedRectangle(cornerRadius: 8))
            Button(L("Add")) { if let k = Double(kcalText), k > 0 { add(name.isEmpty ? L("Food") : name, k) } }
              .font(.subheadline.weight(.semibold)).buttonStyle(.plain).foregroundStyle(Brand.accent)
          }
          HStack(spacing: 10) {                                      // F2 barcode + F3 photo
            Button { showScanner = true } label: { Label(L("Scan barcode"), systemImage: "barcode.viewfinder").font(.caption).frame(maxWidth: .infinity).padding(.vertical, 10).glassCard(10) }.buttonStyle(.plain)
            if ble.aiVisionEnabled {
              PhotosPicker(selection: $photoItem, matching: .images) { Label(L("Photo estimate"), systemImage: "camera").font(.caption).frame(maxWidth: .infinity).padding(.vertical, 10).glassCard(10) }
            } else {                                                 // no API key / no photo consent → locked; tap routes to Settings
              Button { AppRouter.shared.openSettings = true } label: { Label(L("Photo estimate"), systemImage: "lock.fill").font(.caption).frame(maxWidth: .infinity).padding(.vertical, 10).glassCard(10).foregroundStyle(.secondary) }.buttonStyle(.plain)
            }
          }
          Text(ble.aiVisionEnabled
               ? "Photo estimate sends the selected meal image to your chosen AI provider and does not save the image."
               : "Photo estimate is locked until AI coach and AI photo uploads are enabled in Settings.")
            .font(.caption2).foregroundStyle(.tertiary)
          if busy { HStack { ProgressView(); Text(L("Estimating…")).font(.caption).foregroundStyle(.secondary) } }
          if err { Text(L("Couldn't read that — try the manual entry.")).font(.caption2).foregroundStyle(Brand.low) }
          chips(L("Recents"), ble.recentFoods())
          chips(L("Favorites"), ble.favoriteFoods)
          chips(L("Common foods"), CommonFoods.items.map { IntakeEntry(id: $0.name, meal: meal, name: $0.name, kcal: $0.kcal, ts: 0,
            nutrition: NutritionFacts(kcal: $0.kcal, proteinG: $0.protein, carbsG: $0.carbs, fatG: $0.fat)) })
        }.padding()
      }
      .navigationTitle(L(meal)).brandCanvas()
      .toolbar { ToolbarItem(placement: .cancellationAction) { Button(L("Cancel")) { dismiss() } } }
      .sheet(isPresented: $showScanner) {
        BarcodeScannerView { code in
          showScanner = false
          Task { busy = true; err = false
            if let r = await ble.lookupBarcode(code) { addEstimate(r) } else { err = true }
            busy = false }
        }
      }
      .onChange(of: photoItem) { _ in
        guard photoItem != nil else { return }
        Task {
          busy = true; err = false
          if let data = try? await photoItem?.loadTransferable(type: Data.self),
             let b64 = jpegBase64(data), let r = await ble.estimateMealPhoto(jpegBase64: b64) { addEstimate(r) }
          else { err = true }
          busy = false
        }
      }
    }
  }
}

/// Recompress to a small JPEG (keeps the vision upload light); macOS passes the data through.
func jpegBase64(_ data: Data) -> String? {
  #if os(iOS)
  guard let img = UIImage(data: data), let jpeg = img.jpegData(compressionQuality: 0.5) else { return nil }
  return jpeg.base64EncodedString()
  #else
  return data.base64EncodedString()
  #endif
}

#if os(iOS)
struct BarcodeScannerView: UIViewControllerRepresentable {
  var onScan: (String) -> Void
  func makeUIViewController(context: Context) -> DataScannerViewController {
    let s = DataScannerViewController(recognizedDataTypes: [.barcode()], qualityLevel: .balanced,
            isHighFrameRateTrackingEnabled: false, isGuidanceEnabled: true, isHighlightingEnabled: true)
    s.delegate = context.coordinator
    return s
  }
  func updateUIViewController(_ vc: DataScannerViewController, context: Context) { try? vc.startScanning() }
  func makeCoordinator() -> Coord { Coord(onScan: onScan) }
  class Coord: NSObject, DataScannerViewControllerDelegate {
    let onScan: (String) -> Void
    init(onScan: @escaping (String) -> Void) { self.onScan = onScan }
    func dataScanner(_ s: DataScannerViewController, didAdd added: [RecognizedItem], allItems: [RecognizedItem]) {
      for item in added { if case .barcode(let b) = item, let p = b.payloadStringValue { onScan(p); return } }
    }
  }
}
#else
struct BarcodeScannerView: View { var onScan: (String) -> Void; var body: some View { Text("Barcode scanning needs iOS.") } }
#endif

// MARK: - Move ring (Apple-style) — daily ACTIVE-energy goal, independent of eating.
struct MoveRingView: View {
  let value: Double; let goal: Double; var size: CGFloat = 84; var line: CGFloat = 10
  var frac: Double { goal > 0 ? min(1, value / goal) : 0 }
  var body: some View {
    ZStack {
      Circle().stroke(Brand.strain.opacity(0.18), lineWidth: line)
      Circle().trim(from: 0, to: CGFloat(frac))
        .stroke(Brand.strain, style: StrokeStyle(lineWidth: line, lineCap: .round)).rotationEffect(.degrees(-90))
      VStack(spacing: 0) {
        Text("\(Int(value))").font(.headline.weight(.bold))
        Text(String(format: "/%.0f", goal)).font(.caption2).foregroundStyle(.secondary)
      }
    }.frame(width: size, height: size)
  }
}

// Today "Move" card — active kcal burned vs the daily Move goal. Taps into Calories detail (to set the goal).
struct TodayMoveCard: View {
  @ObservedObject var ble: WhoopBLE
  @ObservedObject private var loc = Loc.shared
  var body: some View {
    let active = ble.activeBurnToday
    let goal = Double(ble.moveGoal)
    let pct = goal > 0 ? Int(min(1, active / goal) * 100) : 0
    return HStack(spacing: 16) {
      MoveRingView(value: active, goal: goal)
      VStack(alignment: .leading, spacing: 4) {
        SectionHeader(Sym.strainIcon, "Move")
        Text(String(format: L("%d%% of your %d kcal active goal"), pct, ble.moveGoal)).font(.caption).foregroundStyle(.secondary)
        Text(active >= goal ? L("Goal reached — nice work! 🎉") : String(format: L("%.0f kcal to go"), goal - active))
          .font(.caption2).foregroundStyle(active >= goal ? Brand.high : Color.secondary)
        Text(String(format: L("Active %.0f + Resting %.0f = Total %.0f kcal today"),
                    active, max(0, ble.burnedToday - active), ble.burnedToday))   // reconciles Move ↔ Today's Load total
          .font(.caption2).foregroundStyle(.tertiary)
      }
      Spacer()
    }.frame(maxWidth: .infinity, alignment: .leading)
  }
}

// 🔒 placeholder for a metric that needs a warm-up period before it can show (first days of wear).
struct LockedCard: View {
  @ObservedObject private var loc = Loc.shared
  let metric: ReadyMetric
  let remaining: Int
  var compact = false
  var body: some View {
    HStack(spacing: 10) {
      Image(systemName: "lock.fill").foregroundStyle(.secondary).font(compact ? .caption : .body)
      VStack(alignment: .leading, spacing: 1) {
        Text(L(metric.title)).font(compact ? .caption.weight(.semibold) : .subheadline.weight(.semibold))
        Text(String(format: L("Available in %d %@"), remaining, L(metric.unit.rawValue)))
          .font(.caption2).foregroundStyle(.secondary)
      }
      Spacer()
    }.frame(maxWidth: .infinity, alignment: .leading)
  }
}

/// Full-size chart placeholder (skeleton UX) — keeps the chart's footprint, draws faint bars, centers a 🔒 + ETA.
struct SkeletonChart: View {
  @ObservedObject private var loc = Loc.shared
  let remaining: Int, unit: String
  var height: CGFloat = 170
  var body: some View {
    ZStack {
      HStack(alignment: .bottom, spacing: 6) {                     // faint placeholder bars
        ForEach(0..<12, id: \.self) { i in
          RoundedRectangle(cornerRadius: 3).fill(Color.secondary.opacity(0.08))
            .frame(height: height * (0.25 + 0.5 * abs(sin(Double(i) / 1.7))))
        }
      }.frame(maxWidth: .infinity, alignment: .bottom)
      VStack(spacing: 6) {
        Image(systemName: "lock.fill").font(.title3).foregroundStyle(.secondary)
        Text(String(format: L("Available in %d %@"), remaining, L(unit))).font(.caption2).foregroundStyle(.secondary)
      }
    }.frame(height: height).frame(maxWidth: .infinity)
  }
}

/// Empty-state for LIVE / intraday metrics (HR, Stress, Energy, SpO₂) — these populate from the live stream, not from
/// days of history, so a "needs N days" skeleton would be wrong. Shown when nothing is streaming yet.
struct EmptyHint: View {
  @ObservedObject private var loc = Loc.shared
  let icon: String, text: String
  var body: some View {
    VStack(spacing: 8) {
      Image(systemName: icon).font(.title2).foregroundStyle(.secondary)
      Text(L(text)).font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
    }.frame(maxWidth: .infinity).padding(.vertical, 22).glassCard()
  }
}

/// Manual weight entry — Weight/BMI need a number from the user (no sensor), so they show this instead of a time-skeleton.
struct WeightEntrySheet: View {
  @ObservedObject var ble: WhoopBLE
  @ObservedObject private var loc = Loc.shared
  @State private var kg: String = ""
  @Environment(\.dismiss) private var dismiss
  var body: some View {
    NavigationView {
      Form {
        HStack { TextField("0", text: $kg).numericKeyboard(); Text(L("kg")).foregroundStyle(.secondary) }
        Text(L("Used for BMI, calories and the weight trend.")).font(.caption2).foregroundStyle(.secondary)
      }
      .navigationTitle(L("Log weight")).brandCanvas()
      .toolbar {
        ToolbarItem(placement: .cancellationAction) { Button(L("Cancel")) { dismiss() } }
        ToolbarItem(placement: .confirmationAction) {
          Button(L("Save")) { if let v = Double(kg), v > 0 { ble.setWeight(v) }; dismiss() }
        }
      }
    }
  }
}

/// Shows `content` once the metric has enough history; otherwise a 🔒 with "available in N nights/days".
struct LockGate<Content: View>: View {
  @ObservedObject var ble: WhoopBLE
  let metric: ReadyMetric
  var compact = false
  @ViewBuilder var content: () -> Content
  var body: some View {
    if ble.isLocked(metric) { LockedCard(metric: metric, remaining: ble.lockRemaining(metric), compact: compact) }
    else { content() }
  }
}

// Manual correction of last night's bed/wake times when auto-detect is off (slept-in, took off strap, etc.).
struct SleepEditSheet: View {
  @ObservedObject var ble: WhoopBLE
  @ObservedObject private var loc = Loc.shared
  let date: String
  let autoOnsetMin: Double, autoWakeMin: Double
  @State private var onset: Date
  @State private var wake: Date
  @Environment(\.dismiss) private var dismiss
  init(ble: WhoopBLE, date: String, onsetMin: Double, wakeMin: Double, autoOnsetMin: Double, autoWakeMin: Double) {
    self.ble = ble; self.date = date; self.autoOnsetMin = autoOnsetMin; self.autoWakeMin = autoWakeMin
    let mid = Calendar.current.startOfDay(for: Date())
    _onset = State(initialValue: mid.addingTimeInterval(onsetMin * 60))
    _wake = State(initialValue: mid.addingTimeInterval(wakeMin * 60))
  }
  private func minOfDay(_ d: Date) -> Double {
    let c = Calendar.current.dateComponents([.hour, .minute], from: d); return Double((c.hour ?? 0) * 60 + (c.minute ?? 0))
  }
  private func dateFor(_ min: Double) -> Date { Calendar.current.startOfDay(for: Date()).addingTimeInterval(min * 60) }
  var body: some View {
    NavigationView {
      Form {
        Section {
          DatePicker(L("Fell asleep"), selection: $onset, displayedComponents: .hourAndMinute)
          DatePicker(L("Woke up"), selection: $wake, displayedComponents: .hourAndMinute)
        }
        Section {
          HStack {
            VStack(alignment: .leading, spacing: 2) {
              Text(L("Auto-detected (motion + heart rate)")).font(.caption).foregroundStyle(.secondary)
              Text("\(clockMin(autoOnsetMin)) → \(clockMin(autoWakeMin))").font(.subheadline.weight(.semibold))
            }
            Spacer()
            Button(L("Use auto")) { onset = dateFor(autoOnsetMin); wake = dateFor(autoWakeMin) }
              .font(.caption.weight(.semibold)).buttonStyle(.bordered)
          }
        }
        Text(L("Keeps detected sleep stages; time you add beyond what the sensor captured counts as light sleep, and duration, efficiency and score are recomputed. Your edit is final — automatic detection won't overwrite it."))
          .font(.caption2).foregroundStyle(.secondary)
      }
      .navigationTitle(L("Edit sleep times")).brandCanvas()
      .toolbar {
        ToolbarItem(placement: .cancellationAction) { Button(L("Cancel")) { dismiss() } }
        ToolbarItem(placement: .confirmationAction) {
          Button(L("Save")) { ble.setSleepWindow(date: date, onsetMin: minOfDay(onset), wakeMin: minOfDay(wake)); dismiss() }
        }
      }
    }
  }
}

// Today sleep glance — last night's overview without tapping in: score, total sleep, % of sleep need, stages + durations.
struct TodaySleepCard: View {
  @ObservedObject var ble: WhoopBLE
  @ObservedObject private var loc = Loc.shared
  var body: some View {
    let last = ble.historyDays.last
    let r = (last?.date == WhoopBLE.today()) ? last : nil      // only last NIGHT's record (avoid showing an older day as "last night")
    let streamedMin = ble.nightBufferCount
    return VStack(alignment: .leading, spacing: 12) {
      HStack {
        Label(L("Sleep"), systemImage: Sym.sleep).font(.headline)
        Spacer()
        Text(r?.sleepScore.map { "\(Int($0))" } ?? "--").font(.title2.weight(.bold))
        Image(systemName: Sym.chevron).font(.caption).foregroundStyle(.tertiary)
      }
      if let r = r, let d = r.deep, let rem = r.rem, let lt = r.light, let w = r.wake, d + rem + lt > 0 {
        let tst = d + rem + lt
        let needPct = ble.live.sleepNeedH.flatMap { $0 > 0 ? Int(Double(tst) / 60 / $0 * 100) : nil }
        HStack(alignment: .firstTextBaseline, spacing: 6) {
          Text(String(format: L("%dh %02dm asleep"), tst / 60, tst % 60)).font(.subheadline.weight(.semibold))
          if let pct = needPct { Text(String(format: L("· %d%% of need"), pct)).font(.caption).foregroundStyle(.secondary) }
          Spacer()
          Text(String(format: L("Eff %d%%"), (d + rem + lt + w) > 0 ? tst * 100 / (d + rem + lt + w) : 0))
            .font(.caption).foregroundStyle(.secondary)
        }
        StageBar(deep: d, rem: rem, light: lt, wake: w)
        StatRow(stats: [("Deep", "\(d)m"), ("REM", "\(rem)m"), ("Light", "\(lt)m"), ("Awake", "\(w)m")])
        HStack(spacing: 14) {
          if let on = r.onsetMin, let wk = r.wakeMin {
            Label("\(clockMin(on)) → \(clockMin(wk))", systemImage: Sym.clock)
          }
          if let resp = r.resp { Label(String(format: L("%.1f rpm"), resp), systemImage: "lungs.fill") }
          Spacer()
        }.font(.caption2).foregroundStyle(.secondary)
      } else if streamedMin >= 300 {                           // plenty buffered but no record → finalize, not "incomplete"
        VStack(alignment: .leading, spacing: 6) {
          HStack(spacing: 6) {
            // a gap-truncated fragment (finalizeNote) reads as a warning; otherwise it's just "not processed yet"
            Image(systemName: ble.finalizeNote == nil ? "moon.zzz.fill" : "exclamationmark.triangle.fill")
              .font(.caption).foregroundStyle(ble.finalizeNote == nil ? Brand.accent : Brand.low)
            Text(ble.finalizeNote ?? L("Last night is captured but not processed yet.")).font(.caption).foregroundStyle(.secondary)
          }
          Button { ble.finalizeNight() } label: {
            Label(L("Finalize now"), systemImage: "wand.and.stars").font(.caption.weight(.semibold))
          }.buttonStyle(.borderedProminent).controlSize(.small).tint(Brand.accent)
        }
      } else if streamedMin >= 45 {                            // genuinely partial (45 min–5 h) → too little to stage
        VStack(alignment: .leading, spacing: 4) {
          HStack(spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(Brand.low)
            Text(String(format: L("Last night's data is incomplete — only %.1f h captured (needs ~6 h)."), Double(streamedMin) / 60))
              .font(.caption).foregroundStyle(.secondary)
          }
          Text(L("Keep the strap connected overnight (close any other app using your strap), or tap Sync from strap in Settings › Device."))
            .font(.caption2).foregroundStyle(.tertiary)
        }
      } else {
        LockGate(ble: ble, metric: .sleepScore, compact: true) {
          Text(L("No sleep recorded last night yet.")).font(.caption).foregroundStyle(.secondary)
        }
      }
    }.frame(maxWidth: .infinity, alignment: .leading).glassCard()
  }
}

// MARK: - E1 — Today calories card (Net = eaten − burned, MyFitnessPal/Lose It model). Taps into Calories detail.
struct TodayCaloriesCard: View {
  @ObservedObject var ble: WhoopBLE
  @ObservedObject private var loc = Loc.shared
  func mini(_ label: String, _ v: Double, signed: Bool = false, tint: Color = .primary) -> some View {
    VStack(spacing: 2) {
      Text(signed ? String(format: "%+.0f", v) : String(format: "%.0f", v)).font(.subheadline.weight(.bold)).foregroundStyle(tint)
      Text(label).font(.caption2).foregroundStyle(.secondary)
    }.frame(maxWidth: .infinity)
  }
  // "Remaining budget" bar — starts full, DEPLETES as you eat (MyFitnessPal model). Full→empty = eaten toward your
  // target; over target → red overflow. This avoids the "fill it up to win" misread of a progress bar.
  func remainingBar(eaten: Double, target: Double) -> some View {
    let remainingFrac = max(0, min(1, (target - eaten) / max(1, target)))
    let over = eaten > target
    return GeometryReader { g in
      ZStack(alignment: .leading) {
        Capsule().fill(Brand.hairline).frame(height: 10)
        Capsule().fill(over ? Brand.low : Brand.high)
          .frame(width: g.size.width * CGFloat(over ? 1 : remainingFrac), height: 10)
      }
    }.frame(height: 10)
  }
  var body: some View {
    let target = ble.calorieTargetKcal                              // intake budget for the user's goal
    let eaten = ble.intakeToday ?? 0
    let remaining = target - eaten
    let burned = ble.burnedToday
    let net = eaten - burned                                        // measured energy balance
    return VStack(alignment: .leading, spacing: 10) {
      HStack { SectionHeader(Sym.calories, "Calories"); Spacer()
        Image(systemName: Sym.chevron).font(.caption2).foregroundStyle(.tertiary) }
      HStack(alignment: .firstTextBaseline, spacing: 6) {           // headline = REMAINING (not "eat to reach")
        Text(String(format: "%.0f", abs(remaining))).font(.title.weight(.bold)).foregroundStyle(remaining >= 0 ? Brand.high : Brand.low)
        Text(remaining >= 0 ? L("kcal left to eat") : L("kcal over budget")).font(.caption).foregroundStyle(.secondary)
      }
      remainingBar(eaten: eaten, target: target)
      HStack { Text(String(format: L("eaten %.0f"), eaten)).font(.caption2).foregroundStyle(.secondary)
        Spacer(); Text(String(format: L("budget %.0f"), target)).font(.caption2).foregroundStyle(.tertiary) }
      HStack { mini(L("Eaten"), eaten); mini(L("Burned"), burned)
        mini(L("Net"), net, signed: true, tint: net <= 0 ? Brand.high : Brand.low) }
      Text(String(format: L("Burned = %.0f resting (basal, burns 24/7) + %.0f active (movement)"),
                  max(0, burned - ble.activeBurnToday), ble.activeBurnToday))
        .font(.caption2).foregroundStyle(.tertiary)
      if eaten == 0 {
        Text(L("Your daily food budget — log meals to count down. Tap for details & to set your goal."))
          .font(.caption2).foregroundStyle(.secondary)
      } else {
        let b = ble.burnToBalance()
        if b.over <= 0 {
          Label(L("Within budget — no extra burn needed."), systemImage: "checkmark.circle.fill")
            .font(.caption2).foregroundStyle(Brand.high)
        } else if b.need > 0 {
          Label(String(format: L("Burn %.0f more kcal today so you don't exceed."), b.need), systemImage: "flame.fill")
            .font(.caption2).foregroundStyle(Brand.low)
        } else {
          Label(L("Burned enough to offset — back on plan."), systemImage: "checkmark.circle.fill")
            .font(.caption2).foregroundStyle(Brand.high)
        }
      }
    }.frame(maxWidth: .infinity, alignment: .leading)
  }
}

// MARK: - Calories panel (C1-C6) — active/resting/total split, EPOC afterburn, metabolic-rate compare,
// energy-balance weight-loss coach, and an honest ±error band on the (least-reliable) calorie estimate.
struct CaloriesPanel: View {
  @ObservedObject var ble: WhoopBLE
  @ObservedObject private var loc = Loc.shared
  @State private var intakeText = ""
  @State private var showMealLog = false         // F1: meal/scan logging sheet
  @State private var showQuick = false            // Quick Meal (AI) sheet
  @State private var selDay: Int? = nil          // E4: tapped day in the trend (0 = oldest of the window)
  let logDays = 14                                // E4 trend window
  // E4 — per-day (intake, burned, net) oldest→newest
  func dayRows() -> [(ymd: String, intake: Double?, burned: Double)] {
    (0..<logDays).reversed().map { off in
      let d = WhoopBLE.ymd(daysAgo: off); return (d, ble.intakeFor(d), ble.burnedFor(d))
    }
  }
  // minutes elapsed since local midnight → resting burn so far today (BMR runs all day, not just while tracked)
  var minutesSinceMidnight: Double {
    let now = Date(); let start = Calendar.current.startOfDay(for: now)
    return now.timeIntervalSince(start) / 60
  }
  func balanceColor(_ s: String) -> Color {
    switch s { case "deficit_healthy": return Brand.high; case "deficit_aggressive", "surplus": return Brand.low
    default: return Brand.mid }
  }
  func balanceMsg(_ b: Physiology.EnergyBalance) -> String {
    switch b.status {
    case "deficit_healthy": return String(format: L("Healthy deficit — about %.1f lb/week. Sustainable fat loss."), -b.lbPerWeek)
    case "deficit_aggressive": return String(format: L("Aggressive deficit (~%.1f lb/wk) — risks muscle loss; eat a bit more."), -b.lbPerWeek)
    case "surplus": return String(format: L("Surplus — trending +%.1f lb/week. Cut intake to lose weight."), b.lbPerWeek)
    default: return L("Around maintenance — weight stable.")
    }
  }
  var body: some View {
    let p = ble.profile
    let active = ble.activeBurnToday                                      // SAME durable accessors as Today's Load + Move
    let total = ble.burnedToday                                          // → every page shows identical, live + durable figures
    let resting = max(0, total - active)                                 // resting = BMR-so-far (total − active)
    return VStack(spacing: 16) {
      VStack(alignment: .leading, spacing: 8) {                          // C1 — Active / Resting / Total split
        SectionHeader(Sym.calories, "Energy today")
        HStack {
          calBlock(L("Active"), active, Brand.strain)
          calBlock(L("Resting"), resting, Brand.accent)
          calBlock(L("Total"), total, .primary)
        }
        if ble.epocToday > 0 {
          Text(String(format: L("Includes ~%.0f kcal EPOC afterburn from today's sessions."), ble.epocToday))
            .font(.caption2).foregroundStyle(.tertiary)
        }
        if ble.todaySteps > 0 {                                            // D3 — step-based walking calories (durable steps)
          Text(String(format: L("Steps %d → ~%.0f kcal (ACSM walking)."), ble.todaySteps,
                      Physiology.stepsKcal(steps: ble.todaySteps, weightKg: p.weightKg, heightCm: p.heightCm)))
            .font(.caption2).foregroundStyle(.tertiary)
        }
        Text(L("Active = motion/HR above rest; Resting = BMR. Total = Active + Resting (Apple/Garmin model)."))
          .font(.caption2).foregroundStyle(.tertiary)
      }.frame(maxWidth: .infinity, alignment: .leading).glassCard()
      VStack(alignment: .leading, spacing: 6) {                          // C5 — metabolic rates compare
        SectionHeader(Sym.heart, "Your metabolic rates")
        StatRow(stats: [("BMR", String(format: "%.0f", p.bmr)), ("RMR", String(format: "%.0f", p.rmr)),
                        ("TDEE", String(format: "%.0f", p.tdee))])
        Text(String(format: L("BMR via %@. RMR ≈ BMR+10%%. TDEE = BMR × %.2f (your activity level)."), p.bmrMethod, p.pal))
          .font(.caption2).foregroundStyle(.tertiary)
      }.frame(maxWidth: .infinity, alignment: .leading).glassCard()
      VStack(alignment: .leading, spacing: 8) {                          // goal → intake budget (fixes "eat to reach")
        SectionHeader(Sym.strainIcon, "Your goal")
        Picker(L("Goal"), selection: Binding(get: { ble.calorieGoal }, set: { ble.setCalorieGoal($0) })) {
          Text(L("Lose")).tag(0); Text(L("Maintain")).tag(1); Text(L("Gain")).tag(2)
        }.pickerStyle(.segmented)
        let budget = ble.calorieTargetKcal                               // TDEE + [−500 / 0 / +300] for the goal
        let delta = budget - p.tdee
        let lbWk = delta * 7 / 3500                                       // 3500 kcal ≈ 1 lb
        HStack(alignment: .firstTextBaseline) {
          Text(String(format: L("Budget %.0f kcal/day"), budget)).font(.title3.weight(.bold))
          Spacer()
          if abs(lbWk) > 0.05 {
            Text(String(format: L("≈ %+.1f lb/week"), lbWk))
              .font(.subheadline.weight(.semibold)).foregroundStyle(delta < 0 ? Brand.high : Brand.accent)
          }
        }
        if let intake = ble.intakeToday {                                // ties the budget to today's logging, on the same card
          Text(String(format: L("Eaten %.0f · %.0f kcal left today"), intake, max(0, budget - intake)))
            .font(.caption).foregroundStyle(.secondary)
        }
        Text(String(format: L("Eat at or under %.0f kcal/day for your goal (vs %.0f maintenance)."), budget, p.tdee))
          .font(.caption2).foregroundStyle(.tertiary)
      }.frame(maxWidth: .infinity, alignment: .leading).glassCard()
      VStack(alignment: .leading, spacing: 8) {                          // C4 — energy balance / weight-loss coach
        SectionHeader(Sym.bolt, "Energy balance")
        if !ble.dataUnlocked {                                           // login gate: food logging writes to the account
          Button { AppRouter.shared.requestSignIn = true } label: {
            Label(L("Sign in to log food"), systemImage: "lock.fill").font(.subheadline.weight(.semibold))
              .frame(maxWidth: .infinity).padding(.vertical, 10).background(Brand.low.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
          }.buttonStyle(.plain).foregroundStyle(.secondary)
        } else {
        if ble.llmConfig.hasKey {
          Button { showQuick = true } label: {                           // Quick Meal (AI) — fewest taps
            Label(L("Quick Meal (AI)"), systemImage: "sparkles").font(.subheadline.weight(.semibold))
              .frame(maxWidth: .infinity).padding(.vertical, 10).background(Brand.accent.opacity(0.22), in: RoundedRectangle(cornerRadius: 12))
          }.buttonStyle(.plain)
        } else {                                                         // no API key → locked; tap routes to the API-key section
          Button { AppRouter.shared.openSettingsToAI() } label: {
            HStack { Label(L("Quick Meal (AI)"), systemImage: "sparkles").font(.subheadline.weight(.semibold)); Spacer()
              Image(systemName: "lock.fill").font(.caption).foregroundStyle(.secondary) }
              .padding(.horizontal, 14).padding(.vertical, 10).frame(maxWidth: .infinity)   // h-padding so text/lock don't hit the rounded corners
              .background(Brand.hairline, in: RoundedRectangle(cornerRadius: 12))
          }.buttonStyle(.plain)
        }
        Button { showMealLog = true } label: {                           // F1 — meal/scan logging (low-friction)
          Label(L("Food log (meals / scan)"), systemImage: "fork.knife").font(.subheadline.weight(.semibold))
            .frame(maxWidth: .infinity).padding(.vertical, 10).background(Brand.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
        }.buttonStyle(.plain)
        HStack {
          Text(L("or quick total")).font(.caption).foregroundStyle(.secondary)
          Spacer()
          TextField("0", text: $intakeText).numericKeyboard().multilineTextAlignment(.trailing)
            .frame(width: 80).padding(6).background(Brand.hairline, in: RoundedRectangle(cornerRadius: 8))
          Text(L("kcal")).font(.caption2).foregroundStyle(.secondary)
          Button(L("Set")) { ble.setIntakeToday(Double(intakeText)) }.font(.caption.weight(.semibold)).buttonStyle(.plain).foregroundStyle(Brand.accent)
        }
        }   // end login-gate else (food-logging controls)
        if let intake = ble.intakeToday {
          let bal = Physiology.EnergyBalance(expended: p.tdee, intake: intake, weightKg: p.weightKg)
          StatRow(stats: [("Intake", String(format: "%.0f", intake)), ("Burn (TDEE)", String(format: "%.0f", p.tdee)),
                          ("Balance", String(format: "%+.0f", bal.balance))])
          HStack(alignment: .top, spacing: 8) {
            Image(systemName: bal.status.hasPrefix("deficit") ? "arrow.down.circle.fill" : (bal.status == "surplus" ? "arrow.up.circle.fill" : "equal.circle.fill"))
              .foregroundStyle(balanceColor(bal.status))
            Text(balanceMsg(bal)).font(.caption).foregroundStyle(.secondary)
          }
          Text(L("Safe loss ≈ 0.5-1 lb/week (300-500 kcal/day deficit); avoid >1% body-weight/week."))
            .font(.caption2).foregroundStyle(.tertiary)
        } else {
          Text(L("Enter today's food intake to see your deficit/surplus and projected weekly weight change."))
            .font(.caption2).foregroundStyle(.tertiary)
        }
      }.frame(maxWidth: .infinity, alignment: .leading).glassCard()
      VStack(alignment: .leading, spacing: 8) {                          // Burn target — "calories out" to not exceed
        SectionHeader("flame.fill", "Burn target")
        let b = ble.burnToBalance()
        if (ble.intakeToday ?? 0) == 0 {
          Text(L("Log today's food to see how much to burn to stay on plan.")).font(.caption2).foregroundStyle(.tertiary)
        } else if b.over <= 0 {
          Label(L("Within your food budget — no extra burn needed today."), systemImage: "checkmark.circle.fill")
            .font(.caption).foregroundStyle(Brand.high)
          Text(String(format: L("Active burned %.0f kcal — bonus deficit."), b.done)).font(.caption2).foregroundStyle(.secondary)
        } else {
          GeometryReader { g in ZStack(alignment: .leading) {
            Capsule().fill(Brand.hairline).frame(height: 8)
            Capsule().fill(Brand.strain).frame(width: g.size.width * CGFloat(min(1, b.done / max(1, b.over))), height: 8) }
          }.frame(height: 8)
          StatRow(stats: [("Over by", String(format: "%.0f", b.over)), ("Burned", String(format: "%.0f", b.done)),
                          ("Left", String(format: "%.0f", b.need))])
          let perMin = max(1, Physiology.metKcal(type: "Walk", weightKg: p.weightKg, minutes: 1))
          Text(String(format: L("Burn %.0f more kcal ≈ %.0f min brisk walk."), b.need, b.need / perMin))
            .font(.caption).foregroundStyle(.secondary)
        }
        Text(L("Only needed when you eat over budget — staying under needs no extra exercise."))
          .font(.caption2).foregroundStyle(.tertiary)
      }.frame(maxWidth: .infinity, alignment: .leading).glassCard()
      VStack(alignment: .leading, spacing: 10) {                         // Move ring — daily active-energy goal
        SectionHeader(Sym.strainIcon, "Move goal")
        HStack(spacing: 16) {
          MoveRingView(value: ble.activeBurnToday, goal: Double(ble.moveGoal))
          VStack(alignment: .leading, spacing: 4) {
            Text(String(format: L("%.0f / %d kcal active today"), ble.activeBurnToday, ble.moveGoal)).font(.subheadline.weight(.semibold))
            Text(L("Active energy from movement — a daily target independent of what you eat (Apple Move ring).")).font(.caption2).foregroundStyle(.secondary)
          }
        }
        Stepper(value: Binding(get: { ble.moveGoal }, set: { ble.setMoveGoal($0) }), in: 100...1500, step: 50) {
          HStack { Text(L("Daily Move goal")); Spacer(); Text("\(ble.moveGoal) kcal").foregroundStyle(.secondary) }
        }
      }.frame(maxWidth: .infinity, alignment: .leading).glassCard()
      VStack(alignment: .leading, spacing: 8) {                          // E2 — today vs yesterday
        SectionHeader(Sym.clock, "Today vs yesterday")
        dayCompareRow(L("Today"), ble.intakeToday, ble.burnedToday)
        Divider().overlay(Brand.hairline)
        dayCompareRow(L("Yesterday"), ble.intakeYesterday(), ble.burnedYesterday())
      }.frame(maxWidth: .infinity, alignment: .leading).glassCard()
      let rows = dayRows()                                               // E4 — long-term net trend (tap a day)
      if rows.contains(where: { $0.intake != nil }) {
        VStack(alignment: .leading, spacing: 8) {
          SectionHeader(Sym.trends, "Net trend (14 days)")
          netBars(rows)
          if let i = selDay, i < rows.count {
            let r = rows[i]; Divider().overlay(Brand.hairline)
            Text(prettyDay(r.ymd)).font(.caption.weight(.semibold))
            if let intake = r.intake {
              StatRow(stats: [("Eaten", String(format: "%.0f", intake)), ("Burned", String(format: "%.0f", r.burned)),
                              ("Net", String(format: "%+.0f", intake - r.burned))])
            } else { Text(L("No intake logged that day.")).font(.caption2).foregroundStyle(.secondary) }
          } else {
            Text(L("Green = deficit (under burn), red = surplus. Tap a bar for that day.")).font(.caption2).foregroundStyle(.tertiary)
          }
        }.frame(maxWidth: .infinity, alignment: .leading).glassCard()
        trendRecommendation(rows)                                        // E5
      }
      HStack(alignment: .top, spacing: 8) {                              // C6 — honesty / ±error band
        Image(systemName: "exclamationmark.triangle").font(.caption).foregroundStyle(Brand.mid)
        VStack(alignment: .leading, spacing: 2) {
          Text(String(format: L("Estimate — wearable calories carry ±%.0f%% typical error (Stanford)."), 30.0))
            .font(.caption2).foregroundStyle(.secondary)
          Text(String(format: L("Today's total likely %.0f–%.0f kcal."), total * 0.7, total * 1.3))
            .font(.caption2).foregroundStyle(.tertiary)
        }
      }.frame(maxWidth: .infinity, alignment: .leading).glassCard()
    }
    .sheet(isPresented: $showMealLog) { MealLogView(ble: ble) }
    .sheet(isPresented: $showQuick) { QuickMealView(ble: ble) }
    .onAppear { if let i = ble.intakeToday { intakeText = String(Int(i)) } }
  }
  func calBlock(_ label: String, _ v: Double, _ tint: Color) -> some View {
    VStack(spacing: 2) {
      Text(String(format: "%.0f", v)).font(.title3.weight(.bold)).foregroundStyle(tint)
      Text(label).font(.caption2).foregroundStyle(.secondary)
    }.frame(maxWidth: .infinity)
  }
  // E2 — one labelled eaten/burned/net row
  func dayCompareRow(_ label: String, _ intake: Double?, _ burned: Double) -> some View {
    HStack {
      Text(label).font(.caption).frame(width: 78, alignment: .leading)
      Spacer()
      VStack(spacing: 1) { Text(intake.map { String(format: "%.0f", $0) } ?? "—").font(.caption.weight(.semibold)); Text(L("Eaten")).font(.caption2).foregroundStyle(.tertiary) }.frame(maxWidth: .infinity)
      VStack(spacing: 1) { Text(String(format: "%.0f", burned)).font(.caption.weight(.semibold)); Text(L("Burned")).font(.caption2).foregroundStyle(.tertiary) }.frame(maxWidth: .infinity)
      VStack(spacing: 1) {
        let net = intake.map { $0 - burned }
        Text(net.map { String(format: "%+.0f", $0) } ?? "—").font(.caption.weight(.semibold)).foregroundStyle((net ?? 0) <= 0 ? Brand.high : Brand.low)
        Text(L("Net")).font(.caption2).foregroundStyle(.tertiary)
      }.frame(maxWidth: .infinity)
    }
  }
  // E4 — net bars (deficit green / surplus red / no-log gray), tappable
  func netBars(_ rows: [(ymd: String, intake: Double?, burned: Double)]) -> some View {
    let nets = rows.map { r in r.intake.map { $0 - r.burned } }
    let maxAbs = max(200, nets.compactMap { $0.map(abs) }.max() ?? 200)
    return HStack(alignment: .center, spacing: 3) {
      ForEach(Array(rows.enumerated()), id: \.offset) { (i, _) in
        let n = nets[i]
        Button { selDay = (selDay == i ? nil : i) } label: {
          RoundedRectangle(cornerRadius: 3)
            .fill(n == nil ? Brand.hairline : (n! <= 0 ? Brand.high : Brand.low))
            .frame(height: CGFloat(8 + 46 * (n.map { abs($0) / maxAbs } ?? 0.05)))
            .overlay(selDay == i ? RoundedRectangle(cornerRadius: 3).stroke(Brand.accent, lineWidth: 2) : nil)
        }.buttonStyle(.plain).frame(maxWidth: .infinity)
      }
    }.frame(height: 56)
  }
  // E5 — trend recommendation from logged days (7-day avg net, logging consistency, projected weight)
  @ViewBuilder func trendRecommendation(_ rows: [(ymd: String, intake: Double?, burned: Double)]) -> some View {
    let logged = rows.suffix(7).filter { $0.intake != nil }
    let nets = logged.map { $0.intake! - $0.burned }
    let avgNet = nets.isEmpty ? 0 : nets.reduce(0, +) / Double(nets.count)
    let kgPerWeek = avgNet * 7 / 7700
    VStack(alignment: .leading, spacing: 8) {
      HStack(spacing: 6) { Image(systemName: "sparkles").font(.caption).foregroundStyle(Brand.accent)
        Text(L("Recommendations")).font(.subheadline.weight(.semibold)) }
      if logged.count < 3 {
        Text(String(format: L("Logged %d/7 days this week — log intake daily for a reliable trend."), logged.count))
          .font(.caption).foregroundStyle(.secondary)
      } else {
        Text(String(format: L("7-day average net %+.0f kcal/day → about %+.1f kg/week."), avgNet, kgPerWeek))
          .font(.caption).foregroundStyle(.secondary)
        Text(avgNet < -1000 ? L("Deficit is steep — consider eating a bit more to protect muscle.")
          : (avgNet <= -250 ? L("On track for steady fat loss — keep it consistent.")
          : (avgNet >= 250 ? L("Net surplus — trim intake or add activity to lose weight.")
          : L("Around maintenance — adjust intake if your goal is loss or gain."))))
          .font(.caption).foregroundStyle(.secondary)
      }
    }.frame(maxWidth: .infinity, alignment: .leading).glassCard()
  }
}

// MARK: - Training Habits — rule-based behavioral analysis of the activity log (time-of-day, consistency,
// volume trend, aerobic/anaerobic balance, Foster monotony/strain) + good/improve recommendations.
// Window selectable: week (7d) / month (30d) / year (365d); all compares are vs the prior same-length window.
struct TrainingHabitsView: View {
  @ObservedObject var ble: WhoopBLE
  @ObservedObject private var loc = Loc.shared
  @State private var windowDays = 7
  var periodKey: String { windowDays >= 365 ? "year" : (windowDays >= 30 ? "month" : "week") }
  var perPeriodKey: String { windowDays >= 365 ? "this year" : (windowDays >= 30 ? "this month" : "this week") }
  // B1 — compact 4-block bar (morning/midday/evening/night) from the 24h start-hour histogram
  func blockBars(_ hist: [Int]) -> some View {
    let blocks: [(String, Int)] = [
      ("morning", (5..<11).reduce(0) { $0 + hist[$1] }), ("midday", (11..<16).reduce(0) { $0 + hist[$1] }),
      ("evening", (16..<22).reduce(0) { $0 + hist[$1] }),
      ("night", (22..<24).reduce(0) { $0 + hist[$1] } + (0..<5).reduce(0) { $0 + hist[$1] })]
    let maxV = max(1, blocks.map { $0.1 }.max() ?? 1)
    return HStack(alignment: .bottom, spacing: 10) {
      ForEach(blocks, id: \.0) { (key, v) in
        VStack(spacing: 4) {
          Text("\(v)").font(.caption2).foregroundStyle(.secondary)
          RoundedRectangle(cornerRadius: 5).fill(v > 0 ? Brand.accent : Brand.hairline)
            .frame(height: CGFloat(8 + 60 * Double(v) / Double(maxV)))
          Text(L(key)).font(.caption2).foregroundStyle(.tertiary)
        }.frame(maxWidth: .infinity)
      }
    }
  }
  // B6 — rule-based good/improve bullets from the behavioral signals, using the cited BehaviorThresholds.
  func recommendations(_ b: ActivityBehavior) -> [(Bool, String)] {
    let T = BehaviorThresholds.self
    var out: [(Bool, String)] = []
    // consistency — rate-based so it works for any window
    if b.sessions == 0 {
      out.append((false, String(format: L("No activity %@ — even one easy session restarts momentum."), L(perPeriodKey))))
    } else if b.sessionsPerWeek >= T.goodSessionsPerWeek {
      out.append((true, String(format: L("~%.1f sessions/week — strong, well-distributed consistency."), b.sessionsPerWeek)))
    }
    if b.prevSessions >= 2, b.sessions < b.prevSessions / 2 {
      out.append((false, String(format: L("Sessions down vs the previous %@ — consistency dropped."), L(periodKey))))
    }
    // volume — period-over-period ratio ≈ ACWR
    if b.minutesPrev > 10 {
      let r = b.minutesThis / b.minutesPrev
      if r > T.volumeSpikeRatio {
        out.append((false, String(format: L("Volume up %.0f%% vs the prior %@ — past the ACWR 1.5 danger zone (2-4× injury risk)."), (r - 1) * 100, L(periodKey))))
      } else if r > T.volumeCautionRatio {
        out.append((false, String(format: L("Volume up %.0f%% — approaching the ACWR danger zone; hold increases near 10%%/week."), (r - 1) * 100)))
      }
    }
    // Foster monotony
    if let m = b.monotony {
      if m > T.monotonyVeryHigh {
        out.append((false, L("Very high monotony (>2.5) — nearly identical load every day raises overuse-injury risk; insert easy/rest days.")))
      } else if m > T.monotonyHigh {
        out.append((false, L("High monotony (>2.0) — vary intensity & duration across the week to cut illness/overtraining risk (Foster).")))
      } else {
        out.append((true, L("Good load variation (low monotony) — hard and easy days are well alternated.")))
      }
    }
    // aerobic/anaerobic balance
    if let a = b.aerobicPct {
      if a > T.aerobicHigh { out.append((false, L("Almost all aerobic — add some Z4-5 intervals for an anaerobic stimulus."))) }
      else if a < T.aerobicLow { out.append((false, L("Heavily anaerobic — add easy aerobic volume to build base and aid recovery."))) }
      else { out.append((true, L("Balanced aerobic/anaerobic mix."))) }
    }
    return out
  }
  var body: some View {
    let b = Analytics.behavior(ble.workouts, now: Date().timeIntervalSince1970, windowDays: windowDays)
    let dMin = b.minutesThis - b.minutesPrev
    return ScrollView {
      VStack(spacing: 16) {
        Picker(L("Window"), selection: $windowDays) {                // week / month / year
          Text(L("Week")).tag(7); Text(L("Month")).tag(30); Text(L("Year")).tag(365)
        }.pickerStyle(.segmented)
        if !b.hasData {
          InsightCard(icon: Sym.workout, text: L("Not enough activity yet — log a few sessions to see your habits."))
        } else {
          ChartCoachCard(icon: Sym.trends, title: "When you train",      // B1 time-of-day + coach button
                         prompt: L("Analyze my training habits — timing, consistency, volume and balance — and what should I change?")) {
            VStack(alignment: .leading, spacing: 8) {
              blockBars(b.hourHistogram)
              if b.dominantBlock != "none" {
                Text(String(format: L("You train mostly in the %@."), L(b.dominantBlock)))
                  .font(.caption).foregroundStyle(.secondary)
              }
            }
          }
          StatRow(stats: [("Active days", "\(b.activeDays)/\(windowDays)"),    // B2 consistency
                          ("Sessions", "\(b.sessions)"),
                          ("Per week", String(format: "%.1f", b.sessionsPerWeek))]).glassCard()
          VStack(alignment: .leading, spacing: 6) {                  // B3 volume trend
            HStack { SectionHeader(Sym.bolt, "Volume"); Spacer()
              Text(L(periodKey)).font(.caption2).foregroundStyle(.tertiary) }
            HStack(alignment: .firstTextBaseline, spacing: 6) {
              Text(String(format: "%.0f", b.minutesThis)).font(.title2.weight(.bold)); Text(L("min")).foregroundStyle(.secondary)
              Spacer()
              Text(String(format: "%@%.0f \(L("min")) %@", dMin >= 0 ? "+" : "", dMin, L("vs prev")))
                .font(.caption).foregroundStyle(dMin >= 0 ? Brand.high : .secondary)
            }
          }.frame(maxWidth: .infinity, alignment: .leading).glassCard()
          if let a = b.aerobicPct {                                  // B4 balance
            VStack(alignment: .leading, spacing: 8) {
              SectionHeader(Sym.heart, "Aerobic / anaerobic balance")
              GeometryReader { g in
                HStack(spacing: 2) {
                  RoundedRectangle(cornerRadius: 4).fill(Brand.high).frame(width: g.size.width * CGFloat(a))
                  RoundedRectangle(cornerRadius: 4).fill(Brand.low)
                }
              }.frame(height: 12)
              HStack { Text(String(format: L("Aerobic %.0f%%"), a * 100)).foregroundStyle(Brand.high)
                Spacer(); Text(String(format: L("Anaerobic %.0f%%"), (1 - a) * 100)).foregroundStyle(Brand.low) }
                .font(.caption2)
            }.frame(maxWidth: .infinity, alignment: .leading).glassCard()
          }
          if let m = b.monotony, let fs = b.fosterStrain {           // B5 Foster monotony & strain
            VStack(alignment: .leading, spacing: 6) {
              SectionHeader(Sym.strainIcon, "Load structure (Foster)")
              StatRow(stats: [("Monotony", String(format: "%.2f", m)),
                              ("Load", String(format: "%.0f", b.windowLoad)),
                              ("Strain", String(format: "%.0f", fs))])
              Text(L("Monotony = mean ÷ SD of daily load. Lower is better — high values mean every day looks the same."))
                .font(.caption2).foregroundStyle(.tertiary)
            }.frame(maxWidth: .infinity, alignment: .leading).glassCard()
          }
          let recs = recommendations(b)                             // B6 recommendations
          if !recs.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
              HStack(spacing: 6) { Image(systemName: "sparkles").font(.caption).foregroundStyle(Brand.accent)
                Text(L("Recommendations")).font(.subheadline.weight(.semibold)) }
              ForEach(Array(recs.enumerated()), id: \.offset) { (_, r) in
                HStack(alignment: .top, spacing: 8) {
                  Image(systemName: r.0 ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .font(.caption).foregroundStyle(r.0 ? Brand.high : Brand.strain)
                  Text(r.1).font(.caption).foregroundStyle(.secondary)
                }
              }
            }.frame(maxWidth: .infinity, alignment: .leading).glassCard()
          }
        }
      }.padding()
    }.navigationTitle(L("Training Habits")).brandCanvas()
  }
}

// MARK: - SETTINGS (profile + calibration + debug)
/// Quick alarm setup — a small modal opened from the Today toolbar (next to the Device glyph). Wakes you with a
/// strap haptic at the time (now un-gated from BLE Lab Mode, s#7 p14c) + a phone-notification fallback that rings
/// even if the strap haptic doesn't, plus the optional light-sleep "smart wake" up to 30 min early.
struct AlarmView: View {
  let ble: WhoopBLE                                   // `let` + configRev (not @ObservedObject) → no live-stream flicker
  @ObservedObject private var loc = Loc.shared
  @State private var uiRefresh = 0
  @State private var notifOn = true                  // iOS notification permission — warn if off so wake/bedtime alerts aren't silently missed
  // No NavigationStack here — the presenter provides it (a sheet wraps one; the Settings NavigationLink pushes into
  // the existing stack), so AlarmView never double-stacks the nav bar.
  var body: some View {
    Form {
      if !notifOn {
        Section {
          Label(L("Phone notifications are off"), systemImage: "bell.slash.fill").foregroundStyle(Brand.low)
          Button {
            #if os(iOS)
            if let u = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(u) }
            #endif
          } label: { Label(L("Turn on in Settings"), systemImage: "gear") }
        } footer: {
          Text(L("Without notification permission, the wake and bedtime alerts can't appear on your phone. The wrist buzz still works when the strap is connected."))
        }
      }
      Section {
        Toggle(L("Alarm"), isOn: Binding(get: { ble.alarmEnabled },
          set: { ble.setAlarm(enabled: $0, minute: ble.alarmMinute, smart: ble.alarmSmart) }))
        if ble.alarmEnabled {
          DatePicker(L("Wake time"), selection: Binding(
            get: { Calendar.current.date(bySettingHour: ble.alarmMinute / 60, minute: ble.alarmMinute % 60, second: 0, of: Date()) ?? Date() },
            set: { d in let c = Calendar.current.dateComponents([.hour, .minute], from: d)
                   ble.setAlarm(enabled: true, minute: (c.hour ?? 6) * 60 + (c.minute ?? 30), smart: ble.alarmSmart) }),
            displayedComponents: .hourAndMinute)
          Toggle(L("Smart wake (up to 30 min early, in light sleep)"), isOn: Binding(get: { ble.alarmSmart },
            set: { ble.setAlarm(enabled: true, minute: ble.alarmMinute, smart: $0) }))
        }
      } footer: {
        if ble.alarmEnabled, let t = ble.alarmTarget {
          Text(L("Buzzes your wrist + rings as a phone notification — even if the app is closed.") + " (\(clockTime(t.timeIntervalSince1970)))")
        } else {
          Text(L("Wakes you with a gentle vibration on your strap, backed up by a phone notification."))
        }
      }
      Section {
        Toggle(L("Bedtime alarm"), isOn: Binding(get: { ble.bedtimeAlarmEnabled },
          set: { ble.setBedtimeAlarm(enabled: $0, minute: ble.bedtimeMinute) }))
        if ble.bedtimeAlarmEnabled {
          DatePicker(L("Bedtime"), selection: Binding(
            get: { Calendar.current.date(bySettingHour: ble.bedtimeMinute / 60, minute: ble.bedtimeMinute % 60, second: 0, of: Date()) ?? Date() },
            set: { d in let c = Calendar.current.dateComponents([.hour, .minute], from: d)
                   ble.setBedtimeAlarm(enabled: true, minute: (c.hour ?? 22) * 60 + (c.minute ?? 0)) }),
            displayedComponents: .hourAndMinute)
        }
      } footer: {
        if ble.bedtimeAlarmEnabled, let t = ble.bedtimeTarget {
          Text(L("A gentle wrist buzz + phone reminder to wind down for sleep.") + " (\(clockTime(t.timeIntervalSince1970)))")
        } else {
          Text(L("A gentle wrist vibration at your set bedtime to remind you to sleep (the buzz needs the strap connected)."))
        }
      }
      Section {
        Button { ble.buzz() } label: { Label(L("Test buzz"), systemImage: "dot.radiowaves.left.and.right") }
      } footer: {
        Text(L("Feel a test vibration on your strap now (needs the strap connected)."))
      }
    }
    .navigationTitle(L("Alarm"))
    #if os(iOS)
    .navigationBarTitleDisplayMode(.inline)
    #endif
    .brandCanvas()
    .onReceive(ble.$configRev) { _ in uiRefresh &+= 1 }
    .onAppear { Notifier.isAuthorized { notifOn = $0 } }
  }
}

/// RSSI (dBm) → human signal label for the Device card.
private func signalQuality(_ dbm: Int) -> String {
  let q = dbm >= -60 ? "Strong" : (dbm >= -75 ? "Good" : (dbm >= -85 ? "Fair" : "Weak"))
  return "\(dbm) dBm · \(L(q))"
}

/// WHOOP-style Device screen — battery ring + connection status + device info + an INLINE multi-strap switcher
/// (tap a strap to make it primary; scan / forget). Reached from the Today nav-bar battery glyph and from Settings.
/// Replaces the old StrapPickerView (folded its strap list in here so there's one device surface).
struct DeviceView: View {
  @ObservedObject var ble: WhoopBLE
  @ObservedObject private var loc = Loc.shared
  @State private var showRename = false
  @State private var renameText = ""
  @State private var renameID: String? = nil
  @State private var showDeleteAccount = false
  @State private var deleteID: String? = nil
  @State private var deleteName = ""
  @State private var showSwitchConfirm = false
  @State private var switchTo: Account? = nil
  @State private var showAddStrap = false           // present the pair-strap step for an account with no strap bound

  var body: some View {
    ScrollView {
      VStack(spacing: 16) {
        accountCard
        batteryHero
        infoCard
      }.padding()
    }
    .navigationTitle(L("Device")).brandCanvas()
    .sheet(isPresented: $showAddStrap) {
      OnboardingView(ble: ble, startAt: 3) { showAddStrap = false }   // reuse the onboarding pair step (scan + tap to bind)
    }
    .alert(L("Rename account"), isPresented: $showRename) {
      TextField(L("Account name"), text: $renameText)
      Button(L("Save")) { if let id = renameID { ble.renameAccount(id, to: renameText) } }
      Button(L("Cancel"), role: .cancel) {}
    }
    .confirmationDialog(L("Delete account?"), isPresented: $showDeleteAccount, titleVisibility: .visible) {
      Button(L("Delete account"), role: .destructive) { if let id = deleteID { ble.deleteAccount(id) }; deleteID = nil }
      Button(L("Cancel"), role: .cancel) { deleteID = nil }
    } message: {
      Text(String(format: L("Permanently erases %@ and all its data (history, journal, scans, chat) on this phone."), deleteName))
    }
    .confirmationDialog(L("Sign in with another account?"), isPresented: $showSwitchConfirm, titleVisibility: .visible) {
      Button(L("Sign out & switch")) { ble.signOutAndSwitch() }
      Button(L("Cancel"), role: .cancel) {}
    } message: {
      Text(L("This signs you out of the current account and shows the sign-in screen. Your data stays safe on this phone — sign back in with the same account anytime to bring it back."))
    }
    .confirmationDialog(L("Switch account?"),
                        isPresented: Binding(get: { switchTo != nil }, set: { if !$0 { switchTo = nil } }),
                        titleVisibility: .visible) {
      Button(L("Sign out & switch")) { switchTo = nil; ble.signOutAndSwitch() }
      Button(L("Cancel"), role: .cancel) { switchTo = nil }
    } message: {
      if let a = switchTo {
        if let email = ble.accountEmail(a.id) {
          Text(String(format: L("Sign out, then sign in as %@ to switch to %@. Your current data stays safe on this phone."), email, a.name))
        } else {
          Text(String(format: L("Sign out, then sign in to switch to %@. Your current data stays safe on this phone."), a.name))
        }
      }
    }
  }

  // MARK: - Account (Option 1: identity = account; switch person = sign in, not "Add account")
  @ViewBuilder private var accountCard: some View {
    let active = ble.activeAccount
    let others = ble.accounts.filter { $0.id != active?.id }
    VStack(alignment: .leading, spacing: 12) {
      SectionHeader("person.crop.circle", "Account")
      HStack(spacing: 12) {
        avatar(active?.name ?? "?")
        VStack(alignment: .leading, spacing: 3) {
          Text(active?.name ?? L("Account")).font(.callout.weight(.semibold))
          backupBadge(ble.accountBackupState(active?.id, active: true))
          if let email = ble.accountEmail(active?.id) {
            Text(email).font(.caption2).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
          }
          Label(active?.strapID == nil ? L("No strap bound") : L("Strap bound"),
                systemImage: active?.strapID == nil ? "link.badge.plus" : "link")
            .font(.caption2).labelStyle(.titleAndIcon).foregroundStyle(.secondary)
        }
        Spacer()
        Menu {
          if active?.strapID == nil {
            Button { showAddStrap = true } label: { Label(L("Add strap"), systemImage: "badge.plus.radiowaves.right") }
          }
          Button { renameID = active?.id; renameText = active?.name ?? ""; showRename = true } label: { Label(L("Rename"), systemImage: "pencil") }
          if ble.accounts.count > 1 {
            Button(role: .destructive) { deleteID = active?.id; deleteName = active?.name ?? ""; showDeleteAccount = true } label: { Label(L("Delete account"), systemImage: "trash") }
          }
        } label: { Image(systemName: "ellipsis.circle").foregroundStyle(.secondary) }
      }
      if !others.isEmpty {
        Divider().overlay(Brand.hairline)
        Text(L("Also on this device").uppercased()).font(.caption2.weight(.semibold)).foregroundStyle(.tertiary)
        ForEach(others) { accountRow($0) }
      }
      Button { showSwitchConfirm = true } label: {
        Label(L("Sign in with another account"), systemImage: "person.crop.circle.badge.plus").font(.subheadline.weight(.semibold))
          .frame(maxWidth: .infinity).padding(.vertical, 10).glassCard(10)
      }.buttonStyle(.plain)
      Text(L("Each account is tied to its own Apple or Google sign-in (or this device only), with its own strap and data. To use a different account, sign in with it — your current data stays safe on this phone."))
        .font(.caption2).foregroundStyle(.tertiary)
    }.frame(maxWidth: .infinity, alignment: .leading).glassCard()
  }

  // Other accounts parked on this device — tap to switch (= sign in as that account; never a silent swap).
  @ViewBuilder private func accountRow(_ a: Account) -> some View {
    HStack(spacing: 12) {
      avatar(a.name).opacity(0.7)
      VStack(alignment: .leading, spacing: 2) {
        Text(a.name).font(.callout)
        backupBadge(ble.accountBackupState(a.id, active: false))
        if let email = ble.accountEmail(a.id) {
          Text(email).font(.caption2).foregroundStyle(.tertiary).lineLimit(1).truncationMode(.middle)
        }
      }
      Spacer()
      Text(a.strapID == nil ? L("No strap") : L("Strap")).font(.caption2).foregroundStyle(.tertiary)
      Image(systemName: "chevron.right").font(.caption2.weight(.semibold)).foregroundStyle(.tertiary)
    }
    .padding(.vertical, 8).padding(.horizontal, 12).frame(maxWidth: .infinity, alignment: .leading).glassCard(12)
    .contentShape(Rectangle())
    .onTapGesture { switchTo = a }
    .contextMenu {
      Button { renameID = a.id; renameText = a.name; showRename = true } label: { Label(L("Rename"), systemImage: "pencil") }
      Button(role: .destructive) { deleteID = a.id; deleteName = a.name; showDeleteAccount = true } label: { Label(L("Delete account"), systemImage: "trash") }
    }
  }

  // Backup-state badge: cloud (Apple/Google) = backed up; device-only = no backup (Decision #1); orphan = sign in (Decision #3).
  private func backupStyle(_ s: WhoopBLE.AccountBackupState) -> (text: String, icon: String, tint: Color) {
    switch s {
    case .cloud(let p):
      let prov = p == "apple" ? "Apple" : (p == "google" ? "Google" : "")
      return (prov.isEmpty ? L("Backed up") : String(format: L("Backed up · %@"), prov), "checkmark.icloud.fill", Brand.accent)
    case .deviceOnly:
      return (L("This device only · no backup"), "iphone", Color.secondary)
    case .orphan:
      return (L("Not backed up — sign in to back up"), "exclamationmark.icloud", Color.orange)
    }
  }
  @ViewBuilder private func backupBadge(_ s: WhoopBLE.AccountBackupState) -> some View {
    let st = backupStyle(s)
    Label(st.text, systemImage: st.icon).font(.caption2).labelStyle(.titleAndIcon).foregroundStyle(st.tint)
  }

  private func avatar(_ name: String) -> some View {
    Text(String(name.prefix(1)).uppercased())
      .font(.callout.weight(.semibold)).foregroundStyle(Brand.accent)
      .frame(width: 38, height: 38).background(Brand.accent.opacity(0.20), in: Circle())
  }

  private var batteryColor: Color {
    if ble.live.charging { return .green }
    if ble.live.battery < 0 { return Color.secondary }
    return ble.live.battery > 25 ? Brand.accent : .red
  }

  @ViewBuilder private var batteryHero: some View {
    VStack(spacing: 14) {
      ZStack {
        Circle().stroke(Brand.hairline, lineWidth: 14)
        if ble.live.battery >= 0 {
          Circle().trim(from: 0, to: CGFloat(min(max(ble.live.battery, 0), 100)) / 100)
            .stroke(batteryColor, style: StrokeStyle(lineWidth: 14, lineCap: .round))
            .rotationEffect(.degrees(-90))
        }
        VStack(spacing: 3) {
          if ble.live.battery >= 0 {
            Text("\(ble.live.battery)%").font(.system(size: 46, weight: .bold, design: .rounded))
            if ble.live.charging {
              Label(L("Charging"), systemImage: "bolt.fill").font(.caption.weight(.semibold))
                .labelStyle(.titleAndIcon).foregroundStyle(.green)
            } else {
              Text(L("Battery")).font(.caption).foregroundStyle(.secondary)
            }
          } else {
            Image(systemName: "bolt.slash.fill").font(.title).foregroundStyle(.secondary)
            Text(L("No battery data yet")).font(.caption2).foregroundStyle(.secondary)
          }
        }
      }.frame(width: 184, height: 184).padding(.top, 4)
      StatusPill(ble.status)
    }.frame(maxWidth: .infinity).glassCard()
  }

  @ViewBuilder private var infoCard: some View {
    VStack(alignment: .leading, spacing: 12) {
      SectionHeader("cpu", "Device info")
      infoRow("Strap", ble.live.serial.isEmpty ? "—" : ble.live.serial, mono: true)
      if ble.activeModel != .unknown { infoRow("Model", ble.activeModel == .mg ? "WHOOP MG" : "WHOOP 5.0") }
      if !ble.live.firmware.isEmpty { infoRow("Firmware", ble.live.firmware) }
      if !ble.live.hardwareRev.isEmpty { infoRow("Hardware", ble.live.hardwareRev, mono: true) }
      if ble.live.rssi != 0 { infoRow("Signal", signalQuality(ble.live.rssi)) }
    }.frame(maxWidth: .infinity, alignment: .leading).glassCard()
  }

  private func infoRow(_ label: String, _ value: String, mono: Bool = false) -> some View {
    HStack { Text(L(label)); Spacer()
      Text(value).font(mono ? .callout.monospaced() : .callout).foregroundStyle(.secondary) }
  }

}

/// Settings → Theme color: tap a preset swatch, or use the custom shade picker, to set the app-wide
/// primary/accent color (icons, lines, rings, tints) + the lightly-tinted background.
struct ThemeColorPicker: View {
  @ObservedObject var ble: WhoopBLE
  @ObservedObject private var loc = Loc.shared
  private let cols = [GridItem(.adaptive(minimum: 46), spacing: 14)]
  private var isCustom: Bool { !AccentTheme.allCases.contains { $0.accentColor.matches(ble.accent) } }
  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      SectionHeader("paintpalette.fill", "Theme color")
      Text(L("Primary color for icons, lines, rings and highlights. The background takes a soft tint of it."))
        .font(.caption2).foregroundStyle(.tertiary)
      LazyVGrid(columns: cols, spacing: 14) {
        ForEach(AccentTheme.allCases) { t in
          swatch(t.color, picked: ble.accent.matches(t.accentColor), label: L(t.label)) {
            ble.setAccentTheme(t)
          }
        }
      }
      Divider().overlay(Brand.hairline)
      // Fine-grained: the system shade picker (wheel / sliders / spectrum) writes any custom color.
      HStack(spacing: 12) {
        ColorPicker(selection: Binding(get: { ble.accent.color },
                                       set: { ble.setAccent(AccentColor($0)) }), supportsOpacity: false) {
          Label(L("Custom color"), systemImage: "eyedropper.halffull").font(.subheadline)
        }
        if isCustom {
          Image(systemName: "checkmark.circle.fill").font(.subheadline).foregroundStyle(Brand.accent)
        }
      }
      Text(L("Tap the color well for a full shade picker — pick any color you like.")).font(.caption2).foregroundStyle(.tertiary)
    }.frame(maxWidth: .infinity, alignment: .leading).glassCard()
  }
  @ViewBuilder private func swatch(_ c: Color, picked: Bool, label: String, _ tap: @escaping () -> Void) -> some View {
    Button { withAnimation(.easeInOut(duration: 0.2)) { tap() } } label: {
      Circle().fill(c).frame(width: 38, height: 38)
        .overlay(Circle().strokeBorder(Color.white.opacity(picked ? 0.95 : 0.0), lineWidth: 2.5))
        .overlay(Image(systemName: "checkmark").font(.footnote.weight(.bold))
          .foregroundStyle(Color.black.opacity(picked ? 0.8 : 0.0)))
        .shadow(color: c.opacity(picked ? 0.6 : 0.0), radius: 6)
    }.buttonStyle(.plain).accessibilityLabel(label)
  }
}

/// Hosts the global Settings sheet from a view that observes ONLY the router (not `ble`). Because `ble` is a plain
/// `let` (same shared reference every render) and the only @ObservedObject here is the router, this view's body —
/// and thus the `.sheet` machinery — is NOT re-evaluated on RootView's per-BLE-tick re-renders, only when
/// `openSettings` flips. That keeps the presented SettingsView's identity stable so its ScrollView doesn't reset.
struct SettingsSheetHost: View, Equatable {
  let ble: WhoopBLE
  @ObservedObject private var router = AppRouter.shared
  // Equatable + `.equatable()` at the call site → SwiftUI SKIPS re-evaluating this host when RootView re-renders on a
  // BLE tick (same `ble` ⇒ equal). The host (and its `.sheet`) then only re-render when `router` publishes, so the
  // presented SettingsView is never torn down/recreated by the live stream → no flicker / scroll reset.
  static func == (a: SettingsSheetHost, b: SettingsSheetHost) -> Bool { a.ble === b.ble }
  var body: some View {
    Color.clear
      .sheet(isPresented: $router.openSettings) {
        NavigationStack {
          SettingsView(ble: ble)
            .id("settings-view")        // pin identity so a re-run of the sheet closure REUSES this instance
                                        // (doesn't recreate it → no onAppear/loadProfile churn → no flicker/scroll-reset)
            .navigationTitle(L("Settings"))
            .toolbar { ToolbarItem(placement: .confirmationAction) {
              Button(L("Done")) { router.openSettings = false }
            } }
        }
        .tint(Brand.accent).preferredColorScheme(.dark)
      }
  }
}

struct SettingsView: View {
  let ble: WhoopBLE                    // plain `let`, NOT @ObservedObject: re-render is driven by ble.$configRev
  @State private var uiRefresh = 0     // (config changes only) so the per-packet live stream doesn't rebuild this
                                       // ScrollView and reset the scroll position mid-scroll.
  @ObservedObject private var chat = ChatStore.shared
  @ObservedObject private var loc = Loc.shared
  @ObservedObject private var router = AppRouter.shared
  @State private var apiKey = ""
  @State private var aiProvider = 0          // 0 Anthropic · 1 OpenAI-compatible (OpenRouter/local)
  @State private var aiBaseURL = ""
  @State private var aiModel = ""
  @State private var weight = 83.0
  @State private var birthDate = Calendar.current.date(byAdding: .year, value: -25, to: Date()) ?? Date()
  @State private var male = true
  @State private var height = 183.0
  @State private var activity = 2
  @State private var bodyFat = 0.0      // C3: 0 = not set (uses Mifflin); >3 enables Katch-McArdle
  @State private var measuredBMR = 0.0  // InBody/lab measured BMR (0 = use formula)
  @State private var sleepStartHour = 23   // typical bedtime hour — bounds main-sleep detection (default 23:00)
  @State private var sleepEndHour = 8      // typical wake hour (default 08:00)
  @State private var aiTestResult = "" // "Test AI" round-trip outcome
  @State private var aiTesting = false
  @State private var showResetStoredHealthConfirm = false
  @State private var showClearChatConfirm = false
  @State private var showClearAPIKeyConfirm = false
  @State private var showClearCoachMemoryConfirm = false
  @State private var showDeleteAllBodyScansConfirm = false
  @State private var showClearRestartBuffersConfirm = false
  @State private var showReprocessLastNightConfirm = false
  @State private var showSyncFromStrapConfirm = false
  @State private var showRestoreICloudPicker = false
  @State private var icloudBackups: [WhoopBLE.ICloudBackup] = []
  @State private var restoreResult = ""
  @State private var coachMemo = ""    // "about me / goals" injected into the AI dossier
  // Curated OpenRouter models suited to the coach (chat + meal/InBody vision), grouped by cost. Ids + prices
  // (USD input/output per 1M tokens) verified against the live models API (Jun 2026; free list re-checked Nov 2026 —
  // llama-3.3-70b:free was delisted). Roster shifts — the custom field below is the escape hatch; re-verify ids before changing.
  struct ORModel: Identifiable { let id: String; let name: String; let vision: Bool; let cost: String }
  static let orFree: [ORModel] = [
    .init(id: "google/gemma-4-31b-it:free",             name: "Gemma 4 31B",          vision: true,  cost: "free"),
    .init(id: "nvidia/nemotron-3.5-super-vl:free",      name: "Nemotron 3.5 Super VL", vision: true,  cost: "free"),
    .init(id: "nvidia/nemotron-3-ultra-550b-a55b:free", name: "Nemotron 3 Ultra",     vision: false, cost: "free"),
  ]
  static let orCheap: [ORModel] = [
    .init(id: "google/gemini-2.5-flash-lite", name: "Gemini 2.5 Flash Lite", vision: true,  cost: "$0.10/$0.40"),
    .init(id: "google/gemini-2.5-flash",      name: "Gemini 2.5 Flash",      vision: true,  cost: "$0.30/$2.50"),
    .init(id: "deepseek/deepseek-v4-pro",     name: "DeepSeek V4 Pro",       vision: false, cost: "$0.44/$0.87"),
    .init(id: "x-ai/grok-4.3",                name: "Grok 4.3",              vision: true,  cost: "$1.25/$2.50"),
    .init(id: "google/gemini-3.5-flash",      name: "Gemini 3.5 Flash",      vision: true,  cost: "$1.50/$9"),
  ]
  static let orTop: [ORModel] = [
    .init(id: "google/gemini-2.5-pro",     name: "Gemini 2.5 Pro",  vision: true, cost: "$1.25/$10"),
    .init(id: "anthropic/claude-opus-4.7", name: "Claude Opus 4.7", vision: true, cost: "$5/$25"),
    .init(id: "openai/gpt-5.5",            name: "GPT-5.5",         vision: true, cost: "$5/$30"),
  ]
  @ViewBuilder func orModelButton(_ m: SettingsView.ORModel) -> some View {
    Button {
      aiModel = m.id
      if aiBaseURL.isEmpty { aiBaseURL = "https://openrouter.ai/api/v1" }
    } label: {
      Label("\(m.name) · \(m.cost)", systemImage: aiModel == m.id ? "checkmark" : (m.vision ? "photo" : "text.bubble"))
    }
  }
  func loadProfile() { let p = ble.profile; birthDate = p.birthDate ?? (Calendar.current.date(byAdding: .year, value: -max(1, p.age), to: Date()) ?? Date()); male = p.male; height = p.heightCm; activity = p.activity; weight = p.weightKg; bodyFat = p.bodyFatPct ?? 0; measuredBMR = p.measuredBMR ?? 0
    sleepStartHour = p.sleepStartHour; sleepEndHour = p.sleepEndHour
    aiProvider = ble.aiProvider; aiBaseURL = ble.aiBaseURL; aiModel = ble.aiModel; coachMemo = ble.coachMemo }
  var body: some View {
    // NOTE: a plain ScrollView here, NOT ScrollViewReader. On Local the strap streams → `ble` republishes every BLE
    // tick → this view rebuilds; ScrollViewReader reset the scroll offset to 0 mid-scroll on each rebuild (the screen
    // "bounced to the top"). Plain ScrollView preserves the offset across rebuilds. The locked-coach deep-link no
    // longer auto-scrolls to the AI section (minor) — it just opens Settings.
    ScrollView {
      VStack(spacing: 16) {
        if !ble.dataUnlocked {                          // login gate: locked → only language/appearance/sign-in work
          VStack(alignment: .leading, spacing: 8) {
            Label(L("You're signed out"), systemImage: "lock.fill").font(.subheadline.weight(.semibold)).foregroundStyle(Brand.accent)
            Text(L("Language and appearance are available below. Sign in to manage your profile, devices, AI coach, and health data.")).font(.caption).foregroundStyle(.secondary)
            NavigationLink { E2EESettingsView(ble: ble) } label: {
              Text(L("Sign in")).font(.caption.weight(.bold)).padding(.horizontal, 16).padding(.vertical, 8)
                .background(Brand.accent, in: Capsule()).foregroundStyle(.black)
            }.buttonStyle(.plain)
          }.frame(maxWidth: .infinity, alignment: .leading).glassCard()
        } else {                                        // signed in: a prominent, easy-to-find Sign out (App Review 2.1a — was buried under Cloud Sync)
          VStack(alignment: .leading, spacing: 10) {
            SectionHeader("person.crop.circle", "Account")
            if let email = ble.accountEmail(WhoopBLE.activeAccountID) {
              HStack { Text(L("Signed in")); Spacer(); Text(email).font(.callout).foregroundStyle(.secondary) }
            }
            Button(role: .destructive) { ble.signOutAndSwitch() } label: {
              Label(L("Sign out"), systemImage: "rectangle.portrait.and.arrow.right")
            }
            Text(L("Signing out hides your data on this device until you sign in again. Nothing is deleted. Manage cloud backup and account deletion under Cloud Sync below."))
              .font(.caption2).foregroundStyle(.tertiary)
          }.frame(maxWidth: .infinity, alignment: .leading).glassCard()
        }
        VStack(alignment: .leading, spacing: 12) {
          SectionHeader("globe", "Language")
          Picker(L("Language"), selection: Binding(get: { loc.lang }, set: { loc.lang = $0 })) {
            Text("English").tag(Lang.en); Text("ไทย").tag(Lang.th)
          }.pickerStyle(.segmented)
        }.frame(maxWidth: .infinity, alignment: .leading).glassCard()
        ThemeColorPicker(ble: ble)
        Group {     // login gate: these touch account data / the strap → disabled while locked
        VStack(alignment: .leading, spacing: 12) {
          SectionHeader(Sym.settings, "Device")
          HStack { Text(L("Status")); Spacer(); StatusPill(ble.status) }
          if !ble.live.serial.isEmpty {
            HStack { Text(L("Strap")); Spacer(); Text(ble.live.serial).font(.callout.monospaced()).foregroundStyle(.secondary) }
          }
          if ble.live.battery >= 0 {
            HStack { Text(L("Battery")); Spacer()
              if ble.live.charging {
                Label(L("Charging"), systemImage: "bolt.fill").labelStyle(.titleAndIcon)
                  .font(.caption.weight(.semibold)).foregroundStyle(Color.green)
              }
              Label("\(ble.live.battery)%", systemImage: ble.live.charging ? "battery.100.bolt" : (ble.live.battery > 60 ? "battery.100" : (ble.live.battery > 25 ? "battery.50" : "battery.25")))
                .labelStyle(.titleAndIcon).foregroundStyle(ble.live.battery > 25 || ble.live.charging ? Color.secondary : Color.red) }
          }
          if ble.live.rssi != 0 {
            HStack { Text(L("Signal")); Spacer(); Text(signalQuality(ble.live.rssi)).foregroundStyle(.secondary) }
          }
          if !ble.live.firmware.isEmpty {
            HStack { Text(L("Firmware")); Spacer(); Text(ble.live.firmware).font(.callout).foregroundStyle(.secondary) }
          }
          NavigationLink { DeviceView(ble: ble) } label: {
            HStack { Label(L("Device & straps"), systemImage: "badge.plus.radiowaves.right"); Spacer()
              if !ble.knownStraps.isEmpty { Text("\(ble.knownStraps.count)").foregroundStyle(.secondary) }
              Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary) }
          }.buttonStyle(.plain)
          Button { ble.requestBattery() } label: { Label(L("Battery info"), systemImage: "battery.100") }
            .disabled(!ble.bleLabModeEnabled)
          Divider().opacity(0.4)
          Button { showSyncFromStrapConfirm = true } label: {
            if ble.backfilling {
              Label(L("Syncing from strap…"), systemImage: "arrow.triangle.2.circlepath")
            } else {
              Label(L("Sync from strap"), systemImage: "arrow.down.circle")
            }
          }.disabled(ble.backfilling || !ble.live.connected)
          Text(L("Pull data your strap saved while your phone was away — e.g. a workout or a night without your phone nearby. Recovers heart rate, strain, resting HR, temperature and a sleep estimate; full HRV and recovery still need your phone close by."))
            .font(.caption2).foregroundStyle(.tertiary)
          if let r = ble.backfillResult {
            Text(r).font(.caption).foregroundStyle(.secondary)
          }
        }.frame(maxWidth: .infinity, alignment: .leading).glassCard()
        }.disabled(!ble.dataUnlocked).opacity(ble.dataUnlocked ? 1 : 0.55)   // end gated group (Device)
        VStack(alignment: .leading, spacing: 12) {
          SectionHeader("lock.icloud.fill", "Cloud Sync")
          NavigationLink { E2EESettingsView(ble: ble) } label: {
            HStack { Label(L("End-to-end encrypted sync"), systemImage: "lock.shield"); Spacer()
              Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary) }
          }.buttonStyle(.plain)
          Text(L("Encrypt your data on-device — only you hold the keys. The foundation for private sync across your devices."))
            .font(.caption2).foregroundStyle(.tertiary)
        }.frame(maxWidth: .infinity, alignment: .leading).glassCard()
        Group {     // login gate: all account-data / strap / AI / Health settings → disabled while locked
        if ble.isAdmin {     // admin-only: live-device writes, reprocess/finalize night, reboot/backfill strap
        VStack(alignment: .leading, spacing: 12) {
          SectionHeader("wrench.and.screwdriver.fill", "Lab tools")
          Toggle(isOn: Binding(get: { ble.bleLabModeEnabled }, set: { ble.setBleLabMode($0) })) {
            Label(L("Enable live-device writes (I authorize)"), systemImage: ble.bleLabModeEnabled ? "lock.open.fill" : "lock.fill")
              .font(.subheadline.weight(.semibold)).foregroundStyle(ble.bleLabModeEnabled ? Brand.low : .secondary)
          }
          Text(L("Required to stream data, run the strap alarm, and backfill from the strap. You authorize these writes to your own strap."))
            .font(.caption2).foregroundStyle(.tertiary)
          Toggle(L("Show experimental metrics (skin temp)"), isOn: Binding(
            get: { ble.candidateMetricPromotionEnabled }, set: { ble.setCandidateMetrics($0) }))
          Text("Skin temperature is an uncalibrated candidate decode — trust the trend vs your baseline, not the absolute °C.")
            .font(.caption2).foregroundStyle(.tertiary)
          NavigationLink { AlarmView(ble: ble) } label: {
            HStack { Label(L("Alarm"), systemImage: ble.alarmEnabled ? "alarm.fill" : "alarm")
              Spacer()
              if ble.alarmEnabled, let t = ble.alarmTarget { Text(clockTime(t.timeIntervalSince1970)).foregroundStyle(.secondary) } }
          }
          Button { ble.buzz() } label: { Label(L("Test buzz"), systemImage: "dot.radiowaves.left.and.right") }
          Button { ble.toggleTestLiveActivity() } label: { Label(L("Test Live Activity"), systemImage: "platter.filled.bottom.iphone") }
          Button { ble.rebootStrap() } label: { Label(L("Reboot strap"), systemImage: "arrow.clockwise") }
            .disabled(!ble.bleLabModeEnabled)
          Button { ble.runBackfill() } label: { Label(L("Backfill flash history"), systemImage: Sym.clock) }
            .disabled(!ble.bleLabModeEnabled)
          Button { showReprocessLastNightConfirm = true } label: {
            Label(L("Re-process last night (clear & rebuild from strap)"), systemImage: "arrow.triangle.2.circlepath")
          }.tint(Brand.accent)
          Button { ble.finalizeNight() } label: { Label(L("Finalize night (test)"), systemImage: Sym.sleep) }
          // ECG probe entry removed from Settings — ECG capture is region-blocked / RE-paused, so it never produced a
          // real ECG and only confused users. EcgProbeView + the probe machinery stay in code as dormant lab infra.
          if !ble.bleLabModeEnabled {
            Text("Locked actions are blocked by the BLE write policy; this screen shows the policy before you tap.")
              .font(.caption2).foregroundStyle(.tertiary)
          }
        }.frame(maxWidth: .infinity, alignment: .leading).glassCard()
        }     // end admin-only Lab tools
        VStack(alignment: .leading, spacing: 12) {
          SectionHeader(Sym.clock, "Data & Calibration")
          Button { ble.recordMeasuredHRmax() } label: { Label("Set HRmax = peak \(ble.live.peakHR)", systemImage: Sym.heart) }
        }.frame(maxWidth: .infinity, alignment: .leading).glassCard()
        VStack(alignment: .leading, spacing: 12) {
          SectionHeader(Sym.heart, "Profile")
          DatePicker(selection: $birthDate, in: ...Date(), displayedComponents: .date) {
            HStack { Text(L("Date of birth")); Spacer(); Text(String(format: L("age %d"), Profile.years(from: birthDate, to: Date()))).foregroundStyle(.secondary) }
          }
          Picker(L("Sex"), selection: $male) { Text(L("Male")).tag(true); Text(L("Female")).tag(false) }.pickerStyle(.segmented)
          Stepper(value: $height, in: 120...220, step: 1) { HStack { Text(L("Height")); Spacer(); Text("\(Int(height)) cm").foregroundStyle(.secondary) } }
          Stepper(value: $weight, in: 40...160, step: 0.5) { HStack { Text(L("Weight")); Spacer(); Text(String(format: "%.0f kg", weight)).foregroundStyle(.secondary) } }
          Picker(L("Activity"), selection: $activity) {
            Text(L("Sedentary")).tag(0); Text(L("Light")).tag(1); Text(L("Moderate")).tag(2)
            Text(L("Very")).tag(3); Text(L("Extra")).tag(4)
          }.pickerStyle(.menu)
          Stepper(value: $bodyFat, in: 0...50, step: 0.5) {     // C3: optional → Katch-McArdle (lean-mass) BMR
            HStack { Text(L("Body fat")); Spacer()
              Text(bodyFat > 3 ? String(format: "%.1f%%", bodyFat) : L("not set")).foregroundStyle(.secondary) } }
          Text(L("Adding body-fat % switches BMR to Katch-McArdle (more accurate for lean/athletic bodies)."))
            .font(.caption2).foregroundStyle(.tertiary)
          Stepper(value: $measuredBMR, in: 0...4000, step: 5) {     // InBody/lab measured BMR → most accurate
            HStack { Text(L("Measured BMR")); Spacer()
              Text(measuredBMR > 500 ? String(format: "%.0f kcal", measuredBMR) : L("use formula")).foregroundStyle(.secondary) } }
          Text(L("From an InBody scan or lab test — overrides the estimate for the most accurate calorie targets."))
            .font(.caption2).foregroundStyle(.tertiary)
          Button {
            var p = ble.profile                          // mutate existing → preserves sleep window etc.; age auto-derives from DOB
            p.birthDate = birthDate; p.male = male; p.weightKg = weight; p.heightCm = height; p.activity = activity
            p.bodyFatPct = bodyFat > 3 ? bodyFat : nil; p.measuredBMR = measuredBMR > 500 ? measuredBMR : nil
            ble.setProfile(p)
            ble.setWeight(weight)                       // also log today's weight for the trend
          } label: { Label(L("Save profile"), systemImage: "checkmark") }
        }.frame(maxWidth: .infinity, alignment: .leading).glassCard()
        VStack(alignment: .leading, spacing: 10) {                 // sleep schedule — bounds main-sleep detection
          SectionHeader(Sym.sleep, "Sleep schedule")
          DatePicker(L("Usual bedtime"), selection: Binding(
            get: { Calendar.current.date(bySettingHour: sleepStartHour, minute: 0, second: 0, of: Date()) ?? Date() },
            set: { d in sleepStartHour = Calendar.current.component(.hour, from: d)
                   ble.setSleepWindow(startHour: sleepStartHour, endHour: sleepEndHour) }),
            displayedComponents: .hourAndMinute)
          DatePicker(L("Latest wake-up"), selection: Binding(
            get: { Calendar.current.date(bySettingHour: sleepEndHour, minute: 0, second: 0, of: Date()) ?? Date() },
            set: { d in sleepEndHour = Calendar.current.component(.hour, from: d)
                   ble.setSleepWindow(startHour: sleepStartHour, endHour: sleepEndHour) }),
            displayedComponents: .hourAndMinute)
          Text(L("Main sleep is only recorded inside this window, so a long daytime rest isn't logged as a night (it stays a nap). Work nights? Set it to your daytime sleep instead."))
            .font(.caption2).foregroundStyle(.tertiary)
        }.frame(maxWidth: .infinity, alignment: .leading).glassCard()
        VStack(alignment: .leading, spacing: 10) {                 // Apple Health connection
          SectionHeader("heart.text.square", "Apple Health")
          Toggle("Share live vitals", isOn: Binding(get: { ble.healthShareVitalsOptIn }, set: { ble.setHealthShareVitalsOptIn($0) }))
          Toggle("Share sleep stages", isOn: Binding(get: { ble.healthShareSleepOptIn }, set: { ble.setHealthShareSleepOptIn($0) }))
          Toggle("Share activity, energy, and workouts", isOn: Binding(get: { ble.healthShareActivityOptIn }, set: { ble.setHealthShareActivityOptIn($0) }))
          Toggle("Share body weight", isOn: Binding(get: { ble.healthShareBodyOptIn }, set: { ble.setHealthShareBodyOptIn($0) }))
          Toggle("Read iPhone steps", isOn: Binding(get: { ble.healthReadStepsOptIn }, set: { ble.setHealthReadStepsOptIn($0) }))
          HStack {
            Text(ble.healthConnected ? L("Connected") : L("Not connected"))
              .font(.subheadline.weight(.semibold)).foregroundStyle(ble.healthConnected ? Brand.high : .secondary)
            Spacer()
            Button { ble.connectHealth() } label: {
              Label(ble.healthConnected ? L("Re-check") : L("Connect Apple Health"), systemImage: "heart.fill")
                .font(.subheadline.weight(.semibold))
            }.buttonStyle(.plain).foregroundStyle(ble.healthAnyScopeEnabled ? Brand.accent : .secondary)
              .disabled(!ble.healthAnyScopeEnabled)
          }
          Text("Apple Health permission is scoped to the toggles above. Candidate custom BLE values and PPG/fallback HRV are blocked by export policy; sleep stages and energy are labeled as local heuristic/derived samples.")
            .font(.caption2).foregroundStyle(.tertiary)
          if ble.healthConnected, ble.healthWriteOK + ble.healthWriteFail > 0 {   // write telemetry → verify writes land
            HStack(spacing: 6) {
              Image(systemName: ble.healthWriteFail == 0 ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
                .font(.caption).foregroundStyle(ble.healthWriteFail == 0 ? Brand.high : Brand.low)
              Text(healthWriteLine(ble)).font(.caption2).foregroundStyle(.secondary)
            }
            if let e = ble.healthLastError, ble.healthWriteFail > 0 { Text(e).font(.caption2).foregroundStyle(Brand.low).lineLimit(2) }
          }
          if !ble.healthAvailable { Text(L("Apple Health isn't available on this device.")).font(.caption2).foregroundStyle(Brand.low) }
          else if !ble.healthAnyScopeEnabled { Text("Choose at least one Health scope before connecting.").font(.caption2).foregroundStyle(.tertiary) }
          else if !ble.healthConnected { Text(L("If nothing happens, enable WhoopLocal in Settings → Health → Data Access.")).font(.caption2).foregroundStyle(.tertiary) }
        }.frame(maxWidth: .infinity, alignment: .leading).glassCard()
        VStack(alignment: .leading, spacing: 10) {                 // proactive coach push insights
          SectionHeader("bell.badge", "Proactive coach")
          Toggle(L("Daily insight notifications"), isOn: Binding(get: { ble.proactiveOptIn }, set: { ble.setProactiveOptIn($0) }))
          Button { Notifier.requestAuth() } label: {
            Label("Enable notification permission", systemImage: "bell.badge")
              .font(.caption.weight(.semibold))
          }.buttonStyle(.plain).foregroundStyle(Brand.accent)
          Text(L("Morning report · workout summary · stress & rest-HR alerts · Move-goal · bedtime reminder · day in review · inactivity nudge. All computed on-device from your data."))
            .font(.caption2).foregroundStyle(.tertiary)
        }.frame(maxWidth: .infinity, alignment: .leading).glassCard()
        NavigationLink { ReferencesView() } label: {               // 1.4.1: findable citations for health/fitness calculations
          VStack(alignment: .leading, spacing: 6) {
            HStack {
              Label(L("Scientific references"), systemImage: "book.closed").font(.subheadline.weight(.semibold))
              Spacer(); Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
            }
            Text(L("Peer-reviewed sources behind every estimate. Each metric's ⓘ also links its own sources. Wellness & fitness only — not a medical device.")).font(.caption2).foregroundStyle(.tertiary)
          }.frame(maxWidth: .infinity, alignment: .leading).glassCard()
        }.buttonStyle(.plain)
        if ble.isAdmin {                                           // 1.4.1: rhythm/AFib hidden from public + reviewer; admin-only
        VStack(alignment: .leading, spacing: 10) {                 // passive irregular-rhythm (AFib) screening
          SectionHeader("waveform.path.ecg", "Irregular-rhythm screening")
          Toggle(L("Background rhythm screening"), isOn: Binding(get: { ble.afScreenOptIn }, set: { ble.setAFScreenOptIn($0) }))
          Text(L("Off by default. When on, your heart rhythm is checked in the background while you're still; if several readings look irregular you'll get one notification. Wellness only — NOT a medical device and does not diagnose AFib. See it in Monitor → Heart rhythm check."))
            .font(.caption2).foregroundStyle(.tertiary)
        }.frame(maxWidth: .infinity, alignment: .leading).glassCard()
        }
        Color.clear.frame(height: 0).id("ai-section")          // scroll anchor — locked AI buttons jump here
        VStack(alignment: .leading, spacing: 12) {
          SectionHeader(Sym.coach, "AI Coach (optional)")
          // 5.1.1/5.1.2 — explicit consent BEFORE any personal data is sent to a third-party AI provider.
          VStack(alignment: .leading, spacing: 8) {
            Label(L("AI data-sharing consent"), systemImage: "hand.raised.fill").font(.subheadline.weight(.semibold)).foregroundStyle(Brand.accent)
            Text(String(format: L("The AI coach is optional and stays OFF until you agree here — no data is sent to any AI service before then. When you use it, GenieMax sends your profile, today's metric summary, and the text or photos you provide to %@ to generate a reply. Extra data (recent history, workouts, food, body composition, photos) is sent only if you switch on its scope below. Your data goes directly to that provider and is handled under their privacy policy — it never passes through our servers."), ble.aiProviderName))
              .font(.caption2).foregroundStyle(.secondary)
            if let pp = URL(string: WhoopBLE.privacyPolicyURL) {
              Link(destination: pp) { Label(L("Read our Privacy Policy"), systemImage: "lock.shield").font(.caption.weight(.semibold)) }.foregroundStyle(Brand.accent)
            }
            if ble.aiConsentAccepted {
              HStack(spacing: 6) {
                Label(L("You agreed to AI data sharing"), systemImage: "checkmark.seal.fill").font(.caption.weight(.semibold)).foregroundStyle(Brand.high)
                Spacer()
                Button(L("Revoke")) { ble.setAIConsent(false) }.font(.caption.weight(.semibold)).buttonStyle(.plain).foregroundStyle(Brand.low)
              }
            } else {
              Button { ble.setAIConsent(true) } label: {
                Label(L("I agree — enable AI data sharing"), systemImage: "checkmark.circle.fill").font(.subheadline.weight(.semibold)).frame(maxWidth: .infinity)
              }.buttonStyle(.borderedProminent).tint(Brand.accent)
            }
          }.padding(12).background(Brand.accent.opacity(0.08), in: RoundedRectangle(cornerRadius: 14))
          Toggle(L("Use AI coach"), isOn: Binding(get: { ble.aiOptIn }, set: { ble.setAIOptIn($0) }))
          Text("Default AI scope sends only profile, today's live summary, and your chat text. Enable extra scopes below only when needed.")
            .font(.caption2).foregroundStyle(.tertiary)
          // Guided zero-config setup for non-technical users — a free model + their own key (no credit card; chats go
          // straight to the provider, we never see them). Power-user fields stay below.
          VStack(alignment: .leading, spacing: 8) {
            Label(L("Quick setup — free AI coach"), systemImage: "sparkles").font(.subheadline.weight(.semibold)).foregroundStyle(Brand.accent)
            Text(L("Free, no credit card. Your chats go straight to the AI provider — they never pass through our servers."))
              .font(.caption2).foregroundStyle(.secondary)
            Link(destination: URL(string: "https://openrouter.ai/keys")!) {
              Label(L("1. Create a free key (opens OpenRouter)"), systemImage: "safari").font(.caption.weight(.semibold))
            }.foregroundStyle(Brand.accent)
            SecureField(L("2. Paste your key (starts with sk-or-)"), text: $apiKey)
              .autocorrectionDisabled().noAutocap()
              .padding(10).background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 10))
            Button {
              // Nemotron VL, not Gemma: gemma-4-31b-it:free was 429 "rate-limited upstream" on every try (Nov 2026);
              // Nemotron 3.5 Super VL :free answered chat + photos. Free rosters shift — re-check before changing.
              aiProvider = 1; aiBaseURL = "https://openrouter.ai/api/v1"; aiModel = "nvidia/nemotron-3.5-super-vl:free"
              ble.setAIBackend(provider: 1, baseURL: aiBaseURL, model: aiModel)
              if !apiKey.isEmpty { ble.setAPIKey(apiKey); apiKey = "" }
              ble.setAIOptIn(true)
              aiTesting = true; aiTestResult = ""
              Task { let r = await ble.testAI(); await MainActor.run { aiTestResult = r; aiTesting = false } }
            } label: {
              Label(aiTesting ? L("Activating…") : L("3. Activate free coach"), systemImage: "checkmark.circle.fill")
                .font(.subheadline.weight(.semibold)).frame(maxWidth: .infinity)
            }.buttonStyle(.borderedProminent).tint(Brand.accent).disabled(apiKey.isEmpty || aiTesting)
            Text(L("Uses a free model (Nemotron VL — handles chat and meal/InBody photos) on your own ~50 chats/day quota. Pick other models below."))
              .font(.caption2).foregroundStyle(.tertiary)
          }.padding(12).background(Brand.accent.opacity(0.08), in: RoundedRectangle(cornerRadius: 14))
          Toggle("Share recent health history", isOn: Binding(get: { ble.aiShareHistoryOptIn }, set: { ble.setAIShareHistoryOptIn($0) }))
          Toggle("Share workouts", isOn: Binding(get: { ble.aiShareWorkoutsOptIn }, set: { ble.setAIShareWorkoutsOptIn($0) }))
          Toggle("Share food logs", isOn: Binding(get: { ble.aiShareFoodOptIn }, set: { ble.setAIShareFoodOptIn($0) }))
          Toggle("Share body composition", isOn: Binding(get: { ble.aiShareBodyOptIn }, set: { ble.setAIShareBodyOptIn($0) }))
          Toggle("Coach memory", isOn: Binding(get: { ble.coachMemoryOptIn }, set: { ble.setCoachMemoryOptIn($0) }))
          Text("Off by default. When enabled, the coach may make a second AI call after chat replies to extract durable preferences and reuse them in future dossiers.")
            .font(.caption2).foregroundStyle(.tertiary)
          Toggle("Allow AI photo uploads", isOn: Binding(get: { ble.visionPhotoUploadOptIn }, set: { ble.setVisionPhotoUploadOptIn($0) }))
          Text("Off by default. When enabled, meal photos, InBody photos, and chat attachments can be sent to the chosen AI provider. Stored InBody photo retention is controlled separately below.")
            .font(.caption2).foregroundStyle(.tertiary)
          Toggle("Keep body-scan photos", isOn: Binding(get: { ble.keepBodyScanPhotos }, set: { ble.setKeepBodyScanPhotos($0) }))
          Text("Off by default. InBody photos are discarded after parsing unless this is enabled.")
            .font(.caption2).foregroundStyle(.tertiary)
          Text(L("Your name (so the coach can greet you)")).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
          TextField(L("Name"), text: Binding(get: { ble.userName }, set: { ble.setUserName($0) }))
            .font(.callout).padding(10).background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 10))
          Text(L("About me / goals (the AI uses this every chat)")).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
          TextField(L("e.g. training for a 10k, knee recovery, want to lose fat keep muscle…"), text: $coachMemo, axis: .vertical)
            .lineLimit(2...4).font(.callout)
            .padding(10).background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 10))
          Picker(L("Provider"), selection: $aiProvider) {
            Text(L("Anthropic")).tag(0); Text(L("OpenAI-compatible")).tag(1)
          }.pickerStyle(.segmented)
          if aiProvider == 1 {                                     // OpenRouter / OpenAI / local
            Button(L("Use OpenRouter preset")) { aiBaseURL = "https://openrouter.ai/api/v1"; if aiModel.isEmpty { aiModel = "nvidia/nemotron-3.5-super-vl:free" } }
              .font(.caption.weight(.semibold)).buttonStyle(.plain).foregroundStyle(Brand.accent)
            TextField(L("Base URL (e.g. https://openrouter.ai/api/v1)"), text: $aiBaseURL)
              .autocorrectionDisabled().noAutocap()
              .padding(10).background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 10))
            Menu {                                                  // pick a model instead of typing the id
              Section(L("Free")) { ForEach(SettingsView.orFree) { orModelButton($0) } }
              Section(L("Cheap")) { ForEach(SettingsView.orCheap) { orModelButton($0) } }
              Section(L("Top-tier")) { ForEach(SettingsView.orTop) { orModelButton($0) } }
            } label: {
              HStack {
                Text(L("Pick a model")).font(.callout.weight(.semibold)).foregroundStyle(Brand.accent)
                Spacer()
                Text(aiModel.isEmpty ? L("custom") : aiModel).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                Image(systemName: "chevron.up.chevron.down").font(.caption2).foregroundStyle(.secondary)
              }.padding(10).background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 10))
            }
            TextField(L("…or type a model id (e.g. google/gemma-4-31b-it:free)"), text: $aiModel)
              .autocorrectionDisabled().noAutocap()
              .padding(10).background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 10))
            Text(L("Prices = USD input/output per 1M tokens (a coach chat ≈ a few thousand tokens). 📷 = handles photos; others are text-only. :free models use your free daily quota."))
              .font(.caption2).foregroundStyle(.tertiary)
          }
          SecureField(aiProvider == 1 ? L("API key (e.g. OpenRouter sk-or-…)") : L("Anthropic API key"), text: $apiKey)
            .autocorrectionDisabled().noAutocap()
            .padding(10).background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 10))
          HStack(spacing: 10) {
            Button { ble.setAIBackend(provider: aiProvider, baseURL: aiBaseURL, model: aiModel)
              ble.setCoachMemo(coachMemo.trimmingCharacters(in: .whitespacesAndNewlines))
              if !apiKey.isEmpty { ble.setAPIKey(apiKey); apiKey = "" }
              aiTestResult = "" } label: { Label(L("Save AI settings"), systemImage: "key.fill").font(.subheadline.weight(.semibold)) }.buttonStyle(.plain).foregroundStyle(Brand.accent)
            Spacer()
            Button { aiTesting = true; aiTestResult = ""
              Task { let r = await ble.testAI(); await MainActor.run { aiTestResult = r; aiTesting = false } } } label: {
              Label(aiTesting ? L("Testing…") : L("Test AI"), systemImage: "bolt.horizontal.circle").font(.subheadline.weight(.semibold))
            }.buttonStyle(.plain).foregroundStyle(Brand.accent).disabled(aiTesting || !ble.llmConfig.hasKey)
          }
          if !aiTestResult.isEmpty {
            Text(aiTestResult).font(.caption2).foregroundStyle(aiTestResult.hasPrefix("✓") ? Brand.high : Brand.low)
              .frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
          }
          Text("Save first, then Test AI to confirm the key + provider + model work. When AI coach is enabled, chat sends your profile, today's summary, and chat text to the chosen provider. History, workouts, food logs, body metrics, memory, and photos are sent only when their separate toggles are enabled. Key stays in your Keychain. Offline coach works without it.")
            .font(.caption2).foregroundStyle(.secondary)
          if !ble.coachLearnings.isEmpty {                          // self-improving memory — what the coach has learned
            Text(String(format: L("Coach memory: %d things learned"), ble.coachLearnings.count))
              .font(.caption2).foregroundStyle(.tertiary)
            Text("Retains up to 40 learned facts locally in UserDefaults. Export or delete them here anytime.")
              .font(.caption2).foregroundStyle(.tertiary)
            HStack(spacing: 12) {
              ShareLink(item: ble.coachLearningsExport) {
                Label("Export coach memory", systemImage: "square.and.arrow.up").font(.caption2)
              }.buttonStyle(.plain).foregroundStyle(Brand.accent)
              Button(role: .destructive) { showClearCoachMemoryConfirm = true } label: {
                Label(L("Clear coach memory"), systemImage: "trash").font(.caption2)
              }.buttonStyle(.plain).foregroundStyle(Brand.low)
            }
          }
        }.frame(maxWidth: .infinity, alignment: .leading).glassCard()
        if ble.isAdmin {     // admin-only: data exports, iCloud export, reset health, clear buffers, delete scans
        VStack(alignment: .leading, spacing: 12) {
          SectionHeader("externaldrive.badge.person.crop", "Local data controls")
          Text("Local health, chat, photo, and coach data stay on this device unless you enable a cloud, AI, Health, or export action. Use these controls before sharing, testing, or handing off the phone.")
            .font(.caption2).foregroundStyle(.tertiary)
          ShareLink(item: ble.localDataInventoryExport) {
            Label("Export storage map", systemImage: "doc.text.magnifyingglass")
              .font(.subheadline.weight(.semibold))
          }.buttonStyle(.plain).foregroundStyle(Brand.accent)
          ShareLink(item: ble.localStateExport) {
            Label("Export local state JSON (sensitive)", systemImage: "square.and.arrow.up")
              .font(.subheadline.weight(.semibold))
          }.buttonStyle(.plain).foregroundStyle(Brand.accent)
          Text("The local state export can include health history, workouts, meals, profile, coach memo, and retained body-scan photo payloads.")
            .font(.caption2).foregroundStyle(.tertiary)
          // iCloud auto-export → feeds a companion assistant on your PC. Opt-in, default OFF, this account only.
          Divider().opacity(0.4)
          Toggle(isOn: Binding(get: { ble.icloudExportOptIn }, set: { ble.setICloudExportOptIn($0) })) {
            Label("Auto-export to iCloud (for PC)", systemImage: "icloud.and.arrow.up")
              .font(.subheadline.weight(.semibold))
          }.tint(Brand.accent)
          Text(ble.iCloudAvailable
               ? "Writes a photo-free copy of this account's data to iCloud Drive › GenieMax so a companion app on your PC can read it. Only this account. Off by default."
               : "Sign in to iCloud and turn on iCloud Drive on this device to use this.")
            .font(.caption2).foregroundStyle(.tertiary)
          if ble.icloudExportOptIn {
            HStack(spacing: 12) {
              Button { ble.writeICloudSnapshot(force: true) } label: {
                Label("Sync now", systemImage: "arrow.clockwise.icloud")
                  .font(.caption.weight(.semibold))
              }.buttonStyle(.plain).foregroundStyle(Brand.accent).disabled(!ble.iCloudAvailable)
              if ble.lastICloudWrite > 0 {
                Text("Last synced \(Date(timeIntervalSince1970: ble.lastICloudWrite).formatted(date: .omitted, time: .shortened))")
                  .font(.caption2).foregroundStyle(.tertiary)
              }
            }
          }
          // Recover a previously iCloud-exported snapshot back into this account (after an accidental delete/reset).
          Divider().opacity(0.4)
          Button {
            icloudBackups = ble.listICloudBackups()
            if icloudBackups.isEmpty { restoreResult = "No iCloud backups found." }
            else { restoreResult = ""; showRestoreICloudPicker = true }
          } label: {
            Label("Restore from iCloud backup", systemImage: "icloud.and.arrow.down")
              .font(.subheadline.weight(.semibold))
          }.buttonStyle(.plain).foregroundStyle(Brand.accent).disabled(!ble.iCloudAvailable)
          Text("Recovers a previously auto-exported snapshot back into the current account (overwrites this account's data). Use after an accidental delete or reset.")
            .font(.caption2).foregroundStyle(.tertiary)
          if !restoreResult.isEmpty {
            Text(restoreResult).font(.caption2.weight(.semibold)).foregroundStyle(Brand.accent)
          }
          Button(role: .destructive) { showResetStoredHealthConfirm = true } label: {
            Label("Reset stored health state", systemImage: "exclamationmark.triangle")
              .font(.caption.weight(.semibold))
          }.buttonStyle(.plain).foregroundStyle(Brand.low)
          Text("Replaces whoop_state with a fresh empty state and clears restart buffers. AI key, chat history, known straps, app preferences, and current BLE connection are kept.")
            .font(.caption2).foregroundStyle(.tertiary)
          if !chat.messages.isEmpty {
            HStack(spacing: 12) {
              ShareLink(item: chat.exportText) {
                Label("Export chat text", systemImage: "text.bubble")
                  .font(.caption.weight(.semibold))
              }.buttonStyle(.plain).foregroundStyle(Brand.accent)
              Button(role: .destructive) { showClearChatConfirm = true } label: {
                Label("Clear chat history", systemImage: "trash")
                  .font(.caption.weight(.semibold))
              }.buttonStyle(.plain).foregroundStyle(Brand.low)
            }
            Text("Chat export omits image payloads; clearing removes chatlog.json from local Documents.")
              .font(.caption2).foregroundStyle(.tertiary)
          }
          if ble.hasAPIKey {
            Button(role: .destructive) { showClearAPIKeyConfirm = true } label: {
              Label("Clear AI API key", systemImage: "key.slash")
                .font(.caption.weight(.semibold))
            }.buttonStyle(.plain).foregroundStyle(Brand.low)
          }
          if !ble.coachLearnings.isEmpty {
            Button(role: .destructive) { showClearCoachMemoryConfirm = true } label: {
              Label("Clear coach memory", systemImage: "brain.head.profile")
                .font(.caption.weight(.semibold))
            }.buttonStyle(.plain).foregroundStyle(Brand.low)
          }
          if !ble.bodyScans.isEmpty {
            Button(role: .destructive) { showDeleteAllBodyScansConfirm = true } label: {
              Label("Delete all body scans", systemImage: "figure.arms.open")
                .font(.caption.weight(.semibold))
            }.buttonStyle(.plain).foregroundStyle(Brand.low)
            Text("This removes body-composition scan records and any retained scan photos from whoop_state.")
              .font(.caption2).foregroundStyle(.tertiary)
          }
          Button(role: .destructive) { showClearRestartBuffersConfirm = true } label: {
            Label("Clear restart buffers", systemImage: "arrow.clockwise.circle")
              .font(.caption.weight(.semibold))
          }.buttonStyle(.plain).foregroundStyle(Brand.low)
          Text("Removes active_workout.json, dayhrlog.json, liveday.json, and nightbuffer.json. Current on-screen live values may rebuild while the app keeps running.")
            .font(.caption2).foregroundStyle(.tertiary)
        }.frame(maxWidth: .infinity, alignment: .leading).glassCard()
        }     // end admin-only Local data controls
        }.disabled(!ble.dataUnlocked).opacity(ble.dataUnlocked ? 1 : 0.55)   // end gated group (Lab → Local data)
        InsightCard(icon: Sym.bolt, text: "Notifications & Apple Health enable on the next device deploy.")
      }.padding()
    }
    .navigationTitle(L("Settings")).brandCanvas()
    .confirmationDialog("Restore from iCloud backup", isPresented: $showRestoreICloudPicker, titleVisibility: .visible) {
      ForEach(icloudBackups) { b in
        Button("\(b.accountSuffix.prefix(8)) · \(b.sizeBytes / 1024) KB · \(b.modified.formatted(date: .abbreviated, time: .shortened))") {
          restoreResult = ble.restoreFromICloudBackup(filename: b.filename)
            ? "Restored \(b.sizeBytes / 1024) KB into this account."
            : "Restore failed (could not read or decode the snapshot)."
        }
      }
      Button("Cancel", role: .cancel) {}
    } message: {
      Text("Pick a snapshot to restore into the CURRENT account. This overwrites the current account's data. The largest / most recent file is usually your main account.")
    }
    .confirmationDialog("Reset stored health state?", isPresented: $showResetStoredHealthConfirm, titleVisibility: .visible) {
      Button("Reset stored health state", role: .destructive) {
        ble.resetStoredHealthState()
        loadProfile()
      }
      Button("Cancel", role: .cancel) {}
    } message: {
      Text("This clears saved health history, workouts, meals, profile, body scans, coach memo, and restart buffers. It keeps AI key, chat history, known straps, app preferences, and the current BLE connection.")
    }
    .confirmationDialog("Clear chat history?", isPresented: $showClearChatConfirm, titleVisibility: .visible) {
      Button("Clear chat history", role: .destructive) { chat.clear() }
      Button("Cancel", role: .cancel) {}
    } message: {
      Text("This removes chatlog.json from local Documents. Export chat text first if you need a copy.")
    }
    .confirmationDialog("Clear AI API key?", isPresented: $showClearAPIKeyConfirm, titleVisibility: .visible) {
      Button("Clear AI API key", role: .destructive) {
        ble.clearAPIKey()
        apiKey = ""
      }
      Button("Cancel", role: .cancel) {}
    } message: {
      Text("This removes the saved provider key from Keychain. Offline coach still works without it.")
    }
    .confirmationDialog("Clear coach memory?", isPresented: $showClearCoachMemoryConfirm, titleVisibility: .visible) {
      Button("Clear coach memory", role: .destructive) { ble.clearCoachLearnings() }
      Button("Cancel", role: .cancel) {}
    } message: {
      Text("This removes learned preferences stored locally for future coach replies.")
    }
    .confirmationDialog("Delete all body scans?", isPresented: $showDeleteAllBodyScansConfirm, titleVisibility: .visible) {
      Button("Delete all body scans", role: .destructive) { ble.deleteAllBodyScans() }
      Button("Cancel", role: .cancel) {}
    } message: {
      Text("This removes every body-composition scan record and any retained scan photos from local state.")
    }
    .confirmationDialog("Clear restart buffers?", isPresented: $showClearRestartBuffersConfirm, titleVisibility: .visible) {
      Button("Clear restart buffers", role: .destructive) { ble.clearTransientRestartBuffers() }
      Button("Cancel", role: .cancel) {}
    } message: {
      Text("This removes active workout, day HR, live day, and night buffers. The current BLE connection is kept.")
    }
    .confirmationDialog(L("Sync from strap?"), isPresented: $showSyncFromStrapConfirm, titleVisibility: .visible) {
      Button(L("Sync now")) { ble.runBackfill(userInitiated: true) }
      Button(L("Cancel"), role: .cancel) {}
    } message: {
      Text(L("GenieMax will read the recent data your strap saved on its own and write it into your history. This sends a few commands to your own strap. It recovers heart rate, strain, resting HR, temperature and a sleep estimate — full HRV and recovery still need your phone nearby."))
    }
    .confirmationDialog("Re-process last night?", isPresented: $showReprocessLastNightConfirm, titleVisibility: .visible) {
      Button("Re-process last night", role: .destructive) { ble.reprocessLastNight() }
      Button("Cancel", role: .cancel) {}
    } message: {
      Text("This clears today's saved sleep/recovery fields and rebuilds them from local HR history first. If local rebuild fails, it may request strap flash history; BLE lab-write policy still blocks that fallback unless lab mode is enabled.")
    }
    .onReceive(ble.$configRev) { _ in uiRefresh &+= 1 }   // re-render on config changes only (not live ticks)
    .onAppear {
      loadProfile()
      router.settingsScrollToAI = false       // flag consumed; auto-scroll removed (ScrollViewReader caused the bounce-to-top)
    }
  }
}
