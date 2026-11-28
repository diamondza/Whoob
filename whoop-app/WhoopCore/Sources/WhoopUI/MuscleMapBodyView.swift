import SwiftUI
import WhoopCore

/// Anatomical muscle-map figure rendered from the vendored MuscleMap asset (male front). Each muscle group is
/// coloured by the InBody segment it belongs to, on a green→amber heatmap, with a neon glow. Pure SwiftUI Canvas
/// (iOS 15+) — no SDK dependency, no iOS-17 requirement. seg = [RA, LA, Trunk, RL, LL].
struct MuscleMapBodyView: View {
  let segKg: [Double]
  let segPct: [Double]?
  let lean: Bool
  init(segKg: [Double], segPct: [Double]?, lean: Bool = true) { self.segKg = segKg; self.segPct = segPct; self.lean = lean }

  private enum Role { case arm, trunk, leg, base }
  private func role(_ slug: BodySlug) -> Role {
    switch slug {
    case .deltoids, .frontDeltoid, .rearDeltoid, .biceps, .triceps, .forearm, .rotatorCuff: return .arm
    case .chest, .upperChest, .lowerChest, .abs, .upperAbs, .lowerAbs, .obliques, .serratus,
         .trapezius, .upperTrapezius, .lowerTrapezius, .rhomboids, .lowerBack, .upperBack: return .trunk
    case .quadriceps, .innerQuad, .outerQuad, .hipFlexors, .hamstring, .adductors, .calves, .tibialis, .gluteal: return .leg
    case .head, .hair, .hands, .feet, .knees, .ankles, .neck: return .base
    }
  }

  // Per-segment 0–120 "score" (% of ideal if we have it, else derived from L/R balance so the weaker side still reads).
  private var scores: [Double] {
    guard segKg.count == 5 else { return [100, 100, 100, 100, 100] }
    if let p = segPct, p.count == 5 { return p }
    func pair(_ a: Int, _ b: Int) -> (Double, Double) { let m = max(segKg[a], segKg[b], 0.01); return (100 * segKg[a] / m, 100 * segKg[b] / m) }
    let (ra, la) = pair(0, 1); let (rl, ll) = pair(3, 4)
    return [ra, la, 100, rl, ll]
  }

  private func heat(_ s: Double) -> Color {
    if lean {
      if s >= 100 { return Brand.high }                                   // green — at/above ideal
      if s >= 92 { return Color(red: 0.96, green: 0.80, blue: 0.27) }     // yellow — slightly under
      return Brand.low                                                    // amber — lagging
    } else {                                                              // fat mode: less = better (green→red)
      if s <= 95 { return Brand.high }
      if s <= 105 { return Color(red: 0.96, green: 0.80, blue: 0.27) }
      return Brand.low
    }
  }

  var body: some View {
    let sc = scores
    let baseColor = Color.white.opacity(0.12)
    return Canvas { ctx, size in
      let s = min(size.width / MMViewBox.size.width, size.height / MMViewBox.size.height)
      let ox = -MMViewBox.origin.x * s + (size.width - MMViewBox.size.width * s) / 2
      let oy = -MMViewBox.origin.y * s + (size.height - MMViewBox.size.height * s) / 2
      func build(_ str: String) -> Path { PathBuilder.buildPath(from: str, scale: s, offsetX: ox, offsetY: oy) }

      var basePaths: [Path] = []
      var colored: [(Path, Color)] = []
      for part in MaleFrontPaths.paths {
        let r = role(part.slug)
        if r == .base {
          for str in part.common + part.left + part.right { basePaths.append(build(str)) }
          continue
        }
        // segment indices by side: arm L=1/R=0, leg L=4/R=3, trunk=2
        let (li, ri, ci): (Int, Int, Double)
        switch r {
        case .arm: li = 1; ri = 0; ci = (sc[0] + sc[1]) / 2
        case .leg: li = 4; ri = 3; ci = (sc[3] + sc[4]) / 2
        default:   li = 2; ri = 2; ci = sc[2]
        }
        for str in part.common { colored.append((build(str), heat(ci))) }
        for str in part.left   { colored.append((build(str), heat(sc[li]))) }
        for str in part.right  { colored.append((build(str), heat(sc[ri]))) }
      }
      for p in basePaths { ctx.fill(p, with: .color(baseColor)) }
      ctx.drawLayer { layer in                                            // subtle glow halo (toned down)
        layer.addFilter(.blur(radius: 3.5))
        for (p, c) in colored { layer.fill(p, with: .color(c.opacity(0.6))) }
      }
      for (p, c) in colored { ctx.fill(p, with: .color(c)) }              // sharp on top
    }
    .frame(width: 144, height: 252)
  }
}
