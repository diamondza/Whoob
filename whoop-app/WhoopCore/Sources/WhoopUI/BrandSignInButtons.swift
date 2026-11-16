import SwiftUI

// Brand-compliant sign-in buttons (one reusable stack used by the gate sheet, onboarding, and Settings) per
// Apple's HIG and Google's Sign-in branding guidelines. All three are CUSTOM so the typography (font, size,
// weight) is identical across them — the native `SignInWithAppleButton` couldn't be matched to the others.
//  • Apple  → white button, official Apple logo glyph (`applelogo`), "Sign in with Apple" (an approved title),
//             black-on-white — instantly identifiable as Sign in with Apple (App Review allows custom buttons).
//  • Google → white (light-theme) button with the OFFICIAL 4-colour "G" logo (vendored below as the exact
//             official SVG paths — Google forbids monochrome / altered logos).
//  • "This device only" → a neutral GHOST button so the two branded options visually lead.
//  All content centered via `.frame(maxWidth: .infinity)` (default .center alignment).

/// Minimal SVG path-data → SwiftUI `Path` parser (M m L l H h V v C c S s Z z). Enough to render the official
/// Google "G" exactly from its published path strings — no asset-catalog edits, no approximation.
enum SVGPath {
  static func parse(_ d: String) -> Path {
    var p = Path()
    let s = Array(d)
    var i = 0
    var cmd: Character = " "
    var cur = CGPoint.zero, start = CGPoint.zero
    var lastCtrl: CGPoint? = nil

    func skipSep() { while i < s.count, s[i] == " " || s[i] == "," || s[i] == "\n" || s[i] == "\t" { i += 1 } }
    func readNum() -> CGFloat {
      skipSep()
      let begin = i
      if i < s.count, s[i] == "+" || s[i] == "-" { i += 1 }
      var dot = false
      while i < s.count {
        let c = s[i]
        if c.isNumber { i += 1 }
        else if c == ".", !dot { dot = true; i += 1 }
        else { break }
      }
      return CGFloat(Double(String(s[begin..<i])) ?? 0)
    }
    func abs(_ x: CGFloat, _ y: CGFloat, _ rel: Bool) -> CGPoint {
      rel ? CGPoint(x: cur.x + x, y: cur.y + y) : CGPoint(x: x, y: y)
    }

    while i < s.count {
      skipSep()
      guard i < s.count else { break }
      if s[i].isLetter { cmd = s[i]; i += 1 }       // else: implicit repeat of the previous command
      let rel = cmd.isLowercase
      switch Character(cmd.uppercased()) {
      case "M":
        cur = abs(readNum(), readNum(), rel); p.move(to: cur); start = cur; lastCtrl = nil
        cmd = rel ? "l" : "L"                        // extra coordinate pairs after M are implicit line-to
      case "L":
        cur = abs(readNum(), readNum(), rel); p.addLine(to: cur); lastCtrl = nil
      case "H":
        let x = readNum(); cur = CGPoint(x: rel ? cur.x + x : x, y: cur.y); p.addLine(to: cur); lastCtrl = nil
      case "V":
        let y = readNum(); cur = CGPoint(x: cur.x, y: rel ? cur.y + y : y); p.addLine(to: cur); lastCtrl = nil
      case "C":
        let c1 = abs(readNum(), readNum(), rel), c2 = abs(readNum(), readNum(), rel), e = abs(readNum(), readNum(), rel)
        p.addCurve(to: e, control1: c1, control2: c2); lastCtrl = c2; cur = e
      case "S":
        let c1 = lastCtrl.map { CGPoint(x: 2 * cur.x - $0.x, y: 2 * cur.y - $0.y) } ?? cur
        let c2 = abs(readNum(), readNum(), rel), e = abs(readNum(), readNum(), rel)
        p.addCurve(to: e, control1: c1, control2: c2); lastCtrl = c2; cur = e
      case "Z":
        p.closeSubpath(); cur = start; lastCtrl = nil
      default:
        return p
      }
    }
    return p
  }
}

/// The official Google "G" mark (viewBox 0 0 48 48), drawn from its published 4-colour SVG paths. Frame it to size.
struct GoogleGLogo: View {
  private static let parts: [(String, Color)] = [
    ("M24 9.5c3.54 0 6.71 1.22 9.21 3.6l6.85-6.85C35.9 2.38 30.47 0 24 0 14.62 0 6.51 5.38 2.56 13.22l7.98 6.19C12.43 13.72 17.74 9.5 24 9.5z",
     Color(red: 0.918, green: 0.263, blue: 0.208)),   // #EA4335 red
    ("M46.98 24.55c0-1.57-.15-3.09-.38-4.55H24v9.02h12.94c-.58 2.96-2.26 5.48-4.78 7.18l7.73 6c4.51-4.18 7.09-10.36 7.09-17.65z",
     Color(red: 0.259, green: 0.522, blue: 0.957)),   // #4285F4 blue
    ("M10.53 28.59c-.48-1.45-.76-2.99-.76-4.59s.27-3.14.76-4.59l-7.98-6.19C.92 16.46 0 20.12 0 24c0 3.88.92 7.54 2.56 10.78l7.97-6.19z",
     Color(red: 0.984, green: 0.737, blue: 0.020)),   // #FBBC05 yellow
    ("M24 48c6.48 0 11.93-2.13 15.89-5.81l-7.73-6c-2.15 1.45-4.92 2.3-8.16 2.3-6.26 0-11.57-4.22-13.47-9.91l-7.98 6.19C6.51 42.62 14.62 48 24 48z",
     Color(red: 0.204, green: 0.659, blue: 0.325)),   // #34A853 green
  ]
  var body: some View {
    Canvas { ctx, size in
      let k = min(size.width, size.height) / 48.0
      let t = CGAffineTransform(scaleX: k, y: k)
      for (d, c) in Self.parts { ctx.fill(SVGPath.parse(d).applying(t), with: .color(c)) }
    }
    .accessibilityHidden(true)
  }
}

/// The three brand-compliant sign-in buttons, white theme, all equal height (48pt) and centered.
struct SignInButtonStack: View {
  @ObservedObject var mgr: E2EEManager
  @ObservedObject private var loc = Loc.shared
  private let radius: CGFloat = 12, height: CGFloat = 48
  private let googleStroke = Color(red: 0.455, green: 0.467, blue: 0.459)   // #747775 (Google light-theme stroke)

  private let title = Font.system(size: 16, weight: .medium)               // ONE title font for all three buttons

  var body: some View {
    VStack(spacing: 10) {
      #if os(iOS)
      Button { mgr.signInWithApple() } label: { appleLabel }.buttonStyle(.plain)
      Button { Task { await mgr.signInWithGoogle() } } label: { googleLabel }.buttonStyle(.plain)
      #endif
      Button { mgr.signInLocal() } label: { deviceLabel }.buttonStyle(.plain)
    }
  }

  private var appleLabel: some View {
    HStack(spacing: 8) {
      Image(systemName: "applelogo").font(.system(size: 17))                // Apple's own logo glyph, black on white
      Text(L("Sign in with Apple")).font(title)
    }
    .foregroundStyle(.black)
    .frame(maxWidth: .infinity).frame(height: height)
    .background(Color.white, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
  }

  private var googleLabel: some View {
    HStack(spacing: 10) {
      GoogleGLogo().frame(width: 18, height: 18)
      Text(L("Sign in with Google")).font(title)
    }
    .foregroundStyle(Color(red: 0.122, green: 0.122, blue: 0.122))         // #1F1F1F (Google light-theme text)
    .frame(maxWidth: .infinity).frame(height: height)                       // maxWidth + default .center → group centered
    .background(Color.white, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
    .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(googleStroke, lineWidth: 1))
  }

  private var deviceLabel: some View {
    HStack(spacing: 8) {
      Image(systemName: "iphone").font(.system(size: 17))
      Text(L("Use this device only")).font(title)
    }
    .foregroundStyle(Color.secondary)
    .frame(maxWidth: .infinity).frame(height: height)
    .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(Color.white.opacity(0.18), lineWidth: 1))
  }
}
