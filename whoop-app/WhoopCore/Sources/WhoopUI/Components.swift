import SwiftUI
import Charts
import WhoopCore

/// Rolling trend point for charts.
public struct HRVPoint: Identifiable, Equatable { public let id: Int; public let rmssd: Double
  public init(id: Int, rmssd: Double) { self.id = id; self.rmssd = rmssd } }

// MARK: - Sparkline (axis-less mini line)
public struct Sparkline: View {
  let values: [Double]; var tint: Color = Brand.accent
  public init(values: [Double], tint: Color = Brand.accent) { self.values = values; self.tint = tint }
  public var body: some View {
    GeometryReader { geo in
      let pts = values.enumerated()
      let lo = values.min() ?? 0, hi = values.max() ?? 1, span = max(hi - lo, 0.0001)
      Path { p in
        for (i, v) in pts {
          let x = values.count <= 1 ? 0 : geo.size.width * CGFloat(i) / CGFloat(values.count - 1)
          let y = geo.size.height * (1 - CGFloat((v - lo) / span))
          i == 0 ? p.move(to: .init(x: x, y: y)) : p.addLine(to: .init(x: x, y: y))
        }
      }.stroke(tint, style: .init(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
    }
  }
}

// MARK: - Ring (Recovery) / Dial (Strain) / Gauge (Stress)
public struct BrandRing: View {
  let value: Double?; let label: String; let showValue: Bool
  public init(value: Double?, label: String = "Recovery", showValue: Bool = true) {
    self.value = value; self.label = label; self.showValue = showValue
  }
  public var body: some View {
    ZStack {
      Circle().stroke(Brand.track, lineWidth: 12)
      Circle().trim(from: 0, to: (value ?? 0) / 100)
        .stroke(Brand.recovery(value), style: .init(lineWidth: 12, lineCap: .round))
        .rotationEffect(.degrees(-90))
      if showValue {                                   // hidden when a lock overlay takes the center (avoids "--" clash)
        VStack(spacing: 1) {
          Text(value.map { "\(Int($0))" } ?? "--").font(.system(size: 34, weight: .bold, design: .rounded))
          Text(label).font(.caption2).foregroundStyle(.secondary)
        }
      }
    }.frame(width: 140, height: 140)
  }
}
public struct BrandDial: View {
  let value: Double?; let maxValue: Double; let label: String
  public init(value: Double?, maxValue: Double = 21, label: String = "Strain") {
    self.value = value; self.maxValue = maxValue; self.label = label }
  public var body: some View {
    ZStack {
      Circle().trim(from: 0, to: 0.75).stroke(Brand.track, style: .init(lineWidth: 12, lineCap: .round))
        .rotationEffect(.degrees(135))
      Circle().trim(from: 0, to: 0.75 * min(1, (value ?? 0) / maxValue))
        .stroke(Brand.strain, style: .init(lineWidth: 12, lineCap: .round)).rotationEffect(.degrees(135))
      VStack(spacing: 1) {
        Text(value.map { String(format: "%.1f", $0) } ?? "--").font(.system(size: 30, weight: .bold, design: .rounded))
        Text(label).font(.caption2).foregroundStyle(.secondary)
      }
    }.frame(width: 140, height: 140)
  }
}
public struct MiniGauge: View {                   // 0...1 (e.g. stress)
  let fraction: Double; let tint: Color
  public init(fraction: Double, tint: Color = Brand.accent) { self.fraction = fraction; self.tint = tint }
  public var body: some View {
    ZStack {
      Circle().trim(from: 0, to: 0.5).stroke(Brand.track, style: .init(lineWidth: 8, lineCap: .round)).rotationEffect(.degrees(180))
      Circle().trim(from: 0, to: 0.5 * min(1, max(0, fraction))).stroke(tint, style: .init(lineWidth: 8, lineCap: .round)).rotationEffect(.degrees(180))
    }.frame(width: 54, height: 54)
  }
}

// MARK: - Status pill
public struct StatusPill: View {
  let status: String
  public init(_ status: String) { self.status = status }
  var ok: Bool { status == "streaming" }
  public var body: some View {
    HStack(spacing: 6) {
      Circle().fill(ok ? Brand.high : Brand.mid).frame(width: 7, height: 7)
      Text(L(status)).font(.caption2.weight(.medium)).foregroundStyle(.secondary)
    }
    .padding(.horizontal, 10).padding(.vertical, 5)
    .background(.ultraThinMaterial, in: Capsule()).overlay(Capsule().strokeBorder(Brand.hairline))
  }
}

// MARK: - Metric chip (Today vitals strip) — icon, value, sparkline, baseline + SQI dots
public struct MetricChip: View {
  let icon: String, label: String, value: String
  var spark: [Double]? = nil, baseline: Int? = nil, sqi: Double? = nil   // baseline: -1 below / 0 in / 1 above
  public init(icon: String, label: String, value: String, spark: [Double]? = nil, baseline: Int? = nil, sqi: Double? = nil) {
    self.icon = icon; self.label = label; self.value = value; self.spark = spark; self.baseline = baseline; self.sqi = sqi }
  public var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack(spacing: 5) {
        Image(systemName: icon).font(.caption2).foregroundStyle(Brand.accent)
        Text(L(label)).font(.caption2).foregroundStyle(.secondary)
        Spacer(minLength: 0)
        if let q = sqi { Circle().fill(Brand.sqi(q)).frame(width: 6, height: 6) }
      }
      Text(value).font(.system(.title3, design: .rounded).weight(.semibold))
      if let s = spark, s.count > 1 { Sparkline(values: s).frame(height: 18) }
      else { Spacer().frame(height: 18) }
      if let b = baseline {
        HStack(spacing: 4) {
          Image(systemName: b > 0 ? "arrow.up.right" : (b < 0 ? "arrow.down.right" : "arrow.right"))
            .font(.system(size: 8, weight: .bold))
          Text(b > 0 ? "above" : (b < 0 ? "below" : "in range")).font(.system(size: 9))
        }.foregroundStyle(b == 0 ? Color.secondary : (b > 0 ? Brand.high : Brand.mid))
      }
    }
    .frame(width: 116, height: 86, alignment: .topLeading).glassCard(18, padding: 12)   // fixed height → all chips equal size
  }
}

// MARK: - Metric row (Vitals list) — icon, label, value, optional spark, chevron
public struct MetricRow: View {
  let icon: String, label: String, value: String; var spark: [Double]? = nil; var sqi: Double? = nil
  public init(icon: String, label: String, value: String, spark: [Double]? = nil, sqi: Double? = nil) {
    self.icon = icon; self.label = label; self.value = value; self.spark = spark; self.sqi = sqi }
  public var body: some View {
    HStack(spacing: 12) {
      Image(systemName: icon).font(.body).foregroundStyle(Brand.accent).frame(width: 24)
      Text(L(label)).foregroundStyle(.primary)
      Spacer()
      if let s = spark, s.count > 1 { Sparkline(values: s).frame(width: 56, height: 18) }
      if let q = sqi { Circle().fill(Brand.sqi(q)).frame(width: 6, height: 6) }
      lockAwareValue.font(.system(.body, design: .rounded).weight(.semibold)).monospacedDigit()
      Image(systemName: Sym.chevron).font(.caption2).foregroundStyle(.tertiary)
    }.padding(.vertical, 10).padding(.horizontal, 14)
  }
  // Warm-up gates pass the value prefixed with a "🔒 " sentinel; render that as a real SF Symbol lock, not the emoji.
  private var lockAwareValue: Text {
    let lock = "🔒 "
    guard value.hasPrefix(lock) else { return Text(value) }
    return Text("\(Image(systemName: "lock.fill")) \(String(value.dropFirst(lock.count)))")
  }
}

// MARK: - Zone bar (TIR)
public struct ZoneBarView: View {
  let minutes: [Double]
  public init(minutes: [Double]) { self.minutes = minutes }
  let names = ["Z1", "Z2", "Z3", "Z4", "Z5"]
  public var body: some View {
    let total = max(minutes.reduce(0, +), 0.01)
    VStack(alignment: .leading, spacing: 6) {
      ForEach(0..<5, id: \.self) { i in
        let v = i < minutes.count ? minutes[i] : 0   // some persisted sessions/records carry <5 zone buckets — never index out of bounds
        HStack(spacing: 8) {
          Text(names[i]).font(.caption2).foregroundStyle(.secondary).frame(width: 22, alignment: .leading)
          GeometryReader { geo in
            Capsule().fill(Brand.zone[i]).frame(width: max(3, geo.size.width * v / total))
          }.frame(height: 10)
          Text(String(format: "%.0fm", v)).font(.caption2).monospacedDigit().foregroundStyle(.secondary).frame(width: 34, alignment: .trailing)
        }
      }
    }
  }
}

// MARK: - Contributor bars (signed, centered at 0)
public struct ContribBars: View {
  let items: [(String, Double)]
  public init(items: [(String, Double)]) { self.items = items }
  public var body: some View {
    let mx = max(items.map { abs($0.1) }.max() ?? 1, 0.0001)
    VStack(alignment: .leading, spacing: 8) {
      ForEach(items.indices, id: \.self) { i in
        let (label, v) = items[i]
        HStack(spacing: 8) {
          Text(label).font(.caption2).foregroundStyle(.secondary).frame(width: 64, alignment: .leading)
          GeometryReader { geo in
            let half = geo.size.width / 2
            Rectangle().fill(Brand.hairline).frame(width: 1).offset(x: half)        // zero line
            Capsule().fill(v >= 0 ? Brand.high : Brand.low)
              .frame(width: half * CGFloat(abs(v) / mx))
              .offset(x: v >= 0 ? half : half - half * CGFloat(abs(v) / mx))
          }.frame(height: 12)
        }
      }
    }
  }
}

// MARK: - Trend chart (time + baseline band) with D/W/M/Y range
public enum TimeRange: String, CaseIterable, Identifiable { case D, W, M, Y; public var id: String { rawValue } }
public struct TrendChartView: View {
  let title: String; let points: [Double]; var band: (lo: Double, hi: Double)? = nil; var tint: Color = Brand.accent
  @State private var range: TimeRange = .W
  public init(title: String, points: [Double], band: (lo: Double, hi: Double)? = nil, tint: Color = Brand.accent) {
    self.title = title; self.points = points; self.band = band; self.tint = tint }
  /// Downsample `p` to ~`target` points by averaging consecutive buckets. This is what makes D/W/M/Y visibly
  /// RESHAPE the line even with only weeks of daily history: each range targets a different point count, so the
  /// curve always changes (D = full daily detail → Y = heavily smoothed long-range trend). Proportional (not
  /// fixed calendar buckets) precisely because a fixed "30-day month" bucket collapses to nothing on short data.
  private func downsample(_ p: [Double], target: Int) -> [Double] {
    let n = p.count
    guard target >= 2, n > target else { return p }
    var out: [Double] = []
    for k in 0..<target {
      let lo = k * n / target, hi = (k + 1) * n / target
      let s = p[lo..<Swift.max(lo + 1, hi)]
      out.append(s.reduce(0, +) / Double(s.count))
    }
    return out
  }
  private var shown: [Double] {
    let n = points.count
    guard n > 3 else { return points }
    switch range {
    case .D: return points                                                  // finest — every day
    case .W: return downsample(points, target: Swift.max(2, (n + 1) / 2))   // ~½ as many points (weekly-ish)
    case .M: return downsample(points, target: Swift.max(2, (n + 2) / 3))   // ~⅓ (monthly-ish)
    case .Y: return downsample(points, target: Swift.max(2, (n + 5) / 6))   // ~⅙ (long-range trend)
    }
  }
  private var rangeLabel: String {
    switch range {
    case .D: return L("Daily detail")
    case .W: return L("Weekly trend")
    case .M: return L("Monthly trend")
    case .Y: return L("Long-range trend")
    }
  }
  public var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack {
        Text(title).font(.caption).foregroundStyle(.secondary); Spacer()
        Picker("", selection: $range) { ForEach(TimeRange.allCases) { Text($0.rawValue).tag($0) } }
          .pickerStyle(.segmented).frame(width: 160)
      }
      Chart {
        if let b = band {
          RectangleMark(yStart: .value("lo", b.lo), yEnd: .value("hi", b.hi))
            .foregroundStyle(tint.opacity(0.12))
        }
        ForEach(Array(shown.enumerated()), id: \.offset) { i, v in
          LineMark(x: .value("t", i), y: .value("v", v)).foregroundStyle(tint).interpolationMethod(.catmullRom)
        }
      }.frame(height: 150).chartXAxis(.hidden)
      Text(String(format: L("%@ · %d points"), rangeLabel, shown.count))
        .font(.caption2).foregroundStyle(.tertiary)
    }
  }
}

// MARK: - Alert banner (severity-colored, SF Symbol icons)
public struct AlertBannerView: View {
  let alerts: [WhoopCore.Alert]
  public init(alerts: [WhoopCore.Alert]) { self.alerts = alerts }
  func icon(_ id: String) -> String {
    switch id { case "illness": return "cross.case.fill"; case "overreaching": return "exclamationmark.triangle.fill"
    case "optimal_train": return "bolt.fill"; case "sleep_debt": return "moon.zzz.fill"
    case "detraining": return "arrow.down.right"; default: return "info.circle.fill" } }
  public var body: some View {
    if !alerts.isEmpty {
      VStack(spacing: 8) {
        ForEach(alerts, id: \.id) { a in
          HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon(a.id)).font(.callout).foregroundStyle(Brand.severity(a.severity))
            Text(a.message).font(.caption).foregroundStyle(.primary)
            Spacer(minLength: 0)
          }
        }
      }.glassCard(18)
    }
  }
}

// MARK: - Stat row (min/max/avg/cv)
public struct StatRow: View {
  let stats: [(String, String)]
  public init(stats: [(String, String)]) { self.stats = stats }
  public var body: some View {
    HStack {
      ForEach(stats.indices, id: \.self) { i in
        VStack(spacing: 2) {
          Text(stats[i].1).font(.system(.subheadline, design: .rounded).weight(.semibold)).monospacedDigit()
          Text(stats[i].0).font(.caption2).foregroundStyle(.secondary)
        }.frame(maxWidth: .infinity)
      }
    }
  }
}

// MARK: - Insight card (icon + narrative)
public struct InsightCard: View {
  let icon: String, text: String
  public init(icon: String, text: String) { self.icon = icon; self.text = text }
  public var body: some View {
    HStack(alignment: .top, spacing: 10) {
      Image(systemName: icon).font(.callout).foregroundStyle(Brand.accent)
      Text(text).font(.callout).foregroundStyle(.primary); Spacer(minLength: 0)
    }.glassCard(18)
  }
}

// MARK: - Sleep stage bar (CAT)
public struct StageBar: View {
  let deep: Int, rem: Int, light: Int, wake: Int
  public init(deep: Int, rem: Int, light: Int, wake: Int) { self.deep = deep; self.rem = rem; self.light = light; self.wake = wake }
  public var body: some View {
    let tot = max(deep + rem + light + wake, 1)
    VStack(alignment: .leading, spacing: 6) {
      GeometryReader { geo in
        HStack(spacing: 2) {
          seg(geo, deep, tot, .indigo); seg(geo, rem, tot, Brand.strain); seg(geo, light, tot, Brand.accent.opacity(0.7)); seg(geo, wake, tot, .gray)
        }
      }.frame(height: 14)
      HStack(spacing: 12) {
        legend("Deep", deep, .indigo); legend("REM", rem, Brand.strain); legend("Light", light, Brand.accent.opacity(0.7)); legend("Wake", wake, .gray)
      }.font(.caption2).foregroundStyle(.secondary)
    }
  }
  func seg(_ g: GeometryProxy, _ n: Int, _ tot: Int, _ c: Color) -> some View {
    RoundedRectangle(cornerRadius: 3).fill(c).frame(width: g.size.width * CGFloat(n) / CGFloat(tot))
  }
  func legend(_ t: String, _ m: Int, _ c: Color) -> some View {
    HStack(spacing: 4) { Circle().fill(c).frame(width: 6, height: 6); Text("\(t) \(m)m") }
  }
}
