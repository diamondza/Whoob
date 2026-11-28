import SwiftUI
import WhoopCore
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// Brand CI — Apple "Liquid Glass" (frosted translucent material) over a NOOP-style near-black canvas.
/// Iconography is SF Symbols only (no emoji). Colorblind-safe accents.
public enum Brand {
  public static let bg        = Color.black
  // Canvas = near-black gradient, lightly tinted with the chosen accent so the whole app reads as one set.
  // Kept dark (top blends ~18% of the accent over a dark base, bottom ~10% → fades darker) for legibility.
  public static var canvasTop: Color { tintedCanvas(base: (0.06, 0.07, 0.09), t: 0.18) }
  public static var canvasBot: Color { tintedCanvas(base: (0.02, 0.02, 0.03), t: 0.10) }
  private static func tintedCanvas(base: (Double, Double, Double), t: Double) -> Color {
    let a = accentColor
    return Color(red: base.0 * (1 - t) + a.r * t, green: base.1 * (1 - t) + a.g * t, blue: base.2 * (1 - t) + a.b * t)
  }
  /// Primary/accent color (icons, lines, rings, tints). User-selectable in Settings → Theme color
  /// (presets OR a custom shade picker). Mirrored from `WhoopBLE.setAccent`, persisted. Defaults to mint/teal.
  public static var accentColor: AccentColor = .saved
  public static var accent: Color { accentColor.color }
  public static let track     = Color.white.opacity(0.10)                    // ring/dial unfilled
  public static let hairline  = Color.white.opacity(0.08)

  public static let high = Color(red: 0.28, green: 0.85, blue: 0.46)   // green
  public static let mid  = Color(red: 0.98, green: 0.78, blue: 0.30)   // amber
  public static let low  = Color(red: 0.96, green: 0.35, blue: 0.42)   // red
  public static let strain = Color(red: 0.36, green: 0.62, blue: 0.96) // blue
  public static let zone: [Color] = [Color.gray, high, mid, Color.orange, low]

  // Sleep-stage palette (clinical convention: blues deepen with sleep depth, warm for wake). Indexed by the
  // hypnogram code 0=Deep 1=Light 2=REM 3=Wake. REM kept teal (close to the brand accent), Wake warm coral.
  public static let sleepDeep  = Color(red: 0.05, green: 0.27, blue: 0.49)   // #0C447C dark blue
  public static let sleepLight = Color(red: 0.22, green: 0.54, blue: 0.87)   // #378ADD mid blue
  public static let sleepREM   = Color(red: 0.11, green: 0.62, blue: 0.46)   // #1D9E75 teal
  public static let sleepWake  = Color(red: 0.85, green: 0.35, blue: 0.19)   // #D85A30 coral
  public static let sleepStage: [Color] = [sleepDeep, sleepLight, sleepREM, sleepWake]
  public static let sleepHR    = Color(red: 0.94, green: 0.62, blue: 0.15)   // #EF9F27 amber — HR overlay

  /// Recovery band color (WHOOP-style ≥67 / ≥34 / else); nil → muted.
  public static func recovery(_ v: Double?) -> Color {
    guard let v = v else { return Color.gray.opacity(0.5) }
    return v >= 67 ? high : (v >= 34 ? mid : low)
  }
  public static func severity(_ s: WhoopCore.Alert.Severity) -> Color {
    s == .warn ? low : (s == .watch ? mid : accent)
  }
  /// Signal-quality dot color.
  public static func sqi(_ q: Double) -> Color { q >= 0.8 ? high : (q >= 0.5 ? mid : low) }
}

/// A theme accent as raw RGB — the source of truth (lets the user pick a preset OR any custom shade).
/// Hashable so it can key the theme re-render `.id(...)`; Codable/persisted as "r,g,b".
public struct AccentColor: Hashable, Codable, Sendable {
  public var r: Double, g: Double, b: Double
  public init(r: Double, g: Double, b: Double) { self.r = r; self.g = g; self.b = b }
  public var color: Color { Color(red: r, green: g, blue: b) }

  /// Build from a SwiftUI Color (the custom shade picker) — extracts sRGB components per platform.
  public init(_ c: Color) {
    #if canImport(UIKit)
    var rr: CGFloat = 0, gg: CGFloat = 0, bb: CGFloat = 0, aa: CGFloat = 0
    UIColor(c).getRed(&rr, green: &gg, blue: &bb, alpha: &aa)
    self.init(r: Double(rr), g: Double(gg), b: Double(bb))
    #elseif canImport(AppKit)
    let ns = NSColor(c).usingColorSpace(.sRGB) ?? NSColor(red: 0.42, green: 0.86, blue: 0.80, alpha: 1)
    self.init(r: Double(ns.redComponent), g: Double(ns.greenComponent), b: Double(ns.blueComponent))
    #else
    self.init(r: 0.42, g: 0.86, b: 0.80)
    #endif
  }

  /// Approximate equality (custom picks land near, not exactly on, a preset) — used to highlight a matching swatch.
  public func matches(_ o: AccentColor) -> Bool {
    abs(r - o.r) < 0.02 && abs(g - o.g) < 0.02 && abs(b - o.b) < 0.02
  }

  private static var storeKey: String { "theme_accent_rgb_\(WhoopBLE.activeAccountID)" }   // per-account
  private static let globalKey = "theme_accent_rgb"   // pre-account global (Account 1 fallback)
  private static let legacyKey = "theme_accent"       // pre-custom: an AccentTheme rawValue
  public static var saved: AccentColor {
    for key in [storeKey, globalKey] {                // scoped first, then the pre-account global
      if let s = UserDefaults.standard.string(forKey: key) {
        let p = s.split(separator: ",").compactMap { Double($0) }
        if p.count == 3 { return AccentColor(r: p[0], g: p[1], b: p[2]) }
      }
    }
    if let legacy = UserDefaults.standard.string(forKey: legacyKey), let t = AccentTheme(rawValue: legacy) {
      return t.accentColor
    }
    return AccentTheme.teal.accentColor
  }
  public func persist() { UserDefaults.standard.set("\(r),\(g),\(b)", forKey: AccentColor.storeKey) }
}

/// Built-in accent presets (quick-pick swatches). The stored value is an `AccentColor`; a preset just sets it.
public enum AccentTheme: String, CaseIterable, Identifiable, Sendable {
  case teal, mint, green, lime, gold, amber, orange, red, rose, pink,
       magenta, purple, lavender, indigo, blue, sky, cyan, slate, graphite, silver

  public var id: String { rawValue }

  /// Accent RGB (0...1).
  public var rgb: (r: Double, g: Double, b: Double) {
    switch self {
    case .teal:     return (0.42, 0.86, 0.80)   // original mint/teal
    case .mint:     return (0.55, 0.92, 0.72)
    case .green:    return (0.34, 0.85, 0.50)
    case .lime:     return (0.72, 0.89, 0.33)
    case .gold:     return (0.98, 0.82, 0.30)
    case .amber:    return (1.00, 0.75, 0.21)
    case .orange:   return (0.99, 0.62, 0.25)
    case .red:      return (0.96, 0.42, 0.42)
    case .rose:     return (0.98, 0.52, 0.58)
    case .pink:     return (0.96, 0.45, 0.74)
    case .magenta:  return (0.86, 0.38, 0.90)
    case .purple:   return (0.66, 0.51, 0.96)
    case .lavender: return (0.73, 0.69, 0.99)
    case .indigo:   return (0.48, 0.54, 0.98)
    case .blue:     return (0.36, 0.62, 0.96)
    case .sky:      return (0.40, 0.74, 0.99)
    case .cyan:     return (0.30, 0.80, 0.95)
    case .slate:    return (0.52, 0.60, 0.72)
    case .graphite: return (0.60, 0.64, 0.70)
    case .silver:   return (0.80, 0.82, 0.86)
    }
  }
  public var accentColor: AccentColor { AccentColor(r: rgb.r, g: rgb.g, b: rgb.b) }
  public var color: Color { accentColor.color }

  /// English label (pass through `L()` for the localized name).
  public var label: String {
    switch self {
    case .teal: return "Teal"; case .mint: return "Mint"; case .green: return "Green"
    case .lime: return "Lime"; case .gold: return "Gold"; case .amber: return "Amber"
    case .orange: return "Orange"; case .red: return "Red"; case .rose: return "Rose"
    case .pink: return "Pink"; case .magenta: return "Magenta"; case .purple: return "Purple"
    case .lavender: return "Lavender"; case .indigo: return "Indigo"; case .blue: return "Blue"
    case .sky: return "Sky"; case .cyan: return "Cyan"; case .slate: return "Slate"
    case .graphite: return "Graphite"; case .silver: return "Silver"
    }
  }
}

/// SF Symbol names used across the UI (no emoji anywhere).
public enum Sym {
  public static let today = "square.grid.2x2", vitals = "waveform.path.ecg",
    trends = "chart.xyaxis.line", coach = "sparkles", settings = "gearshape"
  public static let heart = "heart.fill", hrv = "waveform.path.ecg.rectangle", rhr = "bed.double.fill",
    temp = "thermometer.medium", resp = "lungs.fill", spo2 = "drop.fill", stress = "bolt.heart",
    strainIcon = "flame.fill", recovery = "arrow.triangle.2.circlepath", readiness = "checkmark.seal.fill",
    sleep = "moon.stars.fill", steps = "figure.walk", calories = "flame", vo2 = "lungs",
    fitness = "chart.line.uptrend.xyaxis", workout = "figure.run", alarm = "alarm.fill",
    bolt = "bolt.fill", clock = "clock.fill", chevron = "chevron.right"
}

public extension View {
  /// Liquid-Glass card: frosted translucent material + hairline + soft depth.
  func glassCard(_ radius: CGFloat = 22, padding: CGFloat = 16) -> some View {
    self.padding(padding)
      .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
      .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(Brand.hairline, lineWidth: 1))
      .shadow(color: .black.opacity(0.35), radius: 12, y: 6)
  }
  /// The app canvas — NOOP near-black vertical gradient.
  func brandCanvas() -> some View {
    self.background(
      LinearGradient(colors: [Brand.canvasTop, Brand.canvasBot], startPoint: .top, endPoint: .bottom)
        .ignoresSafeArea()
    )
  }
}

/// Section header: SF Symbol + title (no emoji).
public struct SectionHeader: View {
  let icon: String, title: String
  public init(_ icon: String, _ title: String) { self.icon = icon; self.title = title }
  public var body: some View {
    HStack(spacing: 8) {
      Image(systemName: icon).font(.subheadline.weight(.semibold)).foregroundStyle(Brand.accent)
      Text(L(title)).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
      Spacer()
    }
  }
}
