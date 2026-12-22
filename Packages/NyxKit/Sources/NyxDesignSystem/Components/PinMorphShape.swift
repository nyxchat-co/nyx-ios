import SwiftUI
import simd

/// The stars a PIN digit appears as. Which one a slot shows is drawn at random when its digit is
/// entered (`PinStarSlots`), never from the digit typed, so what is on screen says nothing about
/// the PIN.
///
/// Every star shares `outerRadius`; few points mean a deeper, rounder star, many points a shallower
/// one, so a 12-point star still reads as a star at this size. The numbers match the Android app.
/// A star is a rounded polygon in a 30 unit cell around the origin, with y pointing down. Its
/// outline is sampled as the distance from the centre at `sampleCount` equal angles, so any two
/// stars, or a star and the dot, can be blended sample by sample.
enum PinStar: CaseIterable {
  case four
  case five
  case six
  case seven
  case eight
  case ten
  case twelve

  /// How many angles every outline is sampled at.
  static let sampleCount = 96
  /// The reach of the asterisk's arm tips before rounding, in cell units: 10 points at
  /// `cellPoints`, 20 across. The asterisk is the empty slot hollow and the typed slot filled. The
  /// numbers match the Android app.
  static let asteriskRadius = 7.5
  /// Half the width of one arm of the asterisk, in cell units: 2.7 points at `cellPoints`.
  static let asteriskHalfWidth = 2.0
  /// The number of arms.
  static let asteriskArms = 6
  /// The side of the square the shapes are drawn in; it is stretched over the cell.
  static let cellUnits = 30.0
  /// The side of a cell in points, before Dynamic Type.
  static let cellPoints = 40.0
  /// The space between one cell and the next, in points.
  static let cellGap = 12.0

  /// The reach of every star's tips, in cell units.
  static let outerRadius = 14.5

  /// The number of tips.
  var points: Int {
    switch self {
    case .four: 4
    case .five: 5
    case .six: 6
    case .seven: 7
    case .eight: 8
    case .ten: 10
    case .twelve: 12
    }
  }

  /// The radius of the valleys between the tips, in cell units.
  private var innerRadius: Double {
    switch self {
    case .four: 8
    case .five: 8.5
    case .six: 9.5
    case .seven: 10.2
    case .eight: 10.8
    case .ten: 11.6
    case .twelve: 12.2
    }
  }

  /// The radius of the arc every tip and valley is turned into.
  private var rounding: Double {
    switch self {
    case .four: 4.5
    case .five: 4
    case .six: 3.4
    case .seven: 3
    case .eight: 2.6
    case .ten: 2
    case .twelve: 1.6
    }
  }

  /// The distance of the outline from the centre at each sample, going clockwise from the top.
  var radii: [Double] { Self.table[self] ?? Self.asteriskRadii }

  /// The asterisk as a closed outline around the origin, going clockwise from an arm pointing up.
  /// An arm is a bar `2 * asteriskHalfWidth` wide whose end is a half circle, reaching
  /// `asteriskRadius` from the centre.
  static let asteriskOutline: [SIMD2<Double>] = {
    let capSteps = 12
    // Where two neighbouring arms meet, in line with each arm's axis and off it by half the width
    let valleyAlong = 3.0.squareRoot() * asteriskHalfWidth
    var points: [SIMD2<Double>] = []
    for arm in 0..<asteriskArms {
      let theta = 2 * Double.pi * Double(arm) / Double(asteriskArms)
      let along = SIMD2(sin(theta), -cos(theta))
      let side = SIMD2(cos(theta), sin(theta))
      points.append(along * valleyAlong - side * asteriskHalfWidth)
      let cap = along * (asteriskRadius - asteriskHalfWidth)
      for step in 0...capSteps {
        let t = Double.pi * Double(step) / Double(capSteps)
        points.append(cap + (along * sin(t) - side * cos(t)) * asteriskHalfWidth)
      }
    }
    return points
  }()

  /// The distance of the asterisk from the centre at each sample, the end every star morphs to.
  static let asteriskRadii = samples(of: asteriskOutline)

  private static let table: [PinStar: [Double]] = Dictionary(
    uniqueKeysWithValues: allCases.map { ($0, $0.sampled()) })

  /// The tips and valleys in turn, going clockwise from a tip pointing up.
  private var vertices: [SIMD2<Double>] {
    (0..<2 * points).map { i in
      let angle = Double.pi * Double(i) / Double(points)
      let radius = i.isMultiple(of: 2) ? Self.outerRadius : innerRadius
      return SIMD2(sin(angle), -cos(angle)) * radius
    }
  }

  private func sampled() -> [Double] {
    let radii = Self.samples(
      of: Self.roundedOutline(vertices, radius: rounding, innerRadius: rounding))
    // Rounding shaves the tips by different amounts; scale so every star reaches the same radius.
    let scale = Self.outerRadius / (radii.max() ?? Self.outerRadius)
    return radii.map { $0 * scale }
  }

  /// The distance of `outline` from the origin at each of the `sampleCount` angles.
  private static func samples(of outline: [SIMD2<Double>]) -> [Double] {
    (0..<sampleCount).map { i in
      let angle = 2 * Double.pi * Double(i) / Double(sampleCount)
      return distance(to: outline, along: SIMD2(sin(angle), -cos(angle)))
    }
  }

  /// `corners` with every corner replaced by a circular arc, `radius` at the even corners and
  /// `innerRadius` at the odd ones, or the largest that fits when the edges are too short for it,
  /// as points going round in the order of `corners`.
  private static func roundedOutline(
    _ corners: [SIMD2<Double>], radius: Double, innerRadius: Double
  ) -> [SIMD2<Double>] {
    let count = corners.count
    var outline: [SIMD2<Double>] = []
    for i in 0..<count {
      let corner = corners[i]
      let toPrevious = corners[(i + count - 1) % count] - corner
      let toNext = corners[(i + 1) % count] - corner
      let first = normalize(toPrevious)
      let second = normalize(toNext)
      let angle = acos(max(-1, min(1, dot(first, second))))
      let arc = i.isMultiple(of: 2) ? radius : innerRadius
      let reach = min(arc / tan(angle / 2), min(length(toPrevious), length(toNext)) / 2)
      let fitted = reach * tan(angle / 2)
      let centre = corner + normalize(first + second) * (fitted / sin(angle / 2))
      let from = corner + first * reach - centre
      let to = corner + second * reach - centre
      let start = atan2(from.y, from.x)
      var sweep = atan2(to.y, to.x) - start
      if sweep > Double.pi { sweep -= 2 * Double.pi }
      if sweep < -Double.pi { sweep += 2 * Double.pi }
      let steps = 16
      for step in 0...steps {
        let a = start + sweep * Double(step) / Double(steps)
        outline.append(centre + fitted * SIMD2(cos(a), sin(a)))
      }
    }
    return outline
  }

  /// How far the ray from the origin along `direction` travels before it leaves `outline`.
  private static func distance(to outline: [SIMD2<Double>], along direction: SIMD2<Double>)
    -> Double
  {
    var farthest = 0.0
    for i in outline.indices {
      let a = outline[i]
      let edge = outline[(i + 1) % outline.count] - a
      let denominator = cross(direction, edge)
      guard abs(denominator) > 1e-12 else { continue }
      let reach = cross(a, edge) / denominator
      let along = cross(a, direction) / denominator
      if reach > 0, along >= 0, along <= 1 { farthest = max(farthest, reach) }
    }
    return farthest
  }

  private static func cross(_ a: SIMD2<Double>, _ b: SIMD2<Double>) -> Double {
    a.x * b.y - a.y * b.x
  }
}

extension PinStar {
  /// A random star other than `previous`.
  static func next<Generator: RandomNumberGenerator>(
    after previous: PinStar?, using generator: inout Generator
  ) -> PinStar {
    allCases.filter { $0 != previous }.randomElement(using: &generator) ?? .five
  }
}

/// The star of each slot of one PIN row. A slot draws one when its digit arrives, different from
/// the slot before it, keeps it while the digit stays, and forgets it when the digit goes.
final class PinStarSlots {
  private var stars: [PinStar?]

  init(count: Int) {
    stars = Array(repeating: nil, count: count)
  }

  /// The stars for a row with `entered` digits, `nil` for the empty slots.
  func stars<Generator: RandomNumberGenerator>(entered: Int, using generator: inout Generator)
    -> [PinStar?]
  {
    for index in stars.indices {
      if index >= entered {
        stars[index] = nil
      } else if stars[index] == nil {
        stars[index] = .next(after: index > 0 ? stars[index - 1] : nil, using: &generator)
      }
    }
    return stars
  }

  func stars(entered: Int) -> [PinStar?] {
    var generator = SystemRandomNumberGenerator()
    return stars(entered: entered, using: &generator)
  }
}

/// A closed outline through `radii`, in cell units, drawn `scale` points to the unit around the
/// centre of the rect.
struct PinMarkShape: Shape {
  let radii: [Double]
  let scale: Double

  func path(in rect: CGRect) -> Path {
    var path = Path()
    for (i, radius) in radii.enumerated() {
      let angle = 2 * Double.pi * Double(i) / Double(radii.count)
      let point = CGPoint(
        x: rect.midX + CGFloat(sin(angle) * radius * scale),
        y: rect.midY - CGFloat(cos(angle) * radius * scale))
      if i == 0 { path.move(to: point) } else { path.addLine(to: point) }
    }
    path.closeSubpath()
    return path
  }
}

/// The asterisk of the PIN row, `scale` points to the cell unit around the centre of the rect:
/// the empty slot stroked, the typed slot filled. Six arms with rounded ends, the first one
/// pointing up.
struct PinAsteriskShape: Shape {
  let scale: Double

  func path(in rect: CGRect) -> Path {
    var path = Path()
    for (i, point) in PinStar.asteriskOutline.enumerated() {
      let at = CGPoint(
        x: rect.midX + CGFloat(point.x * scale), y: rect.midY + CGFloat(point.y * scale))
      if i == 0 { path.move(to: at) } else { path.addLine(to: at) }
    }
    path.closeSubpath()
    return path
  }
}
