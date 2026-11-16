//
//  MMVendor.swift  —  vendored from MuscleMap (https://github.com/melihcolpan/MuscleMap)
//  Original: Copyright © 2026 Melih Colpan. Licensed under the MIT License.
//
//  We vendor only the PURE data layer (SVG path parser + path builder + body-part path model + the
//  male-front anatomical path data in MMFrontPaths.swift) so the figure renders on iOS 16 via SwiftUI
//  Canvas — without taking the iOS-17 SDK as a package dependency. Our renderer is `MuscleMapBodyView`.
//

import SwiftUI

// MARK: - SVG path command (verbatim)

enum SVGPathCommand {
  case moveTo(x: CGFloat, y: CGFloat, relative: Bool)
  case lineTo(x: CGFloat, y: CGFloat, relative: Bool)
  case horizontalLineTo(x: CGFloat, relative: Bool)
  case verticalLineTo(y: CGFloat, relative: Bool)
  case curveTo(x1: CGFloat, y1: CGFloat, x2: CGFloat, y2: CGFloat, x: CGFloat, y: CGFloat, relative: Bool)
  case smoothCurveTo(x2: CGFloat, y2: CGFloat, x: CGFloat, y: CGFloat, relative: Bool)
  case quadraticCurveTo(x1: CGFloat, y1: CGFloat, x: CGFloat, y: CGFloat, relative: Bool)
  case smoothQuadraticCurveTo(x: CGFloat, y: CGFloat, relative: Bool)
  case arcTo(rx: CGFloat, ry: CGFloat, angle: CGFloat, largeArc: Bool, sweep: Bool, x: CGFloat, y: CGFloat, relative: Bool)
  case closePath
}

// MARK: - SVG path parser (verbatim)

enum SVGPathParser {
  static func parse(_ pathString: String) -> [SVGPathCommand] {
    var commands: [SVGPathCommand] = []
    var index = pathString.startIndex
    var currentCommand: Character = "M"

    func skipWhitespaceAndCommas() {
      while index < pathString.endIndex {
        let char = pathString[index]
        if char == " " || char == "," || char == "\n" || char == "\t" {
          index = pathString.index(after: index)
        } else { break }
      }
    }
    func parseNumber() -> CGFloat? {
      skipWhitespaceAndCommas()
      guard index < pathString.endIndex else { return nil }
      var numStr = ""
      var hasDecimal = false
      var hasExponent = false
      if pathString[index] == "-" || pathString[index] == "+" {
        numStr.append(pathString[index]); index = pathString.index(after: index)
      }
      while index < pathString.endIndex {
        let char = pathString[index]
        if char.isNumber {
          numStr.append(char); index = pathString.index(after: index)
        } else if char == "." && !hasDecimal && !hasExponent {
          hasDecimal = true; numStr.append(char); index = pathString.index(after: index)
        } else if (char == "e" || char == "E") && !hasExponent {
          hasExponent = true; numStr.append(char); index = pathString.index(after: index)
          if index < pathString.endIndex && (pathString[index] == "-" || pathString[index] == "+") {
            numStr.append(pathString[index]); index = pathString.index(after: index)
          }
        } else { break }
      }
      return Double(numStr).map { CGFloat($0) }
    }
    func parseFlag() -> Bool? {
      skipWhitespaceAndCommas()
      guard index < pathString.endIndex else { return nil }
      let char = pathString[index]
      if char == "0" || char == "1" { index = pathString.index(after: index); return char == "1" }
      return nil
    }

    while index < pathString.endIndex {
      skipWhitespaceAndCommas()
      guard index < pathString.endIndex else { break }
      let char = pathString[index]
      if char.isLetter && char != "e" && char != "E" {
        currentCommand = char; index = pathString.index(after: index)
      }
      let isRelative = currentCommand.isLowercase
      let cmd = currentCommand.uppercased().first!
      switch cmd {
      case "M":
        if let x = parseNumber(), let y = parseNumber() {
          commands.append(.moveTo(x: x, y: y, relative: isRelative)); currentCommand = isRelative ? "l" : "L"
        }
      case "L":
        if let x = parseNumber(), let y = parseNumber() { commands.append(.lineTo(x: x, y: y, relative: isRelative)) }
      case "H":
        if let x = parseNumber() { commands.append(.horizontalLineTo(x: x, relative: isRelative)) }
      case "V":
        if let y = parseNumber() { commands.append(.verticalLineTo(y: y, relative: isRelative)) }
      case "C":
        if let x1 = parseNumber(), let y1 = parseNumber(), let x2 = parseNumber(), let y2 = parseNumber(),
           let x = parseNumber(), let y = parseNumber() {
          commands.append(.curveTo(x1: x1, y1: y1, x2: x2, y2: y2, x: x, y: y, relative: isRelative))
        }
      case "S":
        if let x2 = parseNumber(), let y2 = parseNumber(), let x = parseNumber(), let y = parseNumber() {
          commands.append(.smoothCurveTo(x2: x2, y2: y2, x: x, y: y, relative: isRelative))
        }
      case "Q":
        if let x1 = parseNumber(), let y1 = parseNumber(), let x = parseNumber(), let y = parseNumber() {
          commands.append(.quadraticCurveTo(x1: x1, y1: y1, x: x, y: y, relative: isRelative))
        }
      case "T":
        if let x = parseNumber(), let y = parseNumber() { commands.append(.smoothQuadraticCurveTo(x: x, y: y, relative: isRelative)) }
      case "A":
        if let rx = parseNumber(), let ry = parseNumber(), let angle = parseNumber(),
           let largeArc = parseFlag(), let sweep = parseFlag(), let x = parseNumber(), let y = parseNumber() {
          commands.append(.arcTo(rx: rx, ry: ry, angle: angle, largeArc: largeArc, sweep: sweep, x: x, y: y, relative: isRelative))
        }
      case "Z":
        commands.append(.closePath)
      default:
        index = pathString.index(after: index)
      }
    }
    return commands
  }
}

// MARK: - SVG → SwiftUI Path (verbatim; scale + offset applied)

enum PathBuilder {
  static func buildPath(from svgPath: String, scale: CGFloat, offsetX: CGFloat, offsetY: CGFloat) -> Path {
    var path = Path()
    let commands = SVGPathParser.parse(svgPath)
    var currentPoint = CGPoint.zero
    var lastControlPoint: CGPoint?
    var startPoint = CGPoint.zero
    func S(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x * scale + offsetX, y: p.y * scale + offsetY) }
    for command in commands {
      switch command {
      case .moveTo(let x, let y, let relative):
        let point = relative ? CGPoint(x: currentPoint.x + x, y: currentPoint.y + y) : CGPoint(x: x, y: y)
        path.move(to: S(point)); currentPoint = point; startPoint = point; lastControlPoint = nil
      case .lineTo(let x, let y, let relative):
        let point = relative ? CGPoint(x: currentPoint.x + x, y: currentPoint.y + y) : CGPoint(x: x, y: y)
        path.addLine(to: S(point)); currentPoint = point; lastControlPoint = nil
      case .horizontalLineTo(let x, let relative):
        let point = relative ? CGPoint(x: currentPoint.x + x, y: currentPoint.y) : CGPoint(x: x, y: currentPoint.y)
        path.addLine(to: S(point)); currentPoint = point; lastControlPoint = nil
      case .verticalLineTo(let y, let relative):
        let point = relative ? CGPoint(x: currentPoint.x, y: currentPoint.y + y) : CGPoint(x: currentPoint.x, y: y)
        path.addLine(to: S(point)); currentPoint = point; lastControlPoint = nil
      case .curveTo(let x1, let y1, let x2, let y2, let x, let y, let relative):
        let c1 = relative ? CGPoint(x: currentPoint.x + x1, y: currentPoint.y + y1) : CGPoint(x: x1, y: y1)
        let c2 = relative ? CGPoint(x: currentPoint.x + x2, y: currentPoint.y + y2) : CGPoint(x: x2, y: y2)
        let end = relative ? CGPoint(x: currentPoint.x + x, y: currentPoint.y + y) : CGPoint(x: x, y: y)
        path.addCurve(to: S(end), control1: S(c1), control2: S(c2)); currentPoint = end; lastControlPoint = c2
      case .smoothCurveTo(let x2, let y2, let x, let y, let relative):
        let c1 = lastControlPoint.map { CGPoint(x: 2 * currentPoint.x - $0.x, y: 2 * currentPoint.y - $0.y) } ?? currentPoint
        let c2 = relative ? CGPoint(x: currentPoint.x + x2, y: currentPoint.y + y2) : CGPoint(x: x2, y: y2)
        let end = relative ? CGPoint(x: currentPoint.x + x, y: currentPoint.y + y) : CGPoint(x: x, y: y)
        path.addCurve(to: S(end), control1: S(c1), control2: S(c2)); currentPoint = end; lastControlPoint = c2
      case .quadraticCurveTo(let x1, let y1, let x, let y, let relative):
        let c = relative ? CGPoint(x: currentPoint.x + x1, y: currentPoint.y + y1) : CGPoint(x: x1, y: y1)
        let end = relative ? CGPoint(x: currentPoint.x + x, y: currentPoint.y + y) : CGPoint(x: x, y: y)
        path.addQuadCurve(to: S(end), control: S(c)); currentPoint = end; lastControlPoint = c
      case .smoothQuadraticCurveTo(let x, let y, let relative):
        let c = lastControlPoint.map { CGPoint(x: 2 * currentPoint.x - $0.x, y: 2 * currentPoint.y - $0.y) } ?? currentPoint
        let end = relative ? CGPoint(x: currentPoint.x + x, y: currentPoint.y + y) : CGPoint(x: x, y: y)
        path.addQuadCurve(to: S(end), control: S(c)); currentPoint = end; lastControlPoint = c
      case .arcTo(_, _, _, _, _, let x, let y, let relative):
        let end = relative ? CGPoint(x: currentPoint.x + x, y: currentPoint.y + y) : CGPoint(x: x, y: y)
        path.addLine(to: S(end)); currentPoint = end; lastControlPoint = nil
      case .closePath:
        path.closeSubpath(); currentPoint = startPoint; lastControlPoint = nil
      }
    }
    return path
  }
}

// MARK: - Body-part model + slug (trimmed: no Muscle/localization dependency)

enum BodySlug: String, CaseIterable {
  case abs, biceps, calves, chest, deltoids, feet, forearm, gluteal, hamstring, hands, hair, head, knees
  case lowerBack = "lower-back"
  case obliques, quadriceps, tibialis, trapezius, triceps
  case upperBack = "upper-back"
  case rotatorCuff = "rotator-cuff"
  case serratus, rhomboids, ankles, adductors, neck
  case hipFlexors = "hip-flexors"
  case upperChest = "upper-chest"
  case lowerChest = "lower-chest"
  case innerQuad = "inner-quad"
  case outerQuad = "outer-quad"
  case upperAbs = "upper-abs"
  case lowerAbs = "lower-abs"
  case frontDeltoid = "front-deltoid"
  case rearDeltoid = "rear-deltoid"
  case upperTrapezius = "upper-trapezius"
  case lowerTrapezius = "lower-trapezius"
}

/// SVG path data for one body part (common + left + right sub-paths). (verbatim)
struct BodyPartPathData {
  let slug: BodySlug
  let common: [String]
  let left: [String]
  let right: [String]
  init(slug: BodySlug, common: [String] = [], left: [String] = [], right: [String] = []) {
    self.slug = slug; self.common = common; self.left = left; self.right = right
  }
}

/// Male-front viewBox (from the MuscleMap asset).
enum MMViewBox { static let origin = CGPoint(x: 0, y: 95); static let size = CGSize(width: 727, height: 1280) }
