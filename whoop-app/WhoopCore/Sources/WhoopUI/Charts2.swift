import SwiftUI
import Charts
import WhoopCore

/// U2 — rich Metric-Detail trend: raw line + EWMA control band + fast/slow EWMA crossover + CUSUM alarm marks.
public struct DetailTrendChart: View {
  let title: String; let points: [Double]
  var tint: Color = Brand.accent
  var control = false, crossover = false, cusum = false
  var baseline: Double? = nil                  // optional dashed reference line (e.g. SpO₂ relative baseline = 100)
  var yDomain: ClosedRange<Double>? = nil       // optional zoomed y-axis so small variations aren't flattened
  public init(title: String, points: [Double], tint: Color = Brand.accent,
              control: Bool = false, crossover: Bool = false, cusum: Bool = false,
              baseline: Double? = nil, yDomain: ClosedRange<Double>? = nil) {
    self.title = title; self.points = points; self.tint = tint
    self.control = control; self.crossover = crossover; self.cusum = cusum
    self.baseline = baseline; self.yDomain = yDomain
  }
  public var body: some View {
    let m = Indicators.mean(points), sd = Indicators.popStd(points)
    let cc = control ? Indicators.ewmaControlChart(points, mean: m, sd: sd) : nil
    let fast = crossover ? Indicators.ewma(points, alpha: 0.25) : []
    let slow = crossover ? Indicators.ewma(points, alpha: 0.0645) : []
    let alarms = cusum ? Set(Indicators.cusumAlarms(points, mean: m, sd: sd)) : []
    VStack(alignment: .leading, spacing: 8) {
      Text(title).font(.caption).foregroundStyle(.secondary)
      Chart {
        if let b = baseline {                                       // reference line (e.g. 100 = SpO₂ baseline)
          RuleMark(y: .value("baseline", b))
            .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3])).foregroundStyle(.secondary.opacity(0.5))
            .annotation(position: .top, alignment: .leading) {
              Text(L("baseline")).font(.caption2).foregroundStyle(.tertiary)
            }
        }
        if let cc = cc {
          ForEach(Array(zip(cc.lower, cc.upper).enumerated()), id: \.offset) { i, b in
            AreaMark(x: .value("t", i), yStart: .value("lo", b.0), yEnd: .value("hi", b.1))
              .foregroundStyle(tint.opacity(0.10))
          }
        }
        ForEach(Array(points.enumerated()), id: \.offset) { i, v in
          LineMark(x: .value("t", i), y: .value("v", v), series: .value("s", "value"))
            .foregroundStyle(tint.opacity(crossover ? 0.35 : 1)).interpolationMethod(.catmullRom)
          if alarms.contains(i) {
            PointMark(x: .value("t", i), y: .value("v", v)).foregroundStyle(Brand.low).symbolSize(60)
          }
        }
        if crossover {
          ForEach(Array(fast.enumerated()), id: \.offset) { i, v in
            LineMark(x: .value("t", i), y: .value("v", v), series: .value("s", "fast 7d")).foregroundStyle(Brand.accent)
          }
          ForEach(Array(slow.enumerated()), id: \.offset) { i, v in
            LineMark(x: .value("t", i), y: .value("v", v), series: .value("s", "slow 30d")).foregroundStyle(Brand.mid)
          }
        }
      }.frame(height: 160).chartXAxis(.hidden)
        .modifier(OptionalYScale(domain: yDomain))     // zoom only when a domain is given; else keep auto-scale
      if crossover {
        HStack(spacing: 14) {
          legend("fast 7d", Brand.accent); legend("slow 30d", Brand.mid)
          if cusum { legend("alarm", Brand.low) }
        }.font(.caption2).foregroundStyle(.secondary)
      }
    }
  }
  func legend(_ t: String, _ c: Color) -> some View {
    HStack(spacing: 4) { Circle().fill(c).frame(width: 6, height: 6); Text(t) }
  }
}

/// Applies `.chartYScale(domain:)` only when a domain is supplied — so a caller can zoom a near-flat signal
/// (e.g. relative SpO₂ ~99–100) without changing the default auto-scaling for every other chart.
struct OptionalYScale: ViewModifier {
  let domain: ClosedRange<Double>?
  func body(content: Content) -> some View {
    if let d = domain { content.chartYScale(domain: d) } else { content }
  }
}

/// U2 — Recovery color-TIR: share of recent days green / yellow / red.
public struct ColorTIRBar: View {
  let recoveries: [Double]
  public init(recoveries: [Double]) { self.recoveries = recoveries }
  public var body: some View {
    let g = recoveries.filter { $0 >= 67 }.count, y = recoveries.filter { $0 >= 34 && $0 < 67 }.count
    let r = recoveries.filter { $0 < 34 }.count, tot = max(g + y + r, 1)
    VStack(alignment: .leading, spacing: 6) {
      Text("Recovery days (last \(recoveries.count))").font(.caption).foregroundStyle(.secondary)
      GeometryReader { geo in
        HStack(spacing: 2) {
          seg(geo, g, tot, Brand.high); seg(geo, y, tot, Brand.mid); seg(geo, r, tot, Brand.low)
        }
      }.frame(height: 14)
      HStack(spacing: 12) {
        lab("\(g) green", Brand.high); lab("\(y) yellow", Brand.mid); lab("\(r) red", Brand.low)
      }.font(.caption2).foregroundStyle(.secondary)
    }
  }
  func seg(_ geo: GeometryProxy, _ n: Int, _ tot: Int, _ c: Color) -> some View {
    RoundedRectangle(cornerRadius: 3).fill(c).frame(width: max(0, geo.size.width * CGFloat(n) / CGFloat(tot)))
  }
  func lab(_ t: String, _ c: Color) -> some View { HStack(spacing: 4) { Circle().fill(c).frame(width: 6, height: 6); Text(t) } }
}

/// U2 — night-to-night consistency scatter (lag-1 of a daily series). HRV SD1/SD2 needs RR (added later).
public struct LagScatter: View {
  let series: [Double]; let label: String
  public init(series: [Double], label: String) { self.series = series; self.label = label }
  public var body: some View {
    let pairs = Array(zip(series.dropLast(), series.dropFirst()))
    VStack(alignment: .leading, spacing: 6) {
      Text(label).font(.caption).foregroundStyle(.secondary)
      Chart(Array(pairs.enumerated()), id: \.offset) { _, p in
        PointMark(x: .value("n", p.0), y: .value("n+1", p.1)).foregroundStyle(Brand.accent.opacity(0.7)).symbolSize(36)
      }.frame(height: 150)
    }
  }
}

/// Plain-language help card — "what to look at it for / what you get / compare / next".
/// Looks up the guide by key in the current language; renders nothing if there is no guide.
public struct GuideCard: View {
  let key: String
  public init(key: String) { self.key = key }
  public var body: some View {
    if let guide = MetricGuides.guide(key, thai: Loc.shared.lang == .th) {
      VStack(alignment: .leading, spacing: 10) {
        SectionHeader("info.circle", "What this tells you")
        row("scope", guide.purpose)
        row("sparkles", guide.benefit)
        row("arrow.left.arrow.right", guide.compare)
        if !guide.next.isEmpty { row("arrow.turn.down.right", guide.next, dim: true) }
      }.frame(maxWidth: .infinity, alignment: .leading).glassCard()
    }
  }
  func row(_ icon: String, _ text: String, dim: Bool = false) -> some View {
    HStack(alignment: .top, spacing: 10) {
      Image(systemName: icon).font(.caption).foregroundStyle(dim ? Brand.accent : .secondary).frame(width: 18)
      Text(text).font(.caption).foregroundStyle(dim ? Brand.accent : .primary)
    }
  }
}

/// Small ⓘ button → opens the deep "how is this computed" sheet for a metric/insight.
public struct InfoButton: View {
  let key: String
  @State private var show = false
  public init(key: String) { self.key = key }
  public var body: some View {
    Button { show = true } label: { Image(systemName: "info.circle").font(.callout).foregroundStyle(Brand.accent) }
      .buttonStyle(.plain)
      .sheet(isPresented: $show) { MethodSheet(key: key) }
  }
}

/// Provenance sheet — what measures it, the formula, the analysis structure, what it's compared against,
/// and an accuracy/fit note so the user can judge how well the estimate matches them.
public struct MethodSheet: View {
  let key: String
  public init(key: String) { self.key = key }
  public var body: some View {
    NavigationStack {
      ScrollView {
        VStack(alignment: .leading, spacing: 14) {
          if let m = MetricMethods.method(key, thai: Loc.shared.lang == .th) {
            field("waveform.path.ecg", "Measured from", m.source)
            field("function", "Formula", m.formula)
            field("flowchart", "How it's analyzed", m.structure)
            field("arrow.left.arrow.right", "Compared against", m.comparison)
            field("checkmark.seal", "Accuracy / fit", m.accuracy)
          } else { Text("No details yet.").foregroundStyle(.secondary) }
          let cites = MetricCitations.forKey(key)
          if !cites.isEmpty { sourcesField(cites) }
        }.padding()
      }
      .navigationTitle(L("How it's calculated"))
      .brandCanvas()
    }
    .preferredColorScheme(.dark)
    .presentationDetents([.medium, .large])
  }
  func field(_ icon: String, _ title: String, _ text: String) -> some View {
    VStack(alignment: .leading, spacing: 6) {
      Label(L(title), systemImage: icon).font(.subheadline.weight(.semibold)).foregroundStyle(Brand.accent)
      Text(text).font(.callout).foregroundStyle(.primary)
    }.frame(maxWidth: .infinity, alignment: .leading).glassCard(16)
  }
  // 1.4.1 — tappable citations to the peer-reviewed sources behind this metric.
  func sourcesField(_ cites: [MetricCitation]) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      Label(L("Sources"), systemImage: "book.closed").font(.subheadline.weight(.semibold)).foregroundStyle(Brand.accent)
      ForEach(cites) { c in
        if let url = URL(string: c.url) {
          Link(destination: url) {
            HStack(alignment: .top, spacing: 6) {
              Image(systemName: "arrow.up.right.square").font(.caption2).foregroundStyle(Brand.accent).padding(.top, 2)
              Text(c.title).font(.caption).foregroundStyle(Brand.accent).underline().multilineTextAlignment(.leading)
              Spacer(minLength: 0)
            }
          }
        }
      }
    }.frame(maxWidth: .infinity, alignment: .leading).glassCard(16)
  }
}

/// 1.4.1 — one screen listing every peer-reviewed source behind the app's health/fitness computations,
/// reachable from Settings and from each metric's "How it's calculated" sheet (citations easy to find).
public struct ReferencesView: View {
  public init() {}
  public var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 12) {
        Text(L("GenieMax is a general wellness and fitness app — not a medical device. It does not diagnose, treat, or prevent any disease. The estimates in the app are computed on your device from the published methods below. Tap a source to read it."))
          .font(.caption).foregroundStyle(.secondary)
          .frame(maxWidth: .infinity, alignment: .leading).glassCard(16)
        ForEach(MetricCitations.all) { c in
          if let url = URL(string: c.url) {
            Link(destination: url) {
              HStack(alignment: .top, spacing: 8) {
                Image(systemName: "arrow.up.right.square").font(.caption).foregroundStyle(Brand.accent).padding(.top, 2)
                Text(c.title).font(.callout).foregroundStyle(Brand.accent).underline().multilineTextAlignment(.leading)
                Spacer(minLength: 0)
              }.frame(maxWidth: .infinity, alignment: .leading).glassCard(16)
            }
          }
        }
      }.padding()
    }
    .navigationTitle(L("Scientific references")).brandCanvas()
  }
}

/// Live personalized analysis card — verdict + comparison-to-your-norm + action, color-coded by status.
/// Recomputes from the live `ble` each render; the Refresh button re-pulls when data isn't live yet.
public struct SummaryCardView: View {
  @ObservedObject var ble: WhoopBLE
  let key: String
  @State private var spin = false
  public init(ble: WhoopBLE, key: String) { self.ble = ble; self.key = key }
  func color(_ s: SummaryCard.Status) -> Color {
    switch s { case .good: return Brand.high; case .watch: return Brand.low
    case .neutral: return Brand.mid; case .info: return Brand.accent }
  }
  func confLabel(_ c: SummaryCard.Confidence) -> String {
    switch c { case .high: return "Reliable"; case .medium: return "Fair"; case .estimate: return "Estimate"; case .low: return "Limited" }
  }
  func confColor(_ c: SummaryCard.Confidence) -> Color {
    switch c { case .high: return Brand.high; case .medium: return Brand.accent; case .estimate: return Brand.mid; case .low: return Brand.low }
  }
  public var body: some View {
    let card = ble.analysis(key)
    let c = color(card.status)
    return VStack(alignment: .leading, spacing: 8) {
      HStack(spacing: 6) {
        Image(systemName: "sparkles").font(.caption).foregroundStyle(c)
        Text(L("Live analysis")).font(.subheadline.weight(.semibold)); Spacer()
        // confidence badge (conditions #1/#2/#5/#7)
        Text(L(confLabel(card.confidence))).font(.system(size: 9, weight: .bold))
          .padding(.horizontal, 7).padding(.vertical, 3)
          .background(confColor(card.confidence).opacity(0.2), in: Capsule())
          .overlay(Capsule().strokeBorder(confColor(card.confidence).opacity(0.5)))
          .foregroundStyle(confColor(card.confidence))
        Button {
          withAnimation(.easeInOut(duration: 0.6)) { spin.toggle() }
          ble.refreshMetrics()
        } label: {
          Image(systemName: "arrow.clockwise").font(.caption).foregroundStyle(.secondary)
            .rotationEffect(.degrees(spin ? 360 : 0))
        }.buttonStyle(.plain)
      }
      Text(card.headline).font(.callout.weight(.semibold))
      Text(card.detail).font(.caption).foregroundStyle(.secondary)
      if !card.action.isEmpty {
        HStack(alignment: .top, spacing: 6) {
          Image(systemName: "arrow.turn.down.right").font(.caption2)
          Text(card.action)
        }.font(.caption).foregroundStyle(c)
      }
      if !card.note.isEmpty {
        HStack(alignment: .top, spacing: 6) {
          Image(systemName: "exclamationmark.circle").font(.caption2)
          Text(card.note)
        }.font(.caption2).foregroundStyle(.tertiary)
      }
    }.frame(maxWidth: .infinity, alignment: .leading).glassCard()
  }
}

/// "Reads the chart" — one plain-language takeaway about the shape + a good point + one to improve.
public struct ChartReadingView: View {
  let series: [Double]; let higherBetter: Bool?; let metricKey: String; let unit: ChartTimeUnit
  var onRefresh: (() -> Void)? = nil
  var cross: HealthContext.Reading? = nil
  @State private var spin = false
  public init(series: [Double], higherBetter: Bool?, metricKey: String = "", unit: ChartTimeUnit = .day,
              onRefresh: (() -> Void)? = nil, cross: HealthContext.Reading? = nil) {
    self.series = series; self.higherBetter = higherBetter; self.metricKey = metricKey
    self.unit = unit; self.onRefresh = onRefresh; self.cross = cross
  }
  func crossColor(_ s: Int) -> Color { s >= 2 ? Brand.low : (s == 1 ? Brand.mid : Brand.high) }
  // live metrics recompute every render; daily charts/advice only change after a new night (finalize) or backfill.
  var cadence: String {
    unit == .day ? L("Updates: live values continuously · daily charts & advice refresh after each night.")
                 : L("Updates after each night's sleep is finalized.")
  }
  public var body: some View {
    let r = ChartNarrator.read(series, higherBetter: higherBetter, thai: Loc.shared.lang == .th,
                               unit: unit, metricKey: metricKey)
    VStack(alignment: .leading, spacing: 8) {
      HStack(spacing: 6) {
        Image(systemName: "chart.line.uptrend.xyaxis").font(.caption).foregroundStyle(Brand.accent)
        Text(L("Reading the chart")).font(.subheadline.weight(.semibold))
        Spacer(minLength: 0)
        if !r.window.isEmpty { Text(r.window).font(.caption2).foregroundStyle(.secondary) }
        if let onRefresh {
          Button {
            withAnimation(.easeInOut(duration: 0.6)) { spin.toggle() }
            onRefresh()
          } label: {
            Image(systemName: "arrow.clockwise").font(.caption).foregroundStyle(.secondary)
              .rotationEffect(.degrees(spin ? 360 : 0))
          }.buttonStyle(.plain)
        }
      }
      Text(r.headline).font(.callout.weight(.semibold))
      if let cx = cross {                                     // cross-metric synthesis (illness/under-recovery)
        HStack(alignment: .top, spacing: 8) {
          Image(systemName: cx.status >= 2 ? "exclamationmark.triangle.fill" : (cx.status == 1 ? "eye.fill" : "checkmark.seal.fill"))
            .font(.callout).foregroundStyle(crossColor(cx.status))
          VStack(alignment: .leading, spacing: 2) {
            Text(L("Cross-metric signal")).font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
            Text(cx.headline).font(.caption.weight(.semibold)).foregroundStyle(crossColor(cx.status))
            Text(cx.detail).font(.caption2).foregroundStyle(.primary)
          }
        }.frame(maxWidth: .infinity, alignment: .leading).padding(10)
         .background(crossColor(cx.status).opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
      }
      if !r.shows.isEmpty {
        VStack(alignment: .leading, spacing: 3) {
          Text(L("What the picture shows")).font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
          ForEach(r.shows, id: \.self) { s in
            HStack(alignment: .top, spacing: 6) {
              Text("•").font(.caption).foregroundStyle(Brand.accent)
              Text(s).font(.caption).foregroundStyle(.primary)
            }
          }
        }
      }
      if !r.signal.isEmpty {
        VStack(alignment: .leading, spacing: 3) {
          Text(L("Health signal")).font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
          Text(r.signal).font(.caption).foregroundStyle(.primary)
        }
      }
      if !r.good.isEmpty { row("checkmark.circle.fill", r.good, Brand.high) }
      if !r.improve.isEmpty { row("arrow.up.forward.circle.fill", r.improve, Brand.mid) }
      if !r.recommendation.isEmpty {
        VStack(alignment: .leading, spacing: 3) {
          Text(L("Recommendation")).font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
          row("lightbulb.fill", r.recommendation, Brand.accent)
        }
      }
      HStack(spacing: 4) {                                     // update-cadence explainer (when does this change?)
        Image(systemName: "clock.arrow.circlepath").font(.system(size: 9))
        Text(cadence).font(.caption2)
      }.foregroundStyle(.tertiary).padding(.top, 2)
    }.frame(maxWidth: .infinity, alignment: .leading).glassCard()
  }
  func row(_ icon: String, _ text: String, _ color: Color) -> some View {
    HStack(alignment: .top, spacing: 6) {
      Image(systemName: icon).font(.caption).foregroundStyle(color)
      Text(text).font(.caption).foregroundStyle(.primary)
    }
  }
}

/// Daily bars — for discrete per-day magnitudes (Strain / Steps). Length encoding reads exact values
/// better than a line for countable events.
public struct DailyBars: View {
  let points: [Double]; var tint: Color = Brand.accent
  public init(points: [Double], tint: Color = Brand.accent) { self.points = points; self.tint = tint }
  public var body: some View {
    Chart(Array(points.enumerated()), id: \.offset) { i, v in
      BarMark(x: .value("d", i), y: .value("v", v)).foregroundStyle(tint.opacity(0.85)).cornerRadius(2)
    }.frame(height: 150).chartXAxis(.hidden)
  }
}

/// Stacked daily energy — resting (BMR) base + active earned on top. Honest view of the branched model.
public struct StackedCalories: View {
  let totals: [Double]; let bmr: Double
  public init(totals: [Double], bmr: Double) { self.totals = totals; self.bmr = bmr }
  public var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      Chart {
        ForEach(Array(totals.enumerated()), id: \.offset) { i, t in
          BarMark(x: .value("d", i), y: .value("kcal", min(t, bmr)), stacking: .standard)
            .foregroundStyle(Brand.mid.opacity(0.6))
          BarMark(x: .value("d", i), y: .value("kcal", max(0, t - bmr)), stacking: .standard)
            .foregroundStyle(Brand.strain)
        }
      }.frame(height: 150).chartXAxis(.hidden)
      HStack(spacing: 12) {
        lab("resting", Brand.mid.opacity(0.6)); lab("active", Brand.strain)
      }.font(.caption2).foregroundStyle(.secondary)
    }
  }
  func lab(_ t: String, _ c: Color) -> some View { HStack(spacing: 4) { RoundedRectangle(cornerRadius: 2).fill(c).frame(width: 8, height: 8); Text(t) } }
}

/// Δ-from-baseline bars — the deviation (e.g. skin-temp Δ°C) reads the illness signal better than the absolute.
public struct DeltaBars: View {
  let points: [Double]; var unit: String = ""
  public init(points: [Double], unit: String = "") { self.points = points; self.unit = unit }
  public var body: some View {
    let base = points.isEmpty ? 0 : points.reduce(0, +) / Double(points.count)
    VStack(alignment: .leading, spacing: 6) {
      Text(String(format: "Deviation from baseline (%.2f%@)", base, unit)).font(.caption).foregroundStyle(.secondary)
      Chart(Array(points.enumerated()), id: \.offset) { i, v in
        BarMark(x: .value("d", i), y: .value("Δ", v - base))
          .foregroundStyle((v - base) >= 0 ? Brand.low : Brand.high)
      }.frame(height: 130).chartXAxis(.hidden)
    }
  }
}

/// Bullet chart — today's value against personal range + reference bands (Few's compact KPI idiom).
public struct BulletChart: View {
  let value: Double, lo: Double, hi: Double
  let bands: [(Double, Double, Color)]; var target: Double? = nil
  public init(value: Double, lo: Double, hi: Double, bands: [(Double, Double, Color)], target: Double? = nil) {
    self.value = value; self.lo = lo; self.hi = hi; self.bands = bands; self.target = target
  }
  func x(_ v: Double, _ w: CGFloat) -> CGFloat { CGFloat((min(max(v, lo), hi) - lo) / max(hi - lo, 0.0001)) * w }
  public var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      GeometryReader { geo in
        let w = geo.size.width
        ZStack(alignment: .leading) {
          ForEach(bands.indices, id: \.self) { i in
            let b = bands[i]
            RoundedRectangle(cornerRadius: 3).fill(b.2.opacity(0.30))
              .frame(width: x(b.1, w) - x(b.0, w)).offset(x: x(b.0, w))
          }
          if let t = target {
            Rectangle().fill(.secondary).frame(width: 2, height: 22).offset(x: x(t, w))
          }
          Capsule().fill(Brand.accent).frame(width: 4, height: 26).offset(x: x(value, w) - 2)
        }
      }.frame(height: 26)
      HStack { Text(String(format: "%.0f", lo)); Spacer(); Text(String(format: "%.0f", hi)) }
        .font(.caption2).foregroundStyle(.secondary)
    }
  }
}

/// Poincaré plot — the SD1×SD2 ellipse on the identity line (round = parasympathetic/recovery, elongated = sympathetic).
public struct PoincareView: View {
  let sd1: Double, sd2: Double
  public init(sd1: Double, sd2: Double) { self.sd1 = sd1; self.sd2 = sd2 }
  public var body: some View {
    GeometryReader { geo in
      let s = min(geo.size.width, geo.size.height)
      let ref = max(sd2, 1) * 1.7
      let rx = CGFloat(sd2 / ref) * s, ry = CGFloat(sd1 / ref) * s
      ZStack {
        Path { p in p.move(to: CGPoint(x: s * 0.12, y: s * 0.88)); p.addLine(to: CGPoint(x: s * 0.88, y: s * 0.12)) }
          .stroke(Brand.hairline, style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
        Ellipse().fill(Brand.accent.opacity(0.16)).frame(width: rx, height: ry).rotationEffect(.degrees(-45))
        Ellipse().stroke(Brand.accent, lineWidth: 1.5).frame(width: rx, height: ry).rotationEffect(.degrees(-45))
      }.frame(width: s, height: s)
    }
  }
}

/// Real Poincaré scatter — each dot is one beat (RR[i]) against the next (RR[i+1]). A tight cluster on the
/// identity diagonal = steady rhythm; a wide cloud = irregular. Unlike PoincareView (which draws only the
/// SD1/SD2 summary ellipse), this plots the actual beats so "each dot is one beat" is literally true.
public struct RRScatterView: View {
  let rr: [Double]
  public init(rr: [Double]) { self.rr = rr }
  public var body: some View {
    GeometryReader { geo in
      let s = min(geo.size.width, geo.size.height)
      let lo = (rr.min() ?? 600) - 40
      let hi = (rr.max() ?? 1000) + 40
      let span = max(hi - lo, 1)
      let pairs = Array(zip(rr.dropLast(), rr.dropFirst()))
      ZStack {
        Path { p in p.move(to: CGPoint(x: 0, y: s)); p.addLine(to: CGPoint(x: s, y: 0)) }
          .stroke(Brand.hairline, style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
        Canvas { ctx, _ in
          for (a, b) in pairs {
            let x = CGFloat((a - lo) / span) * s
            let y = s - CGFloat((b - lo) / span) * s
            ctx.fill(Path(ellipseIn: CGRect(x: x - 2.3, y: y - 2.3, width: 4.6, height: 4.6)),
                     with: .color(Brand.accent.opacity(0.85)))
          }
        }.frame(width: s, height: s)
      }.frame(width: s, height: s)
    }
  }
}

/// PMC-lite — Fitness (CTL) vs Fatigue (ATL) on a shared scale.
public struct LoadTrendChart: View {
  let ctl: [Double], atl: [Double]
  public init(ctl: [Double], atl: [Double]) { self.ctl = ctl; self.atl = atl }
  public var body: some View {
    Chart {
      ForEach(Array(ctl.enumerated()), id: \.offset) { i, v in
        LineMark(x: .value("t", i), y: .value("v", v), series: .value("s", "Fitness")).foregroundStyle(Brand.high).interpolationMethod(.catmullRom)
      }
      ForEach(Array(atl.enumerated()), id: \.offset) { i, v in
        LineMark(x: .value("t", i), y: .value("v", v), series: .value("s", "Fatigue")).foregroundStyle(Brand.mid).interpolationMethod(.catmullRom)
      }
    }.frame(height: 54).chartXAxis(.hidden).chartYAxis(.hidden).chartLegend(.hidden)
  }
}

/// Metabolic-age dial — a prominent gradient age-band (green=younger → red=older) centred on the chronological age,
/// with a tick at "your age" and a labelled bubble at the metabolic age. Reads at a glance how far off you are.
public struct MetaAgeDial: View {
  let metaAge: Double, actualAge: Double
  var span: Double
  public init(metaAge: Double, actualAge: Double, span: Double = 15) {
    self.metaAge = metaAge; self.actualAge = actualAge; self.span = span
  }
  func x(_ age: Double, _ w: CGFloat) -> CGFloat {
    let lo = actualAge - span, hi = actualAge + span
    return CGFloat((min(max(age, lo), hi) - lo) / max(hi - lo, 0.0001)) * w
  }
  public var body: some View {
    let younger = metaAge <= actualAge
    GeometryReader { geo in
      let w = geo.size.width
      ZStack(alignment: .leading) {
        Capsule()
          .fill(LinearGradient(colors: [Brand.high.opacity(0.40), Brand.mid.opacity(0.32), Brand.low.opacity(0.40)],
                               startPoint: .leading, endPoint: .trailing))
          .frame(height: 14)
        Rectangle().fill(Color.secondary).frame(width: 2, height: 26).offset(x: x(actualAge, w) - 1)   // your age
        ZStack {                                                                                       // metabolic age
          Circle().fill(younger ? Brand.high : Brand.low).frame(width: 22, height: 22)
            .overlay(Circle().stroke(Color.white.opacity(0.9), lineWidth: 2))
          Text("\(Int(metaAge.rounded()))").font(.system(size: 10, weight: .bold, design: .rounded)).foregroundStyle(.white)
        }.offset(x: x(metaAge, w) - 11)
      }
    }.frame(height: 26)
  }
}

/// Calendar heatmap — consistency at a glance (e.g. recovery color per day).
public struct CalendarHeatmap: View {
  let values: [Double]; let colorFor: (Double) -> Color; var onTap: ((Int) -> Void)? = nil; var selected: Int? = nil
  public init(values: [Double], colorFor: @escaping (Double) -> Color,
              onTap: ((Int) -> Void)? = nil, selected: Int? = nil) {
    self.values = values; self.colorFor = colorFor; self.onTap = onTap; self.selected = selected
  }
  public var body: some View {
    let recent = Array(values.suffix(35))
    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 7), spacing: 4) {
      ForEach(recent.indices, id: \.self) { i in
        let cell = RoundedRectangle(cornerRadius: 3).fill(colorFor(recent[i])).frame(height: 18)
          .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(Brand.accent, lineWidth: selected == i ? 2 : 0))
        if let onTap { Button { onTap(i) } label: { cell }.buttonStyle(.plain) } else { cell }
      }
    }
  }
}

/// 24-hour radial — when you sleep in the day/night cycle (Oura Body-Clock idiom).
public struct RadialClock: View {
  let onsetMin: Double, wakeMin: Double
  public init(onsetMin: Double, wakeMin: Double) { self.onsetMin = onsetMin; self.wakeMin = wakeMin }
  public var body: some View {
    let start = onsetMin / 1440, end = (wakeMin >= onsetMin ? wakeMin : wakeMin + 1440) / 1440
    return VStack(spacing: 6) {
      ZStack {
        Circle().stroke(Brand.hairline, lineWidth: 10)
        Circle().trim(from: start.truncatingRemainder(dividingBy: 1), to: min(end, 1))
          .stroke(Brand.accent, style: StrokeStyle(lineWidth: 10, lineCap: .round)).rotationEffect(.degrees(-90))
        VStack { Image(systemName: "moon.stars.fill").foregroundStyle(Brand.accent)
          Text("\(clock(onsetMin))–\(clock(wakeMin))").font(.caption2).foregroundStyle(.secondary) }
      }.frame(width: 120, height: 120)
    }
  }
  func clock(_ m: Double) -> String { let h = Int(m) / 60 % 24, mm = Int(m) % 60; return String(format: "%02d:%02d", h, mm) }
}

/// Hypnogram — sleep architecture across the night (0=Deep 1=Light 2=REM 3=Wake; Wake at top).
/// P1: per-stage COLOURED bands (clinical blue→teal→coral palette) + a faint stepped outline for continuity.
/// P2: optional `hr` track (same length as `codes`) overlaid as an amber line, mapped into the stage y-domain
/// (iOS 16 Swift Charts has no real 2nd axis) with its own min/max printed at the ends.
public struct HypnogramView: View {
  let codes: [Int]
  let hr: [Double]?
  let cycleMarks: [Int]      // P4: x-indices (REM onsets) to draw faint cycle-boundary lines
  let startMin: Double?      // Phase A: clock minute-of-day of codes[0] (time-axis anchor)
  let epochMin: Double?      // Phase A: minutes each code spans
  public init(codes: [Int], hr: [Double]? = nil, cycleMarks: [Int] = [],
              startMin: Double? = nil, epochMin: Double? = nil) {
    self.codes = codes; self.hr = hr; self.cycleMarks = cycleMarks
    self.startMin = startMin; self.epochMin = epochMin
  }
  static let names = ["Deep", "Light", "REM", "Wake"]
  // Phase A: sparse clock ticks — bedtime (left edge), every 2 h inside the span, wake (right edge). Empty for
  // old records with no anchor → x-axis stays hidden.
  private var xTicks: [(x: Double, label: String)] {
    guard let s = startMin, let e = epochMin, e > 0, codes.count > 1 else { return [] }
    func lab(_ m: Double) -> String { let v = ((Int(m) % 1440) + 1440) % 1440; return String(format: "%02d:%02d", v / 60, v % 60) }
    let count = Double(codes.count), endAbs = s + count * e
    var ticks: [(Double, String)] = [(0, lab(s))]
    var t = (floor(s / 120) + 1) * 120                                // next 2-h boundary after bedtime
    while t < endAbs - e {
      let idx = (t - s) / e
      if idx > 1 && idx < count - 1 { ticks.append((idx, lab(t))) }
      t += 120
    }
    ticks.append((count, lab(endAbs)))
    return ticks
  }
  // HR mapped into the 0...3 stage domain so it shares the chart; clamp to a sensible sleeping band.
  private var hrBand: (lo: Double, hi: Double)? {
    guard let hr = hr, let mn = hr.min(), let mx = hr.max(), mx > mn else { return nil }
    return (max(35, mn - 2), min(120, mx + 2))
  }
  private func hrY(_ v: Double) -> Double { let b = hrBand!; return (v - b.lo) / (b.hi - b.lo) * 3.0 }
  public var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Chart {
        ForEach(cycleMarks, id: \.self) { x in                          // P4: faint cycle-boundary lines (REM onsets)
          RuleMark(x: .value("cyc", Double(x)))
            .lineStyle(StrokeStyle(lineWidth: 0.75, dash: [3, 3]))
            .foregroundStyle(Color.white.opacity(0.16))
        }
        ForEach(Array(codes.enumerated()), id: \.offset) { i, c in
          RectangleMark(xStart: .value("t0", Double(i)), xEnd: .value("t1", Double(i + 1)),
                        yStart: .value("s0", Double(c) - 0.34), yEnd: .value("s1", Double(c) + 0.34))
            .foregroundStyle(Brand.sleepStage[c])
        }
        ForEach(Array(codes.enumerated()), id: \.offset) { i, c in     // faint stepped outline for continuity
          LineMark(x: .value("t", Double(i) + 0.5), y: .value("stage", Double(c)), series: .value("k", "outline"))
            .interpolationMethod(.stepCenter).foregroundStyle(Color.white.opacity(0.15))
            .lineStyle(StrokeStyle(lineWidth: 1))
        }
        if hr != nil, hrBand != nil {                                  // P2: HR overlay in the same y-domain
          ForEach(Array(hr!.enumerated()), id: \.offset) { i, v in
            LineMark(x: .value("t", Double(i) + 0.5), y: .value("hr", hrY(v)), series: .value("k", "hr"))
              .interpolationMethod(.catmullRom).foregroundStyle(Brand.sleepHR)
              .lineStyle(StrokeStyle(lineWidth: 1.6))
          }
        }
      }
      .frame(height: 150)
      .chartXScale(domain: 0...Double(max(1, codes.count)))
      .chartXAxis {                                                    // Phase A: sparse clock labels (or hidden)
        AxisMarks(values: xTicks.map { $0.x }) { v in
          AxisGridLine().foregroundStyle(Color.white.opacity(0.07))
          AxisValueLabel {
            if let xi = v.as(Double.self), let t = xTicks.min(by: { abs($0.x - xi) < abs($1.x - xi) }), abs(t.x - xi) < 0.5 {
              Text(t.label).font(.caption2).foregroundStyle(.tertiary)
            }
          }
        }
      }
      .chartYAxis { AxisMarks(values: [0, 1, 2, 3]) { v in
        AxisValueLabel { if let i = v.as(Int.self) {
          Text(HypnogramView.names[i]).font(.caption2).foregroundStyle(Brand.sleepStage[i]) } } } }
      .chartYScale(domain: -0.5...3.5)
      HStack(spacing: 12) {                                            // legend
        ForEach(0..<4, id: \.self) { i in
          HStack(spacing: 4) {
            RoundedRectangle(cornerRadius: 2).fill(Brand.sleepStage[i]).frame(width: 9, height: 9)
            Text(HypnogramView.names[i]).font(.caption2).foregroundStyle(.secondary)
          }
        }
        if let b = hrBand {
          HStack(spacing: 4) {
            RoundedRectangle(cornerRadius: 2).fill(Brand.sleepHR).frame(width: 9, height: 9)
            Text("HR \(Int(b.lo))–\(Int(b.hi))").font(.caption2).foregroundStyle(.secondary)
          }
        }
      }
    }
  }
}

/// P3 — per-stage % vs the healthy range for the user's age (Fitbit "benchmarks" style). Deep/REM/Light are
/// %-of-TST; Wake is %-of-time-in-bed. Each row: a track, a shaded healthy band, a marker, and a status word.
public struct StageBenchmarkView: View {
  let deep: Int, rem: Int, light: Int, wake: Int, age: Double
  public init(deep: Int, rem: Int, light: Int, wake: Int, age: Double) {
    self.deep = deep; self.rem = rem; self.light = light; self.wake = wake; self.age = age
  }
  public var body: some View {
    let tst = max(1, deep + rem + light)
    let tib = max(1, deep + rem + light + wake)
    let n = HealthRef.sleepStageNorms(age: age)
    let rows: [(String, Double, ClosedRange<Double>, Color)] = [
      ("Deep",  Double(deep)  / Double(tst) * 100, n.deep,  Brand.sleepDeep),
      ("REM",   Double(rem)   / Double(tst) * 100, n.rem,   Brand.sleepREM),
      ("Light", Double(light) / Double(tst) * 100, n.light, Brand.sleepLight),
      ("Wake",  Double(wake)  / Double(tib) * 100, 0...n.wakeMax, Brand.sleepWake)
    ]
    return VStack(spacing: 11) {
      ForEach(rows, id: \.0) { name, val, range, col in
        StageBenchRow(name: name, val: val, range: range, col: col, maxScale: 62)
      }
    }
  }
}
struct StageBenchRow: View {
  let name: String; let val: Double; let range: ClosedRange<Double>; let col: Color; let maxScale: Double
  var status: (String, Color) {
    if val < range.lowerBound { return ("low", Brand.mid) }
    if val > range.upperBound { return ("high", Brand.mid) }
    return ("in range", Brand.high)
  }
  var body: some View {
    HStack(spacing: 10) {
      Text(name).font(.caption).foregroundStyle(.secondary).frame(width: 42, alignment: .leading)
      GeometryReader { geo in
        let w = geo.size.width
        ZStack(alignment: .leading) {
          RoundedRectangle(cornerRadius: 5).fill(Color.white.opacity(0.06))
          RoundedRectangle(cornerRadius: 4).fill(col.opacity(0.22))
            .frame(width: max(2, CGFloat((range.upperBound - range.lowerBound) / maxScale) * w))
            .offset(x: CGFloat(range.lowerBound / maxScale) * w)
          RoundedRectangle(cornerRadius: 3).fill(col)
            .frame(width: 8, height: 20)
            .offset(x: max(0, CGFloat(val / maxScale) * w - 4))
        }
      }.frame(height: 16)
      Text("\(Int(val.rounded()))%").font(.subheadline.weight(.semibold)).frame(width: 38, alignment: .trailing)
      Text(L(status.0)).font(.caption2).foregroundStyle(status.1).frame(width: 50, alignment: .leading)
    }
  }
}

/// P5 — restorative sleep (Deep + REM) per night across the recent window (WHOOP "restorative trend"). Stacked
/// bars (Deep bottom, REM top) = total restorative hours; bars suit discrete nightly values better than a line.
public struct RestorativeTrendView: View {
  let nights: [(deep: Int, rem: Int)]
  public init(nights: [(deep: Int, rem: Int)]) { self.nights = nights }
  public var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Chart {
        ForEach(Array(nights.enumerated()), id: \.offset) { i, n in
          BarMark(x: .value("night", i), y: .value("deep", Double(n.deep) / 60.0))
            .foregroundStyle(Brand.sleepDeep)
          BarMark(x: .value("night", i), y: .value("rem", Double(n.rem) / 60.0))
            .foregroundStyle(Brand.sleepREM)
        }
      }
      .frame(height: 120).chartXAxis(.hidden)
      .chartYAxis { AxisMarks { v in AxisGridLine(); AxisValueLabel {
        if let h = v.as(Double.self) { Text("\(Int(h))h").font(.caption2) } } } }
      HStack(spacing: 12) {
        ForEach([("Deep", Brand.sleepDeep), ("REM", Brand.sleepREM)], id: \.0) { name, col in
          HStack(spacing: 4) {
            RoundedRectangle(cornerRadius: 2).fill(col).frame(width: 9, height: 9)
            Text(name).font(.caption2).foregroundStyle(.secondary)
          }
        }
      }
    }
  }
}

/// Reusable contextual "Ask the coach" entry point (WHOOP-Coach style — AI where the user already is). Snapshots
/// the provided chart view to a JPEG, seeds the coach chat with a tailored prompt + that image, and opens the chat
/// (user taps send). Drop it under any analysis/summary card. `content` = the chart to rasterize.
struct AskCoachButton<Content: View>: View {
  let label: String
  let prompt: String
  let includeImage: Bool
  @ViewBuilder var content: () -> Content
  @ObservedObject private var ble = WhoopBLE.shared
  init(_ label: String = "Ask the coach about this", prompt: String, includeImage: Bool = false, @ViewBuilder content: @escaping () -> Content) {
    self.label = label; self.prompt = prompt; self.includeImage = includeImage; self.content = content
  }
  var body: some View {
    if !ble.dataUnlocked {                                   // login gate: data locked → the coach has nothing to read; route to sign-in
      Button { AppRouter.shared.requestSignIn = true } label: {
        Label(L("Sign in to use the coach"), systemImage: "lock.fill").font(.caption2)
      }.buttonStyle(.plain).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
    } else if ble.hasAPIKey {
      Button {
        var img: String? = nil
        #if canImport(UIKit)
        if includeImage && WhoopBLE.shared.visionPhotoUploadOptIn {
          let v = content().frame(width: 360).padding(14).background(Color.black).environment(\.colorScheme, .dark)
          let r = ImageRenderer(content: v); r.scale = 3
          img = r.uiImage?.jpegData(compressionQuality: 0.7)?.base64EncodedString()
        }
        #endif
        ChatStore.shared.seed(prompt, image: img)
        AppRouter.shared.tab = 4
        DispatchQueue.main.async { AppRouter.shared.openChat = true }
      } label: {
        Label(L(label), systemImage: "message.fill").font(.caption2)
      }.buttonStyle(.plain).foregroundStyle(Brand.accent).frame(maxWidth: .infinity, alignment: .leading)
    } else {                                                  // AI not set up → locked; route to Settings (API-key section)
      Button { AppRouter.shared.openSettingsToAI() } label: {
        Label(L("Set up the AI coach"), systemImage: "lock.fill").font(.caption2)
      }.buttonStyle(.plain).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
    }
  }
}

/// A chart + an "Ask the coach" row in ONE card (the Sleep pattern): optional header · chart · divider · button
/// that snapshots the SAME chart. Avoids a sparse button-only card floating on its own.
struct ChartCoachCard<C: View>: View {
  var icon: String? = nil
  var title: String? = nil
  let prompt: String
  @ViewBuilder var chart: () -> C
  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      if let icon = icon, let title = title { SectionHeader(icon, title) }
      chart()
      Divider().overlay(Color.white.opacity(0.08))
      AskCoachButton(prompt: prompt) { chart() }
    }.frame(maxWidth: .infinity, alignment: .leading).glassCard()
  }
}

// MARK: - Body composition (Phase 3-4)

/// Tint a L/R pair: GREEN when balanced (≤10% diff), AMBER on the weaker side when it isn't. Encodes the
/// segmental balance insight directly into the body map / bars.
fileprivate func segPair(_ x: Double, _ y: Double) -> (Color, Color) {
  let m = (x + y) / 2, d = m > 0 ? abs(x - y) / m * 100 : 0
  let good = Brand.high.opacity(0.85), weak = Brand.low.opacity(0.92)
  if d <= 10 { return (good, good) }
  return x < y ? (weak, good) : (good, weak)
}

/// Phase 3 — InBody-style segmental body map. A stylized silhouette (head + trunk + 2 arms + 2 legs); each limb is
/// tinted GREEN when its L/R pair is balanced and AMBER on the weaker side when the pair differs >10%, with the kg
/// value on each segment. The signature InBody visualization (which WHOOP/Apple Health lack). seg = [RA,LA,Trunk,RL,LL].
public struct BodyDiagramView: View {
  let seg: [Double]
  public init(seg: [Double]) { self.seg = seg }
  public var body: some View {
    guard seg.count == 5 else { return AnyView(EmptyView()) }
    let (cRA, cLA) = segPair(seg[0], seg[1]); let (cRL, cLL) = segPair(seg[3], seg[4])
    func lbl(_ v: Double) -> String { String(format: "%.1f", v) }
    return AnyView(
      ZStack {
        Circle().fill(Brand.accent.opacity(0.5)).frame(width: 34, height: 34).position(x: 90, y: 24)
        RoundedRectangle(cornerRadius: 14).fill(Brand.accent.opacity(0.7)).frame(width: 58, height: 82).position(x: 90, y: 82)
        Text(lbl(seg[2])).font(.caption2.weight(.bold)).foregroundStyle(.white).position(x: 90, y: 82)
        Capsule().fill(cRA).frame(width: 20, height: 88).position(x: 50, y: 90)
        Text(lbl(seg[0])).font(.system(size: 9, weight: .bold)).foregroundStyle(.white).position(x: 50, y: 90)
        Capsule().fill(cLA).frame(width: 20, height: 88).position(x: 130, y: 90)
        Text(lbl(seg[1])).font(.system(size: 9, weight: .bold)).foregroundStyle(.white).position(x: 130, y: 90)
        Capsule().fill(cRL).frame(width: 24, height: 102).position(x: 77, y: 188)
        Text(lbl(seg[3])).font(.caption2.weight(.bold)).foregroundStyle(.white).position(x: 77, y: 188)
        Capsule().fill(cLL).frame(width: 24, height: 102).position(x: 103, y: 188)
        Text(lbl(seg[4])).font(.caption2.weight(.bold)).foregroundStyle(.white).position(x: 103, y: 188)
      }.frame(width: 180, height: 250).frame(maxWidth: .infinity))
  }
}

/// Phase 3 — per-segment horizontal bars (perceptually accurate companion to the body map): bar width ∝ kg, same
/// balance tint. Body order RA→LA→Trunk→RL→LL.
public struct SegmentBars: View {
  let seg: [Double]; let unit: String
  public init(seg: [Double], unit: String = "kg") { self.seg = seg; self.unit = unit }
  public var body: some View {
    guard seg.count == 5 else { return AnyView(EmptyView()) }
    let (cRA, cLA) = segPair(seg[0], seg[1]); let (cRL, cLL) = segPair(seg[3], seg[4])
    let maxV = max(seg.max() ?? 1, 0.1)
    let rows: [(String, Double, Color)] = [
      ("R arm", seg[0], cRA), ("L arm", seg[1], cLA), ("Trunk", seg[2], Brand.accent.opacity(0.8)),
      ("R leg", seg[3], cRL), ("L leg", seg[4], cLL)]
    return AnyView(VStack(spacing: 7) {
      ForEach(rows, id: \.0) { name, v, col in
        HStack(spacing: 10) {
          Text(L(name)).font(.caption).foregroundStyle(.secondary).frame(width: 44, alignment: .leading)
          GeometryReader { g in
            ZStack(alignment: .leading) {
              RoundedRectangle(cornerRadius: 4).fill(Color.white.opacity(0.06)).frame(height: 12)
              RoundedRectangle(cornerRadius: 4).fill(col).frame(width: max(3, CGFloat(v / maxV) * g.size.width), height: 12)
            }
          }.frame(height: 12)
          Text(String(format: "%.1f", v)).font(.caption.weight(.semibold)).monospacedDigit().frame(width: 38, alignment: .trailing)
        }
      }
    })
  }
}

/// Phase 4 — a bullet gauge: a shaded healthy band on a track + a marker at the value + the status word. Drives the
/// Body health markers (visceral fat, phase angle, ECW/TBW, InBody score, metabolic age) vs their healthy range.
public struct BulletGauge: View {
  let title: String; let valueText: String; let gauge: BodyComposition.Gauge
  public init(title: String, valueText: String, gauge: BodyComposition.Gauge) {
    self.title = title; self.valueText = valueText; self.gauge = gauge
  }
  var statusColor: Color { gauge.isHealthy ? Brand.high : Brand.low }
  var statusWord: String {
    switch gauge.band { case .inRange: return "in range"
    case .below: return gauge.isHealthy ? "good" : "low"
    case .above: return gauge.isHealthy ? "good" : "high" }
  }
  public var body: some View {
    let span = max(0.0001, gauge.axisMax - gauge.axisMin)
    func frac(_ v: Double) -> CGFloat { CGFloat(min(1, max(0, (v - gauge.axisMin) / span))) }
    return VStack(alignment: .leading, spacing: 4) {
      HStack(spacing: 6) {
        Text(L(title)).font(.caption).foregroundStyle(.secondary); Spacer()
        Text(valueText).font(.subheadline.weight(.semibold)).monospacedDigit()
        Text(L(statusWord)).font(.caption2.weight(.semibold)).foregroundStyle(statusColor)
      }
      GeometryReader { g in
        let w = g.size.width
        ZStack(alignment: .leading) {
          Capsule().fill(Color.white.opacity(0.06)).frame(height: 8)
          Capsule().fill(Brand.high.opacity(0.20))
            .frame(width: max(2, (frac(gauge.goodHi) - frac(gauge.goodLo)) * w), height: 8)
            .offset(x: frac(gauge.goodLo) * w)
          Capsule().fill(statusColor).frame(width: 4, height: 18).offset(x: max(0, frac(gauge.value) * w - 2))
        }
      }.frame(height: 18)
    }
  }
}

/// Phase 6 — InBody Muscle-Fat Analysis. Three bars (Weight / Muscle / Body Fat) each vs its 100%-normal, with the
/// endpoints connected → the signature C/I/D shape. Built in one GeometryReader so the connecting line aligns.
public struct MuscleFatBars: View {
  let mf: BodyComposition.MuscleFat; let weightKg: Double; let smmKg: Double; let fatKg: Double
  public init(_ mf: BodyComposition.MuscleFat, weightKg: Double, smmKg: Double, fatKg: Double) {
    self.mf = mf; self.weightKg = weightKg; self.smmKg = smmKg; self.fatKg = fatKg
  }
  public var body: some View {
    let rows: [(String, Double, Double, Color)] = [
      ("Weight", mf.weightPct, weightKg, Brand.accent),
      ("Muscle (SMM)", mf.smmPct, smmKg, Brand.high),
      ("Body Fat", mf.fatPct, fatKg, Brand.low)]
    let ys: [CGFloat] = [20, 58, 96]
    return GeometryReader { g in
      let x0: CGFloat = 84, trackW = max(40, g.size.width - x0 - 40)
      let bx: (Double) -> CGFloat = { p in x0 + trackW * CGFloat((min(190, max(40, p)) - 40) / 150) }
      ZStack(alignment: .topLeading) {
        Path { p in p.move(to: CGPoint(x: bx(100), y: 6)); p.addLine(to: CGPoint(x: bx(100), y: 110)) }
          .stroke(style: StrokeStyle(lineWidth: 1, dash: [3, 3])).foregroundStyle(.tertiary)
        Text("70").font(.system(size: 8)).foregroundStyle(.tertiary).position(x: bx(70), y: 118)
        Text("100%").font(.system(size: 8)).foregroundStyle(.tertiary).position(x: bx(100), y: 118)
        Text("130").font(.system(size: 8)).foregroundStyle(.tertiary).position(x: bx(130), y: 118)
        ForEach(Array(rows.enumerated()), id: \.offset) { i, r in
          Text(L(r.0)).font(.system(size: 10)).foregroundStyle(.secondary).position(x: 42, y: ys[i])
          Capsule().fill(r.3.opacity(0.88)).frame(width: max(3, bx(r.1) - x0), height: 15).position(x: x0 + (bx(r.1) - x0) / 2, y: ys[i])
          Text(String(format: "%.1f", r.2)).font(.system(size: 10, weight: .medium)).monospacedDigit().position(x: bx(r.1) + 22, y: ys[i])
        }
      }
    }.frame(height: 126)
  }
}

/// A circular 0–100 score ring with the value in the centre — drives the InBody Score card.
public struct ScoreRing: View {
  let score: Double; let color: Color
  public init(score: Double, color: Color) { self.score = score; self.color = color }
  public var body: some View {
    ZStack {
      Circle().stroke(Color.white.opacity(0.08), lineWidth: 11)
      Circle().trim(from: 0, to: min(1, max(0, score / 100)))
        .stroke(color, style: StrokeStyle(lineWidth: 11, lineCap: .round)).rotationEffect(.degrees(-90))
      VStack(spacing: 0) {
        Text("\(Int(score.rounded()))").font(.system(size: 30, weight: .bold, design: .rounded)).foregroundStyle(color)
        Text("/ 100").font(.caption2).foregroundStyle(.tertiary)
      }
    }.frame(width: 104, height: 104)
  }
}

/// Phase 7 — realistic front-view human silhouette (head/neck/torso/2 arms/2 legs as bezier regions), each limb
/// tinted by its L/R balance (green=balanced, amber=weaker side). Replaces the geometric capsule figure. Drawn with
/// Canvas in a 220×372 design space, scaled to fit. seg = [RA,LA,Trunk,RL,LL].
public struct RealisticBodyView: View {
  let seg: [Double]; let lean: Bool
  public init(seg: [Double], lean: Bool = true) { self.seg = seg; self.lean = lean }
  private static func legL() -> Path { var p = Path(); p.move(to: .init(x: 110, y: 200)); p.addCurve(to: .init(x: 102, y: 338), control1: .init(x: 108, y: 250), control2: .init(x: 104, y: 300)); p.addCurve(to: .init(x: 93, y: 356), control1: .init(x: 102, y: 350), control2: .init(x: 99, y: 356)); p.addCurve(to: .init(x: 85, y: 338), control1: .init(x: 86, y: 356), control2: .init(x: 84, y: 349)); p.addCurve(to: .init(x: 89, y: 200), control1: .init(x: 85, y: 295), control2: .init(x: 87, y: 248)); p.closeSubpath(); return p }
  private static func legR() -> Path { var p = Path(); p.move(to: .init(x: 110, y: 200)); p.addCurve(to: .init(x: 118, y: 338), control1: .init(x: 112, y: 250), control2: .init(x: 116, y: 300)); p.addCurve(to: .init(x: 127, y: 356), control1: .init(x: 118, y: 350), control2: .init(x: 121, y: 356)); p.addCurve(to: .init(x: 135, y: 338), control1: .init(x: 134, y: 356), control2: .init(x: 136, y: 349)); p.addCurve(to: .init(x: 131, y: 200), control1: .init(x: 135, y: 295), control2: .init(x: 133, y: 248)); p.closeSubpath(); return p }
  private static func armL() -> Path { var p = Path(); p.move(to: .init(x: 84, y: 80)); p.addCurve(to: .init(x: 55, y: 142), control1: .init(x: 68, y: 84), control2: .init(x: 59, y: 112)); p.addCurve(to: .init(x: 54, y: 210), control1: .init(x: 52, y: 170), control2: .init(x: 51, y: 192)); p.addCurve(to: .init(x: 68, y: 208), control1: .init(x: 59, y: 213), control2: .init(x: 64, y: 213)); p.addCurve(to: .init(x: 88, y: 120), control1: .init(x: 70, y: 185), control2: .init(x: 75, y: 150)); p.addCurve(to: .init(x: 84, y: 80), control1: .init(x: 93, y: 102), control2: .init(x: 95, y: 88)); p.closeSubpath(); return p }
  private static func armR() -> Path { var p = Path(); p.move(to: .init(x: 136, y: 80)); p.addCurve(to: .init(x: 165, y: 142), control1: .init(x: 152, y: 84), control2: .init(x: 161, y: 112)); p.addCurve(to: .init(x: 166, y: 210), control1: .init(x: 168, y: 170), control2: .init(x: 169, y: 192)); p.addCurve(to: .init(x: 152, y: 208), control1: .init(x: 161, y: 213), control2: .init(x: 156, y: 213)); p.addCurve(to: .init(x: 132, y: 120), control1: .init(x: 150, y: 185), control2: .init(x: 145, y: 150)); p.addCurve(to: .init(x: 136, y: 80), control1: .init(x: 127, y: 102), control2: .init(x: 125, y: 88)); p.closeSubpath(); return p }
  private static func torso() -> Path { var p = Path(); p.move(to: .init(x: 80, y: 76)); p.addCurve(to: .init(x: 140, y: 76), control1: .init(x: 90, y: 69), control2: .init(x: 130, y: 69)); p.addCurve(to: .init(x: 130, y: 152), control1: .init(x: 146, y: 100), control2: .init(x: 136, y: 128)); p.addCurve(to: .init(x: 136, y: 202), control1: .init(x: 128, y: 174), control2: .init(x: 132, y: 190)); p.addLine(to: .init(x: 84, y: 202)); p.addCurve(to: .init(x: 90, y: 152), control1: .init(x: 88, y: 190), control2: .init(x: 92, y: 174)); p.addCurve(to: .init(x: 80, y: 76), control1: .init(x: 84, y: 128), control2: .init(x: 74, y: 100)); p.closeSubpath(); return p }
  private static func neck() -> Path { var p = Path(); p.move(to: .init(x: 101, y: 55)); p.addQuadCurve(to: .init(x: 119, y: 55), control: .init(x: 110, y: 63)); p.addLine(to: .init(x: 121, y: 70)); p.addQuadCurve(to: .init(x: 99, y: 70), control: .init(x: 110, y: 76)); p.closeSubpath(); return p }
  public var body: some View {
    guard seg.count == 5 else { return AnyView(EmptyView()) }
    let (cRA, cLA) = segPair(seg[0], seg[1]); let (cRL, cLL) = segPair(seg[3], seg[4])
    let trunkC = (lean ? Brand.high : Brand.low).opacity(0.85)
    let headC = trunkC.opacity(0.55)
    return AnyView(Canvas { ctx, size in
      let s = min(size.width / 220, size.height / 372)
      ctx.scaleBy(x: s, y: s)
      ctx.fill(Self.legL(), with: .color(cLL)); ctx.fill(Self.legR(), with: .color(cRL))
      ctx.fill(Self.armL(), with: .color(cLA)); ctx.fill(Self.armR(), with: .color(cRA))
      ctx.fill(Self.torso(), with: .color(trunkC))
      ctx.fill(Self.neck(), with: .color(headC))
      ctx.fill(Path(ellipseIn: CGRect(x: 92, y: 12, width: 36, height: 44)), with: .color(headC))
    }.frame(width: 150, height: 253))
  }
}

/// Phase 8 — 6-axis body-profile radar (Renpho-style): current polygon vs a dashed target outline (80%).
public struct BodyRadarView: View {
  let axes: [BodyComposition.RadarAxis]
  public init(axes: [BodyComposition.RadarAxis]) { self.axes = axes }
  public var body: some View {
    GeometryReader { g in radar(in: g.size) }.frame(height: 210)
  }
  // Built outside the GeometryReader closure with explicit CGFloat/Double types: Swift 6.1 (Xcode 16) timed out
  // type-checking the inline version. Same geometry and drawing.
  private func radar(in size: CGSize) -> some View {
    let n = axes.count
    let cx: CGFloat = size.width / 2, cy: CGFloat = size.height / 2
    let R: CGFloat = min(cx, cy) - 28
    let pt: (Int, Double) -> CGPoint = { i, f in
      let a: Double = -Double.pi / 2 + 2 * Double.pi * Double(i) / Double(max(1, n))
      let r: Double = Double(R) * f
      return CGPoint(x: Double(cx) + r * cos(a), y: Double(cy) + r * sin(a))
    }
    let poly: (@escaping (Int) -> Double) -> Path = { f in Path { p in for i in 0..<n { let q = pt(i, f(i)); if i == 0 { p.move(to: q) } else { p.addLine(to: q) } }; p.closeSubpath() } }
    return ZStack {
      poly { _ in 1.0 }.stroke(Color.secondary.opacity(0.25), lineWidth: 1)
      poly { _ in 0.5 }.stroke(Color.secondary.opacity(0.15), lineWidth: 0.7)
      ForEach(0..<n, id: \.self) { i in Path { p in p.move(to: CGPoint(x: cx, y: cy)); p.addLine(to: pt(i, 1)) }.stroke(Color.secondary.opacity(0.15), lineWidth: 0.6) }
      poly { _ in 0.8 }.stroke(Color.secondary.opacity(0.5), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
      poly { i in axes[i].score / 100 }.fill(Brand.high.opacity(0.18))
      poly { i in axes[i].score / 100 }.stroke(Brand.high, lineWidth: 1.6)
      ForEach(0..<n, id: \.self) { i in
        Text(L(axes[i].label)).font(.system(size: 9)).foregroundStyle(.secondary).position(pt(i, 1.18))
      }
    }
  }
}

/// Phase 9 — stacked "what you're made of" bar (ICW + ECW + Protein + Minerals + Fat), components in kg/L.
public struct MakeupBar: View {
  let comps: [(String, Double, Color)]
  public init(comps: [(String, Double, Color)]) { self.comps = comps }
  public var body: some View {
    let total = max(0.001, comps.reduce(0) { $0 + $1.1 })
    return VStack(alignment: .leading, spacing: 7) {
      GeometryReader { g in
        HStack(spacing: 0) { ForEach(Array(comps.enumerated()), id: \.offset) { _, c in Rectangle().fill(c.2).frame(width: g.size.width * c.1 / total) } }
      }.frame(height: 28).clipShape(RoundedRectangle(cornerRadius: 6))
      FlowLegend(items: comps.map { ($0.0, $0.1, $0.2) })
    }
  }
}
struct FlowLegend: View {
  let items: [(String, Double, Color)]
  var body: some View {
    HStack(spacing: 12) {
      ForEach(Array(items.enumerated()), id: \.offset) { _, it in
        HStack(spacing: 4) {
          Circle().fill(it.2).frame(width: 8, height: 8)
          Text("\(L(it.0)) \(String(format: "%.1f", it.1))").font(.system(size: 10)).foregroundStyle(.secondary)
        }
      }
    }
  }
}

/// Phase 9 — ICW vs ECW donut (cellular water). ECW share rising toward/over the upper band hints at fluid retention.
public struct WaterDonut: View {
  let icw: Double; let ecw: Double; let ecwTbw: Double?
  public init(icw: Double, ecw: Double, ecwTbw: Double?) { self.icw = icw; self.ecw = ecw; self.ecwTbw = ecwTbw }
  public var body: some View {
    let total = max(0.001, icw + ecw), ecwFrac = ecw / total
    return ZStack {
      Circle().trim(from: 0, to: 1 - ecwFrac).stroke(Brand.accent.opacity(0.85), lineWidth: 12).rotationEffect(.degrees(-90))
      Circle().trim(from: 1 - ecwFrac, to: 1).stroke(Brand.accent.opacity(0.4), lineWidth: 12).rotationEffect(.degrees(-90))
      VStack(spacing: 0) {
        Text(ecwTbw.map { String(format: "%.3f", $0) } ?? "--").font(.caption.weight(.semibold)).monospacedDigit()
        Text("ECW/TBW").font(.system(size: 8)).foregroundStyle(.secondary)
      }
    }.frame(width: 84, height: 84)
  }
}

/// Phase 8 — body-fat (or any) trend with a shaded GOAL band + the latest point highlighted when inside it.
public struct GoalZoneTrendView: View {
  let title: String; let points: [Double]; let goalLo: Double; let goalHi: Double; let tint: Color
  public init(title: String, points: [Double], goalLo: Double, goalHi: Double, tint: Color = Brand.low) {
    self.title = title; self.points = points; self.goalLo = goalLo; self.goalHi = goalHi; self.tint = tint
  }
  public var body: some View {
    let last = points.last ?? 0
    let inZone = last >= goalLo && last <= goalHi
    return VStack(alignment: .leading, spacing: 8) {
      HStack { Text(L(title)).font(.caption).foregroundStyle(.secondary); Spacer()
        Text(String(format: L("goal %.0f–%.0f"), goalLo, goalHi)).font(.system(size: 10)).foregroundStyle(Brand.high) }
      Chart {
        ForEach(Array(points.enumerated()), id: \.offset) { i, _ in
          AreaMark(x: .value("t", i), yStart: .value("lo", goalLo), yEnd: .value("hi", goalHi)).foregroundStyle(Brand.high.opacity(0.12))
        }
        ForEach(Array(points.enumerated()), id: \.offset) { i, v in
          LineMark(x: .value("t", i), y: .value("v", v)).foregroundStyle(tint).interpolationMethod(.catmullRom)
        }
        if let l = points.indices.last {
          PointMark(x: .value("t", l), y: .value("v", last)).foregroundStyle(inZone ? Brand.high : tint).symbolSize(80)
        }
      }.frame(height: 110).chartXAxis(.hidden)
    }
  }
}

/// Grouped vertical bars comparing ONE body-comp metric across the last few scans (oldest → newest).
/// The y-axis is zoomed to the data range (not 0-based) so small scan-to-scan changes (±0.5%) are clearly
/// visible; each bar is labelled with its value + date, the newest bar is highlighted, and a "vs oldest"
/// Δ tag (green/red by whether the direction is good) summarises the trend across the shown scans.
public struct ScanCompareBars: View {
  let title: String
  let entries: [(date: String, value: Double)]   // oldest → newest
  let unit: String
  let higherBetter: Bool?
  public init(title: String, entries: [(date: String, value: Double)], unit: String, higherBetter: Bool?) {
    self.title = title; self.entries = entries; self.unit = unit; self.higherBetter = higherBetter
  }
  public var body: some View {
    let vals = entries.map { $0.value }
    let lo = vals.min() ?? 0, hi = vals.max() ?? 1
    let pad = max((hi - lo) * 0.35, 0.4)
    let dMin = lo - pad, span = max((hi + pad) - (lo - pad), 0.0001)
    let barH: CGFloat = 64
    return VStack(alignment: .leading, spacing: 8) {
      HStack {
        Text(L(title)).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
        Spacer()
        if let f = entries.first?.value, let l = entries.last?.value, abs(l - f) >= 0.1 {
          let d = l - f
          let col: Color = higherBetter.map { (d > 0) == $0 ? Brand.high : Brand.low } ?? Color.secondary
          Text((d >= 0 ? "▲ " : "▼ ") + String(format: "%.1f\(unit)", abs(d)) + " " + L("vs oldest"))
            .font(.caption2.weight(.semibold)).foregroundStyle(col)
        }
      }
      HStack(alignment: .bottom, spacing: 14) {
        ForEach(entries.indices, id: \.self) { i in
          let e = entries[i]
          let frac = (e.value - dMin) / span
          let newest = i == entries.count - 1
          VStack(spacing: 5) {
            Text(String(format: "%.1f", e.value)).font(.system(size: 10, weight: .semibold)).monospacedDigit()
              .foregroundStyle(newest ? .primary : .secondary)
            ZStack(alignment: .bottom) {
              RoundedRectangle(cornerRadius: 5).fill(Color.white.opacity(0.06)).frame(width: 30, height: barH)
              RoundedRectangle(cornerRadius: 5).fill(newest ? Brand.accent : Brand.accent.opacity(0.32))
                .frame(width: 30, height: max(7, barH * CGFloat(frac)))
            }
            Text(e.date).font(.system(size: 9)).foregroundStyle(newest ? .secondary : .tertiary)
          }.frame(maxWidth: .infinity)
        }
      }
    }
  }
}

/// U2 — signal-quality strip (real SQI lands in U7; renders a quality timeline when values are provided).
public struct SQIStrip: View {
  let quality: [Double]
  public init(quality: [Double]) { self.quality = quality }
  public var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      Text("Signal quality").font(.caption).foregroundStyle(.secondary)
      GeometryReader { geo in
        HStack(spacing: 1) {
          ForEach(quality.indices, id: \.self) { i in Rectangle().fill(Brand.sqi(quality[i])) }
        }
      }.frame(height: 10).clipShape(RoundedRectangle(cornerRadius: 3))
    }
  }
}
