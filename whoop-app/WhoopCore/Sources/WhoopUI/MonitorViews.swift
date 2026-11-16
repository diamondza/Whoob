import SwiftUI
import Charts
import WhoopCore

// MARK: - Monitor components

/// Live movement indicator — pulsing dot + posture icon + label (Still / Moving / Active).
public struct MotionIndicator: View {
  let state: String
  @State private var pulse = false
  public init(state: String) { self.state = state }
  var color: Color { state == "active" ? Brand.strain : (state == "moving" ? Brand.accent : Color.gray) }
  var label: String { state == "active" ? "Active" : (state == "moving" ? "Moving" : "Still") }
  var icon: String { state == "active" ? "figure.run" : (state == "moving" ? "figure.walk" : "figure.stand") }
  var animate: Bool { state != "still" }
  public var body: some View {
    HStack(spacing: 10) {
      ZStack {
        // Animation is SCOPED to the halo via .animation(value:) — a global withAnimation(.repeatForever) leaks
        // into unrelated layout when the parent re-renders (the Monitors page updates every second), which made
        // the halo blow up huge outside its bounds (tester UI bug).
        Circle().fill(color.opacity(0.3)).frame(width: 26, height: 26)
          .scaleEffect(pulse && animate ? 1.7 : 1).opacity(pulse && animate ? 0 : 0.6)
          .animation(pulse ? .easeOut(duration: 1.0).repeatForever(autoreverses: false) : .default, value: pulse)
        Circle().fill(color).frame(width: 11, height: 11)
      }
      Image(systemName: icon).font(.headline).foregroundStyle(color)
      Text(L(label)).font(.subheadline.weight(.semibold))
    }
    .onAppear { pulse = animate }
    .onChange(of: animate) { on in pulse = on }
  }
}

/// Small "live" indicator dot — a steady core with a slow expanding halo when active (e.g. background screening on).
public struct PulseDot: View {
  let color: Color
  let active: Bool
  @State private var pulse = false
  public init(color: Color, active: Bool) { self.color = color; self.active = active }
  public var body: some View {
    ZStack {
      // Scoped .animation(value:) — see MotionIndicator: a global withAnimation(.repeatForever) leaked into
      // parent re-renders and blew the halo up outside its bounds.
      Circle().fill(color.opacity(0.35)).frame(width: 9, height: 9)
        .scaleEffect(pulse && active ? 2.2 : 1).opacity(pulse && active ? 0 : 0.6)
        .animation(pulse ? .easeOut(duration: 1.4).repeatForever(autoreverses: false) : .default, value: pulse)
      Circle().fill(color).frame(width: 7, height: 7)
    }
    .onAppear { pulse = active }
    .onChange(of: active) { on in pulse = on }
  }
}

/// 4-zone gauge with a live marker (Stress 0–3: Calm / Balanced / Elevated / High).
public struct ZoneGauge: View {
  let value: Double
  let zones: [(String, Color)]
  public init(value: Double,
              zones: [(String, Color)] = [("Calm", Brand.high), ("Balanced", Brand.accent), ("Elevated", Brand.mid), ("High", Brand.low)]) {
    self.value = value; self.zones = zones
  }
  public var body: some View {
    VStack(spacing: 6) {
      GeometryReader { geo in
        let w = geo.size.width
        ZStack(alignment: .topLeading) {
          HStack(spacing: 2) { ForEach(zones.indices, id: \.self) { i in
            RoundedRectangle(cornerRadius: 3).fill(zones[i].1.opacity(0.55)) } }
          Capsule().fill(.white).frame(width: 3, height: 26)
            .offset(x: CGFloat(min(max(value, 0), 3) / 3) * w - 1.5, y: -3)
        }
      }.frame(height: 20)
      HStack { ForEach(zones.indices, id: \.self) { i in
        Text(L(zones[i].0)).font(.system(size: 9)).foregroundStyle(.secondary).frame(maxWidth: .infinity) } }
    }
  }
}

/// Battery gauge (Energy / Body-Battery 0–100), filled + colored by reserve band.
public struct BatteryGauge: View {
  let value: Double
  public init(value: Double) { self.value = value }
  var color: Color { [Brand.low, Brand.mid, Brand.accent, Brand.high][Monitors.energyBand(value)] }
  public var body: some View {
    HStack(spacing: 4) {
      GeometryReader { geo in
        ZStack(alignment: .leading) {
          RoundedRectangle(cornerRadius: 6).strokeBorder(Brand.hairline, lineWidth: 1.5)
          RoundedRectangle(cornerRadius: 4).fill(color)
            .padding(3).frame(width: max(6, (geo.size.width - 3) * CGFloat(min(max(value, 0), 100) / 100)))
        }
      }.frame(height: 26)
      RoundedRectangle(cornerRadius: 2).fill(Brand.hairline).frame(width: 4, height: 11)
    }
  }
}

// MARK: - Monitors hub (new tab)
struct MonitorsView: View {
  @ObservedObject var ble: WhoopBLE
  @ObservedObject private var loc = Loc.shared
  var body: some View {
    let l = ble.live
    ScrollView {
      VStack(spacing: 16) {
        // Live status strip — motion + steps + connection (unique to Monitor)
        HStack(spacing: 10) {
          MotionIndicator(state: l.motion)
          Spacer()
          Label("\(ble.todaySteps)", systemImage: Sym.steps).font(.caption).foregroundStyle(.secondary)
          StatusPill(ble.status)
        }.frame(maxWidth: .infinity).glassCard(18)

        // Live monitors — Stress + Energy (continuous, motion-aware; not on any other page)
        HStack(spacing: 12) {
          NavigationLink { StressMonitorView(ble: ble) } label: {
            liveCard(Sym.stress, "Stress", L(l.stressLabel), l.stressLevel / 3, Brand.mid, "motion-aware")
          }.buttonStyle(.plain)
          NavigationLink { EnergyMonitorView(ble: ble) } label: {
            liveCard("bolt.batteryblock.fill", "Energy", "\(Int(l.energy))%", l.energy / 100, Brand.high, "Body battery")
          }.buttonStyle(.plain)
        }

        // Fitness age — derived flagship
        fitnessAgeCard()

        // Derived synthesis cards — isolated behind an Equatable snapshot so they re-render ONLY when a derived
        // value changes, not on every per-packet `live.hr` tick (the cause of the flicker / blank-flash).
        DerivedInsightsSection(ble: ble, snap: DerivedSnapshot(
          sd1: l.sd1, sd2: l.sd2, vo2: l.vo2max, ctl: l.ctl, atl: l.atl, tsb: l.tsb, acwr: l.acwr,
          metaAge: ble.latestBodyScan?.metabolicAge, bmr: ble.latestBodyScan?.bmr,
          smm: ble.latestBodyScan?.smmKg, bodyFat: ble.latestBodyScan?.bodyFatPct,
          chrono: ble.profile.ageD, male: ble.profile.male,
          vo2Locked: ble.isLocked(.vo2max), vo2LockRemain: ble.lockRemaining(.vo2max),
          lang: loc.lang.rawValue)).equatable()
      }.padding()
    }.navigationTitle(L("Monitor"))
    .refreshable { ble.refreshLoadNow() }                        // pull-to-refresh
    .onAppear { ble.refreshLoadNow() }                           // auto-refresh when the tab appears
  }

  // Compact LIVE monitor (Stress / Energy): label + value + thin progress + caption
  func liveCard(_ icon: String, _ title: String, _ value: String, _ frac: Double, _ tint: Color, _ sub: String) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      Label(L(title), systemImage: icon).font(.caption).foregroundStyle(.secondary)
      Text(value).font(.system(.body, design: .rounded).weight(.semibold))
      GeometryReader { geo in
        ZStack(alignment: .leading) {
          Capsule().fill(Brand.hairline).frame(height: 7)
          Capsule().fill(tint).frame(width: max(4, geo.size.width * min(1, max(0, frac))), height: 7)
        }
      }.frame(height: 7)
      Text(L(sub)).font(.caption2).foregroundStyle(.tertiary)
    }.frame(maxWidth: .infinity, alignment: .leading).glassCard(18, padding: 12)
  }

  @ViewBuilder func fitnessAgeCard() -> some View {
    let chrono = Int(ble.profile.ageD.rounded())
    NavigationLink { FitnessAgeDetailView(ble: ble) } label: {
      VStack(alignment: .leading, spacing: 10) {
        HStack {
          Label(L("Cardio Age"), systemImage: "heart.fill").font(.caption).foregroundStyle(.secondary)
          Spacer()
          Text(L("Heart & lung fitness")).font(.caption2).foregroundStyle(.tertiary)
        }
        if let fa = ble.fitnessAge {
          let f = Int(fa.rounded()); let d = chrono - f
          HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text("\(f)").font(.system(size: 42, weight: .bold, design: .rounded)).foregroundStyle(d >= 0 ? Brand.high : Brand.low)
            Text(L("years")).foregroundStyle(.secondary)
            Spacer()
            Text(d == 0 ? L("same as your age") : String(format: d > 0 ? L("%d yr younger") : L("%d yr older"), abs(d)))
              .font(.caption).foregroundStyle(d >= 0 ? Brand.high : Brand.low)
          }
          HStack(spacing: 10) {
            ageChip("Your age", "\(chrono)", .secondary)
            ageChip("Fitness", "\(f)", d >= 0 ? Brand.high : Brand.low)
          }
          Text(L(ble.fitnessAgeUsesScan ? "From VO₂max + resting HR + InBody body fat & muscle"
                                         : "From VO₂max-for-age + resting HR + body fat"))
            .font(.caption2).foregroundStyle(.tertiary)
        } else {
          Text("--").font(.system(size: 42, weight: .bold, design: .rounded)).foregroundStyle(.secondary)
          Text(L("Log a workout to estimate VO₂max and your fitness age.")).font(.caption2).foregroundStyle(.tertiary)
        }
      }.frame(maxWidth: .infinity, alignment: .leading).glassCard()
    }.buttonStyle(.plain)
  }

  func ageChip(_ label: String, _ value: String, _ tint: Color) -> some View {
    VStack(alignment: .leading, spacing: 2) {
      Text(L(label)).font(.caption2).foregroundStyle(.tertiary)
      Text(value).font(.system(.callout, design: .rounded).weight(.semibold)).foregroundStyle(tint)
    }.frame(maxWidth: .infinity, alignment: .leading).padding(8)
      .background(Brand.hairline, in: RoundedRectangle(cornerRadius: 8))
  }

}

// MARK: - Derived synthesis cards, isolated behind an Equatable snapshot
// MonitorsView observes the whole `ble`, which republishes on every per-packet `live.hr` update. These cards
// (Poincaré / VO₂ bullet / PMC / metabolic dial) only depend on slow-moving derived values, so re-rendering them
// every packet redrew their charts/GeometryReaders = the flicker. Keying the section on a value `snap` makes
// SwiftUI skip the whole subtree when nothing derived changed; `cachedSD` keeps the last good SD1/SD2 so a transient
// RR dropout (live.sd1 → nil) never blanks the autonomic card.
struct DerivedSnapshot: Equatable {
  var sd1: Double?, sd2: Double?
  var vo2: Double?, ctl: Double?, atl: Double?, tsb: Double?, acwr: Double?
  var metaAge: Double?, bmr: Double?, smm: Double?, bodyFat: Double?
  var chrono: Double, male: Bool
  var vo2Locked: Bool, vo2LockRemain: Int
  var lang: String                  // so a runtime language switch invalidates the Equatable skip and re-translates
}

struct DerivedInsightsSection: View, Equatable {
  let ble: WhoopBLE                 // plain ref (not observed) — used only for navigation + reading current values
  let snap: DerivedSnapshot
  struct SD: Equatable { let sd1: Double, sd2: Double }
  @State private var cachedSD: SD? = nil
  static func == (a: DerivedInsightsSection, b: DerivedInsightsSection) -> Bool { a.snap == b.snap }

  var body: some View {
    let liveSD: SD? = { if let a = snap.sd1, let b = snap.sd2, b > 0 { return SD(sd1: a, sd2: b) }; return nil }()
    let sd = liveSD ?? cachedSD
    VStack(spacing: 16) {
      SectionHeader(Sym.trends, "Derived insights")
      autonomicCard(sd)
      if ble.isAdmin { rhythmCheckCard() }   // 1.4.1: rhythm/AFib hidden from public + reviewer; admin-only
      vo2WideCard()
      trainingStatusCard()
      metabolicCard()
    }
    .onAppear { if let s = liveSD { cachedSD = s } }
    .onChange(of: snap.sd1) { _ in if let a = snap.sd1, let b = snap.sd2, b > 0 { cachedSD = SD(sd1: a, sd2: b) } }
  }

  @ViewBuilder func autonomicCard(_ sd: SD?) -> some View {
    NavigationLink { MetricDetailView(ble: ble, metric: .hrv) } label: {
      VStack(alignment: .leading, spacing: 8) {
        HStack {
          Label(L("Autonomic balance"), systemImage: Sym.hrv).font(.caption).foregroundStyle(.secondary)
          Spacer()
          if let sd = sd {
            let r = sd.sd1 / sd.sd2
            Text(L(r >= 0.5 ? "Rest-leaning" : (r >= 0.3 ? "Balanced" : "Stress-leaning"))).font(.caption).foregroundStyle(.secondary)
          }
        }
        if let sd = sd {
          HStack(spacing: 14) {
            PoincareView(sd1: sd.sd1, sd2: sd.sd2).frame(width: 104, height: 104)
            VStack(alignment: .leading, spacing: 6) {
              statLine("SD1 (rest)", String(format: "%.0f ms", sd.sd1))
              statLine("SD2 (stress)", String(format: "%.0f ms", sd.sd2))
              statLine("SD1/SD2", String(format: "%.2f", sd.sd1 / sd.sd2))
              Text(L("round = recovery")).font(.caption2).foregroundStyle(.tertiary)
            }
            Spacer()
          }
        } else {
          Text(L("needs RR data — wear the strap at rest")).font(.caption2).foregroundStyle(.tertiary)
        }
      }.frame(maxWidth: .infinity, alignment: .leading).glassCard()
    }.buttonStyle(.plain)
  }
  func statLine(_ label: String, _ value: String) -> some View {
    HStack(spacing: 5) { Text(L(label)).font(.caption2).foregroundStyle(.secondary); Spacer(minLength: 4); Text(value).font(.caption.weight(.semibold)) }.frame(width: 132)
  }
  @ViewBuilder func rhythmCheckCard() -> some View {
    VStack(alignment: .leading, spacing: 12) {
      // ── header: title + live screening pill (tap to toggle background screening on/off) ──
      HStack {
        Label(L("Heart rhythm"), systemImage: "waveform.path.ecg").font(.subheadline.weight(.semibold))
        Spacer()
        Button { ble.setAFScreenOptIn(!ble.afScreenOptIn) } label: {
          HStack(spacing: 5) {
            if ble.rhythmCapturing {
              ProgressView().controlSize(.mini)
            } else {
              PulseDot(color: ble.afScreenOptIn ? Brand.high : Color.gray, active: ble.afScreenOptIn)
            }
            Text(ble.rhythmCapturing ? String(format: L("Checking %d/60"), ble.rhythmBeats)
                                     : (ble.afScreenOptIn ? L("Screening on") : L("Screening off")))
              .font(.caption2.weight(.semibold))
              .foregroundStyle(ble.afScreenOptIn ? Brand.high : Color.secondary)
          }
          .padding(.vertical, 4).padding(.horizontal, 8)
          .background((ble.afScreenOptIn ? Brand.high : Color.gray).opacity(0.14), in: Capsule())
        }.buttonStyle(.plain)
      }

      // ── status hero (tap → full detail) ──
      NavigationLink { RhythmCheckView(ble: ble) } label: {
        HStack(spacing: 12) {
          ZStack {
            Circle().fill(heroColor.opacity(0.16)).frame(width: 50, height: 50)
            Image(systemName: heroIcon).font(.title2).foregroundStyle(heroColor)
          }
          VStack(alignment: .leading, spacing: 2) {
            Text(L(heroTitle)).font(.title3.weight(.bold)).foregroundStyle(heroColor)
            Text(L(heroSubtitle)).font(.caption).foregroundStyle(.secondary).lineLimit(2)
          }
          Spacer(minLength: 0)
          Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
        }
      }.buttonStyle(.plain)

      // ── mini history timeline (recent checks: on-demand + background) ──
      if !ble.rhythmLog.isEmpty {
        VStack(alignment: .leading, spacing: 4) {
          RhythmTimeline(entries: ble.rhythmLog)
          if let o = ble.afOutcome, let last = o.lastCheck {
            Text(String(format: L("%d recent checks · last %@"), min(16, ble.rhythmLog.count), monRelTime(last)))
              .font(.caption2).foregroundStyle(.tertiary)
          }
        }
      }

      // ── front actions: run a check right now without opening the card ──
      HStack(spacing: 10) {
        NavigationLink { RhythmCheckView(ble: ble) } label: {
          Label(ble.rhythmCapturing ? L("Checking…") : L("Check now"), systemImage: "waveform.badge.magnifyingglass")
            .font(.caption.weight(.semibold)).frame(maxWidth: .infinity).padding(.vertical, 9)
            .background(Brand.accent.opacity(ble.live.hr == nil ? 0.06 : 0.16), in: Capsule())
            .foregroundStyle(ble.live.hr == nil ? Color.secondary : Brand.accent)
        }.buttonStyle(.plain)
         .simultaneousGesture(TapGesture().onEnded { if ble.live.hr != nil, !ble.rhythmCapturing { ble.startRhythmCheck() } })
        NavigationLink { RhythmCheckView(ble: ble) } label: {
          Label(L("History"), systemImage: "list.bullet")
            .font(.caption.weight(.semibold)).frame(maxWidth: .infinity).padding(.vertical, 9)
            .background(Color.gray.opacity(0.12), in: Capsule()).foregroundStyle(.secondary)
        }.buttonStyle(.plain)
      }

      Text(L("Wellness, not a medical diagnosis")).font(.caption2).foregroundStyle(.tertiary)
    }.frame(maxWidth: .infinity, alignment: .leading).glassCard()
  }

  // Hero reflects (in priority) a live capture → background-screening status → last on-demand reading → empty.
  private var heroColor: Color {
    if ble.rhythmCapturing { return Brand.accent }
    if ble.afScreenOptIn, let o = ble.afOutcome { return afStatusColor(o.status) }
    if let r = ble.rhythm, [.regular, .variable, .irregular].contains(r.category) { return rhythmCatColor(r.category) }
    return Color.secondary
  }
  private var heroIcon: String {
    if ble.rhythmCapturing { return "waveform.path.ecg" }
    if ble.afScreenOptIn, let o = ble.afOutcome { return afStatusIcon(o.status) }
    if ble.rhythm != nil { return "waveform.path.ecg" }
    return "waveform.path.ecg"
  }
  private var heroTitle: String {
    if ble.rhythmCapturing { return "Reading your rhythm…" }
    if ble.afScreenOptIn, let o = ble.afOutcome {
      switch o.status { case .clear: return "Looking clear"; case .monitoring: return "Monitoring"; case .flagged: return "Irregular rhythm flagged" }
    }
    if let r = ble.rhythm, [.regular, .variable, .irregular].contains(r.category) { return rhythmCatLabel(r.category) }
    return "No readings yet"
  }
  private var heroSubtitle: String {
    if ble.rhythmCapturing { return "Stay still for about a minute" }
    if ble.afScreenOptIn, let o = ble.afOutcome {
      if o.status != .clear { return "\(o.recentIrregularCount) of \(min(6, o.validChecksInWindow)) recent checks irregular" }
      return "Checking automatically while you're still"
    }
    if let r = ble.rhythm, [.regular, .variable, .irregular].contains(r.category) { return "\(r.meanHR) bpm · on-demand reading" }
    return "Tap Check now, or turn on background screening"
  }
  private func monRelTime(_ d: Date) -> String {
    let s = Int(Date().timeIntervalSince(d))
    if s < 120 { return L("just now") }
    if s < 3600 { return String(format: L("%dm ago"), s / 60) }
    if s < 86400 { return String(format: L("%dh ago"), s / 3600) }
    return String(format: L("%dd ago"), s / 86400)
  }
  func rhythmCatLabel(_ c: RhythmResult.Category) -> String {
    switch c { case .regular: return "Regular"; case .variable: return "Some variability"; case .irregular: return "Irregular"; case .noisy: return "Noisy reading"; case .insufficient: return "Inconclusive" }
  }
  func rhythmCatColor(_ c: RhythmResult.Category) -> Color {
    switch c { case .regular: return Brand.high; case .variable: return Brand.mid; case .irregular: return Brand.low; case .noisy: return Brand.mid; case .insufficient: return Color.secondary }
  }
  func afStatusLabel(_ s: AFStatus) -> String {
    switch s { case .clear: return "Screening: clear"; case .monitoring: return "Screening: monitoring"; case .flagged: return "Irregular rhythm flagged" }
  }
  func afStatusColor(_ s: AFStatus) -> Color {
    switch s { case .clear: return Brand.high; case .monitoring: return Brand.mid; case .flagged: return Brand.low }
  }
  func afStatusIcon(_ s: AFStatus) -> String {
    switch s { case .clear: return "checkmark.circle.fill"; case .monitoring: return "waveform.path.ecg"; case .flagged: return "exclamationmark.triangle.fill" }
  }
  @ViewBuilder func metabolicCard() -> some View {
    NavigationLink { BodyCompositionView(ble: ble) } label: {
      VStack(alignment: .leading, spacing: 10) {
        HStack {
          Label(L("Metabolic age"), systemImage: "flame.fill").font(.caption).foregroundStyle(.secondary)
          Spacer()
          Text(L("Body composition")).font(.caption2).foregroundStyle(.tertiary)
        }
        if let scan = ble.latestBodyScan, let m = scan.metabolicAge {
          let chrono = ble.profile.ageD
          let d = Int(chrono.rounded()) - Int(m.rounded())
          HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text("\(Int(m.rounded()))").font(.system(size: 42, weight: .bold, design: .rounded)).foregroundStyle(d >= 0 ? Brand.high : Brand.low)
            Text(L("years")).foregroundStyle(.secondary)
            Spacer()
            Text(d == 0 ? L("same as your age") : String(format: d > 0 ? L("%d yr younger") : L("%d yr older"), abs(d)))
              .font(.caption).foregroundStyle(d >= 0 ? Brand.high : Brand.low)
          }
          MetaAgeDial(metaAge: m, actualAge: chrono)
          HStack {
            Text(L("younger")).font(.caption2).foregroundStyle(Brand.high)
            Spacer()
            Text(String(format: L("your age %d"), Int(chrono.rounded()))).font(.caption2).foregroundStyle(.secondary)
            Spacer()
            Text(L("older")).font(.caption2).foregroundStyle(Brand.low)
          }
          if scan.bmr != nil || scan.smmKg != nil || scan.bodyFatPct != nil {
            Divider().overlay(Color.white.opacity(0.08))
            HStack(spacing: 10) {                                  // the composition drivers behind metabolic age
              if let bmr = scan.bmr { metaDriver("BMR", String(format: "%.0f", bmr)) }
              if let smm = scan.smmKg { metaDriver("Muscle", String(format: "%.1f kg", smm)) }
              if let bf = scan.bodyFatPct { metaDriver("Body fat", String(format: "%.0f%%", bf)) }
            }
          }
        } else {
          Text("--").font(.system(size: 42, weight: .bold, design: .rounded)).foregroundStyle(.secondary)
          Text(L("Add an InBody scan to see your metabolic age.")).font(.caption2).foregroundStyle(.tertiary)
        }
      }.frame(maxWidth: .infinity, alignment: .leading).glassCard()
    }.buttonStyle(.plain)
  }
  func metaDriver(_ label: String, _ value: String) -> some View {
    VStack(spacing: 2) {
      Text(value).font(.system(.callout, design: .rounded).weight(.semibold))
      Text(L(label)).font(.caption2).foregroundStyle(.tertiary)
    }.frame(maxWidth: .infinity)
  }

  @ViewBuilder func vo2WideCard() -> some View {
    let v = ble.live.vo2max
    let g = HealthRef.vo2Good(age: ble.profile.ageD, male: ble.profile.male)
    NavigationLink { MetricDetailView(ble: ble, metric: .vo2) } label: {
      VStack(alignment: .leading, spacing: 8) {
        HStack {
          Label(L("VO₂max"), systemImage: Sym.vo2).font(.caption).foregroundStyle(.secondary)
          Spacer()
          if let v = v {
            Text(String(format: "%.0f", v)).font(.system(.body, design: .rounded).weight(.bold))
            Text(L(HealthRef.vo2Label(v, age: ble.profile.ageD, male: ble.profile.male))).font(.caption).foregroundStyle(Brand.high)
          } else { Text(lockedSub(.vo2max, "log a workout")).font(.caption).foregroundStyle(.tertiary) }
        }
        if let v = v {
          BulletChart(value: v, lo: 20, hi: 70, bands: [
            (20, 0.8 * g, Brand.low), (0.8 * g, g, Brand.mid), (g, 1.15 * g, Brand.high),
            (1.15 * g, 1.3 * g, Brand.high), (1.3 * g, 70, Brand.high)])
        }
      }.frame(maxWidth: .infinity, alignment: .leading).glassCard()
    }.buttonStyle(.plain)
  }

  // value-or-warm-up sub: shows "in N nights/activities" while the metric is still locked
  func lockedSub(_ m: ReadyMetric, _ normal: String) -> String {
    ble.isLocked(m) ? String(format: L("in %d %@"), ble.lockRemaining(m), L(m.unit.rawValue)) : L(normal)
  }

  @ViewBuilder func trainingStatusCard() -> some View {
    let l = ble.live
    let status: String = {
      guard let t = l.tsb else { return "—" }
      if t > 8 { return "Fresh" }
      if t < -12 { return "Overreaching" }
      return "Productive"
    }()
    let model = Scores.performanceModel(dailyLoads: ble.historyDays.series(\.dayStrain))
    let ctlS = l.ctl.map { String(format: "%.0f", $0) } ?? "--"
    let atlS = l.atl.map { String(format: "%.0f", $0) } ?? "--"
    let tsbS = l.tsb.map { String(format: "%+.0f", $0) } ?? "--"
    let acwrS = l.acwr.map { String(format: "%.1f", $0) } ?? "--"
    let formLine = "Form " + tsbS + " · ACWR " + acwrS
    NavigationLink { MetricDetailView(ble: ble, metric: .tsb) } label: {
      VStack(alignment: .leading, spacing: 10) {
        HStack { Label(L("Training load"), systemImage: Sym.strainIcon).font(.subheadline.weight(.semibold))
          Spacer(); Text(L(status)).font(.caption).foregroundStyle(.secondary) }
        if model.count > 1 {
          LoadTrendChart(ctl: model.map(\.ctl), atl: model.map(\.atl))
          HStack(spacing: 12) {
            legendDot(Brand.high, "Fitness " + ctlS)
            legendDot(Brand.mid, "Fatigue " + atlS)
            Spacer()
            Text(formLine).font(.caption2).foregroundStyle(.tertiary)
          }
        } else {
          HStack {
            statCol("Fitness", l.ctl.map { String(format: "%.0f", $0) } ?? "--")
            statCol("Fatigue", l.atl.map { String(format: "%.0f", $0) } ?? "--")
            statCol("Form", l.tsb.map { String(format: "%+.0f", $0) } ?? "--")
            statCol("ACWR", l.acwr.map { String(format: "%.1f", $0) } ?? "--")
          }
        }
      }.frame(maxWidth: .infinity, alignment: .leading).glassCard()
    }.buttonStyle(.plain)
  }
  func statCol(_ label: String, _ value: String) -> some View {
    VStack(spacing: 2) {
      Text(value).font(.system(.body, design: .rounded).weight(.semibold))
      Text(L(label)).font(.caption2).foregroundStyle(.tertiary)
    }.frame(maxWidth: .infinity)
  }
  func legendDot(_ c: Color, _ text: String) -> some View {
    HStack(spacing: 4) { Circle().fill(c).frame(width: 6, height: 6); Text(text).font(.caption2).foregroundStyle(.secondary) }
  }
}

// MARK: - Stress Monitor detail
struct StressMonitorView: View {
  @ObservedObject var ble: WhoopBLE
  @ObservedObject private var loc = Loc.shared
  var body: some View {
    let l = ble.live
    ScrollView {
      VStack(spacing: 16) {
        VStack(spacing: 8) {
          Text(L(l.stressLabel)).font(.system(size: 34, weight: .bold, design: .rounded))
          ZoneGauge(value: l.stressLevel)
          MotionIndicator(state: l.motion)
        }.frame(maxWidth: .infinity).glassCard()
        .overlay(alignment: .topTrailing) { InfoButton(key: "stress").padding(14) }
        SummaryCardView(ble: ble, key: "stress")
        if let s1 = l.sd1, let s2 = l.sd2, s2 > 0 {              // Tier 3: Kubios-style autonomic balance
          let ab = Physiology.autonomicBalance(sd1: s1, sd2: s2)
          VStack(alignment: .leading, spacing: 4) {
            SectionHeader(Sym.hrv, "Autonomic balance")
            HStack { Text(L(ab.label)).font(.callout.weight(.semibold))
              Spacer(); Text(String(format: "SD1/SD2 %.2f", ab.ratio)).font(.caption).foregroundStyle(.secondary) }
            Text(L("Parasympathetic (SD1) vs sympathetic (SD2) tone — higher = more rest/recovery (Kubios-style)."))
              .font(.caption2).foregroundStyle(.secondary)
          }.frame(maxWidth: .infinity, alignment: .leading).glassCard()
        }
        GuideCard(key: "stress")
        if ble.stressSeries.count > 1 {
          ChartCoachCard(icon: Sym.stress, title: "Today", prompt: L("What's driving my stress today, and how can I bring it down?")) {
            DetailTrendChart(title: "Stress level (0–3)", points: ble.stressSeries, tint: Brand.mid)
          }
          ChartReadingView(series: ble.stressSeries, higherBetter: false)
        } else {
          EmptyHint(icon: "wave.3.right", text: "Streams live while you wear the strap — connect to see today's trend.")
        }
      }.padding()
    }.navigationTitle(L("Stress")).brandCanvas()
  }
}

// MARK: - Energy Monitor detail
struct EnergyMonitorView: View {
  @ObservedObject var ble: WhoopBLE
  @ObservedObject private var loc = Loc.shared
  var body: some View {
    let l = ble.live
    ScrollView {
      VStack(spacing: 16) {
        VStack(spacing: 10) {
          Text("\(Int(l.energy))%").font(.system(size: 44, weight: .bold, design: .rounded))
          BatteryGauge(value: l.energy).frame(height: 30)
        }.frame(maxWidth: .infinity).glassCard()
        .overlay(alignment: .topTrailing) { InfoButton(key: "energy").padding(14) }
        SummaryCardView(ble: ble, key: "energy")
        GuideCard(key: "energy")
        if ble.energySeries.count > 1 {
          ChartCoachCard(icon: "bolt.batteryblock.fill", title: "Today", prompt: L("How's my energy today — when should I push and when should I rest?")) {
            DetailTrendChart(title: "Energy (0–100)", points: ble.energySeries, tint: Brand.high)
          }
          ChartReadingView(series: ble.energySeries, higherBetter: true)
        } else {
          EmptyHint(icon: "wave.3.right", text: "Streams live while you wear the strap — connect to see today's trend.")
        }
      }.padding()
    }.navigationTitle(L("Energy")).brandCanvas()
  }
}

// MARK: - Cardio Age (Fitness Age) detail — shows the calc inputs + how to get younger; distinct from Metabolic Age
struct FitnessAgeDetailView: View {
  @ObservedObject var ble: WhoopBLE
  @ObservedObject private var loc = Loc.shared
  var body: some View {
    ScrollView {
      VStack(spacing: 16) {
        if let info = ble.fitnessAgeInfo {
          heroCard(info)
          breakdownCard(info)
          tipsCard(info)
        } else {
          EmptyHint(icon: "heart.slash", text: "Log a workout to estimate VO₂max and your cardio age.")
        }
        explainerCard()
      }.padding()
    }.navigationTitle(L("Cardio Age")).brandCanvas()
  }

  @ViewBuilder func heroCard(_ info: Physiology.FitnessAgeBreakdown) -> some View {
    let fa = Int(info.fitnessAge.rounded()); let chrono = Int(info.chronoAge.rounded()); let d = chrono - fa
    let phrase = d == 0 ? L("right at your age")
      : String(format: d > 0 ? L("%d years younger than you") : L("%d years older than you"), abs(d))
    VStack(spacing: 8) {
      Text(L("Cardio Age")).font(.caption).foregroundStyle(.secondary)
      Text("\(fa)").font(.system(size: 60, weight: .bold, design: .rounded)).foregroundStyle(d >= 0 ? Brand.high : Brand.low)
      Text(L("years")).font(.caption).foregroundStyle(.secondary)
      Text(phrase).font(.subheadline.weight(.semibold)).foregroundStyle(d >= 0 ? Brand.high : Brand.low)
      HStack(spacing: 10) {
        chip("Your age", "\(chrono)", .secondary)
        chip("Cardio Age", "\(fa)", d >= 0 ? Brand.high : Brand.low)
      }
    }.frame(maxWidth: .infinity).glassCard()
  }

  @ViewBuilder func breakdownCard(_ info: Physiology.FitnessAgeBreakdown) -> some View {
    let base = Int(info.vo2BaselineAge.rounded())
    VStack(alignment: .leading, spacing: 12) {
      SectionHeader(Sym.trends, "What goes into it")
      VStack(alignment: .leading, spacing: 2) {
        Text(L("Cardio fitness (VO₂max)")).font(.caption.weight(.semibold))
        Text(String(format: L("VO₂max %.0f → %d yr on its own"), info.vo2, base)).font(.caption2).foregroundStyle(.secondary)
      }
      ForEach(info.terms, id: \.key) { contribRow($0) }
      Text(L("VO₂max sets the baseline; the rest nudge it up or down.")).font(.caption2).foregroundStyle(.tertiary)
    }.frame(maxWidth: .infinity, alignment: .leading).glassCard()
  }

  // one input's contribution — value + a center-zero diverging bar (left/green = younger, right/red = older)
  func contribRow(_ t: Physiology.FitnessAgeTerm) -> some View {
    let younger = t.deltaYears < 0
    let mag = min(abs(t.deltaYears), 6) / 6
    return VStack(alignment: .leading, spacing: 4) {
      HStack(spacing: 6) {
        Text(L(termLabel(t.key))).font(.caption)
        if t.measured {
          Text(L("measured")).font(.system(size: 8)).padding(.horizontal, 4).padding(.vertical, 1)
            .background(Brand.high.opacity(0.2), in: Capsule()).foregroundStyle(Brand.high)
        }
        Spacer()
        Text(termValue(t)).font(.caption2).foregroundStyle(.secondary)
        Text(String(format: L("%+.1f yr"), t.deltaYears)).font(.caption.weight(.semibold))
          .foregroundStyle(younger ? Brand.high : Brand.low).frame(width: 54, alignment: .trailing)
      }
      GeometryReader { geo in
        let w = geo.size.width; let half = w / 2
        ZStack(alignment: .leading) {
          Capsule().fill(Brand.hairline).frame(height: 6)
          Rectangle().fill(Color.secondary.opacity(0.4)).frame(width: 1, height: 11).offset(x: half)
          Capsule().fill(younger ? Brand.high : Brand.low).frame(width: max(3, half * mag), height: 6)
            .offset(x: younger ? half - half * mag : half)
        }
      }.frame(height: 11)
    }
  }

  @ViewBuilder func tipsCard(_ info: Physiology.FitnessAgeBreakdown) -> some View {
    VStack(alignment: .leading, spacing: 10) {
      SectionHeader("lightbulb.fill", "How to lower it")
      ForEach(Array(recommendations(info).enumerated()), id: \.offset) { _, t in
        HStack(alignment: .top, spacing: 8) {
          Image(systemName: "arrow.down.right.circle.fill").font(.caption).foregroundStyle(Brand.accent)
          Text(L(t)).font(.caption).foregroundStyle(.secondary)
        }
      }
    }.frame(maxWidth: .infinity, alignment: .leading).glassCard()
  }

  @ViewBuilder func explainerCard() -> some View {
    VStack(alignment: .leading, spacing: 8) {
      SectionHeader("questionmark.circle", "Cardio Age vs Metabolic Age")
      Text(L("Cardio Age comes from your VO₂max — how fit your heart and lungs are, the strongest longevity signal. It updates as you train.")).font(.caption2).foregroundStyle(.secondary)
      Text(L("Metabolic Age comes from an InBody scan — your body composition and metabolism. Different lenses, so they can disagree.")).font(.caption2).foregroundStyle(.secondary)
      NavigationLink { BodyCompositionView(ble: ble) } label: {
        HStack(spacing: 4) { Text(L("See Metabolic Age")).font(.caption.weight(.semibold)); Image(systemName: "chevron.right").font(.caption2) }
          .foregroundStyle(Brand.accent)
      }
    }.frame(maxWidth: .infinity, alignment: .leading).glassCard()
  }

  // MARK: helpers
  func chip(_ label: String, _ value: String, _ tint: Color) -> some View {
    VStack(alignment: .leading, spacing: 2) {
      Text(L(label)).font(.caption2).foregroundStyle(.tertiary)
      Text(value).font(.system(.title3, design: .rounded).weight(.semibold)).foregroundStyle(tint)
    }.frame(maxWidth: .infinity, alignment: .leading).padding(10)
      .background(Brand.hairline, in: RoundedRectangle(cornerRadius: 10))
  }
  func termLabel(_ k: String) -> String { k == "rhr" ? "Resting HR" : (k == "fat" ? "Body fat" : "Muscle (SMI)") }
  func termValue(_ t: Physiology.FitnessAgeTerm) -> String {
    switch t.key {
    case "rhr": return String(format: "%.0f bpm", t.inputValue)
    case "fat": return String(format: "%.0f%%", t.inputValue)
    default:    return String(format: "%.1f kg/m²", t.inputValue)
    }
  }
  func recommendations(_ info: Physiology.FitnessAgeBreakdown) -> [String] {
    var tips: [String] = []
    if info.vo2BaselineAge > info.chronoAge + 1 {
      tips.append("Raise VO₂max: 1–2 interval sessions (Z4–5) plus an easy Zone-2 base each week — the biggest lever.")
    }
    for t in info.terms.sorted(by: { $0.deltaYears > $1.deltaYears }) where t.deltaYears > 0.8 {
      switch t.key {
      case "fat":    tips.append("Trim body fat toward the healthy range — each few % off takes about a year off.")
      case "muscle": tips.append("Build muscle with 2× resistance training a week — more muscle-for-height reads younger.")
      case "rhr":    tips.append("Lower resting HR with an aerobic base, hydration and consistent sleep.")
      default: break
      }
    }
    if tips.isEmpty { tips.append("Your cardio fitness is ahead of your age — keep your training to hold it.") }
    return Array(tips.prefix(3))
  }
}
