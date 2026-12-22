import SwiftUI

/// The outline of one `<path>` of an Android vector drawable: its `android:pathData` in a
/// `viewport` (`android:viewportWidth` and `android:viewportHeight`), scaled to fit the frame and
/// centred in it, as Compose's `Icon` and `Image` paint a vector with `ContentScale.Fit`.
///
/// It reads the commands of SVG path data: moves, lines (`L`, `H`, `V`), cubic curves (`C`, and
/// `S`, whose first control point mirrors the previous curve's second), quadratic curves (`Q`, and
/// `T`, likewise), elliptical arcs (`A`) and closes, absolute or relative, with repeated
/// coordinates after a command meaning the command again (a line after a move). Quadratics and
/// arcs are kept as the cubics that draw them. A path it cannot read draws nothing.
public struct VectorPath: Shape {
  enum Command: Hashable, Sendable {
    case move(CGPoint)
    case line(CGPoint)
    case curve(to: CGPoint, control1: CGPoint, control2: CGPoint)
    case close
  }

  let commands: [Command]
  let viewport: CGSize

  public init(_ pathData: String, viewport: CGSize) {
    self.commands = Self.parse(pathData) ?? []
    self.viewport = viewport
  }

  public func path(in rect: CGRect) -> Path {
    guard viewport.width > 0, viewport.height > 0 else { return Path() }
    let scale = min(rect.width / viewport.width, rect.height / viewport.height)
    let origin = CGPoint(
      x: rect.minX + (rect.width - viewport.width * scale) / 2,
      y: rect.minY + (rect.height - viewport.height * scale) / 2
    )
    func place(_ point: CGPoint) -> CGPoint {
      CGPoint(x: origin.x + point.x * scale, y: origin.y + point.y * scale)
    }

    var path = Path()
    for command in commands {
      switch command {
      case .move(let point):
        path.move(to: place(point))
      case .line(let point):
        path.addLine(to: place(point))
      case .curve(let point, let control1, let control2):
        path.addCurve(to: place(point), control1: place(control1), control2: place(control2))
      case .close:
        path.closeSubpath()
      }
    }
    return path
  }

  /// The absolute commands of `pathData`, or nil when it holds something this does not read.
  static func parse(_ pathData: String) -> [Command]? {
    var scanner = PathDataScanner(pathData)
    var commands: [Command] = []
    var current = CGPoint.zero
    var subpathStart = CGPoint.zero
    var letter: Character?
    // The second control point of the cubic just drawn, which an `S` mirrors, and the control
    // point of the quadratic just drawn, which a `T` mirrors.
    var lastControl2: CGPoint?
    var lastQuadControl: CGPoint?

    while let next = scanner.nextCommandOrNumber() {
      if case .letter(let found) = next {
        letter = found
        if found == "Z" || found == "z" {
          commands.append(.close)
          current = subpathStart
          lastControl2 = nil
          lastQuadControl = nil
          continue
        }
      } else {
        scanner.pushBack()
      }
      guard let command = letter else { return nil }
      let isRelative = command.isLowercase
      let base = isRelative ? current : .zero
      func absolute(_ value: CGPoint) -> CGPoint {
        CGPoint(x: base.x + value.x, y: base.y + value.y)
      }
      let previousControl2 = lastControl2
      let previousQuadControl = lastQuadControl
      lastControl2 = nil
      lastQuadControl = nil

      switch command.uppercased() {
      case "M":
        guard let point = scanner.point() else { return nil }
        current = CGPoint(x: base.x + point.x, y: base.y + point.y)
        subpathStart = current
        commands.append(.move(current))
        // Coordinates that follow a move draw lines.
        letter = isRelative ? "l" : "L"
      case "L":
        guard let point = scanner.point() else { return nil }
        current = CGPoint(x: base.x + point.x, y: base.y + point.y)
        commands.append(.line(current))
      case "H":
        guard let x = scanner.number() else { return nil }
        current = CGPoint(x: (isRelative ? current.x : 0) + x, y: current.y)
        commands.append(.line(current))
      case "V":
        guard let y = scanner.number() else { return nil }
        current = CGPoint(x: current.x, y: (isRelative ? current.y : 0) + y)
        commands.append(.line(current))
      case "C":
        guard let control1 = scanner.point(), let control2 = scanner.point(),
          let point = scanner.point()
        else { return nil }
        current = absolute(point)
        lastControl2 = absolute(control2)
        commands.append(
          .curve(to: current, control1: absolute(control1), control2: absolute(control2)))
      case "S":
        guard let control2 = scanner.point(), let point = scanner.point() else { return nil }
        let control1 =
          previousControl2.map { CGPoint(x: 2 * current.x - $0.x, y: 2 * current.y - $0.y) }
          ?? current
        current = absolute(point)
        lastControl2 = absolute(control2)
        commands.append(.curve(to: current, control1: control1, control2: absolute(control2)))
      case "Q":
        guard let control = scanner.point(), let point = scanner.point() else { return nil }
        let end = absolute(point)
        let quadControl = absolute(control)
        lastQuadControl = quadControl
        commands.append(cubic(fromQuadratic: quadControl, to: end, from: current))
        current = end
      case "T":
        guard let point = scanner.point() else { return nil }
        let control =
          previousQuadControl.map { CGPoint(x: 2 * current.x - $0.x, y: 2 * current.y - $0.y) }
          ?? current
        let end = absolute(point)
        lastQuadControl = control
        commands.append(cubic(fromQuadratic: control, to: end, from: current))
        current = end
      case "A":
        guard let radiusX = scanner.number(), let radiusY = scanner.number(),
          let rotation = scanner.number(), let largeArc = scanner.flag(),
          let sweep = scanner.flag(), let point = scanner.point()
        else { return nil }
        let end = absolute(point)
        commands.append(
          contentsOf: arc(
            from: current, to: end, radii: CGSize(width: radiusX, height: radiusY),
            rotation: rotation, largeArc: largeArc, sweep: sweep))
        current = end
      default:
        return nil
      }
    }
    return commands
  }

  /// The cubic that draws the quadratic from `start` through `control` to `end`.
  private static func cubic(fromQuadratic control: CGPoint, to end: CGPoint, from start: CGPoint)
    -> Command
  {
    func lift(_ from: CGPoint) -> CGPoint {
      CGPoint(x: from.x + 2 / 3 * (control.x - from.x), y: from.y + 2 / 3 * (control.y - from.y))
    }
    return .curve(to: end, control1: lift(start), control2: lift(end))
  }

  /// The cubics, at most a quarter turn each, that draw the SVG elliptical arc from `start` to
  /// `end`: its centre found from the endpoints as the SVG specification's implementation notes
  /// do. A zero radius makes a line, and the same two points make nothing.
  private static func arc(
    from start: CGPoint, to end: CGPoint, radii: CGSize, rotation: CGFloat, largeArc: Bool,
    sweep: Bool
  ) -> [Command] {
    if start == end { return [] }
    var radiusX = abs(radii.width)
    var radiusY = abs(radii.height)
    if radiusX == 0 || radiusY == 0 { return [.line(end)] }

    let angle = rotation * .pi / 180
    let cosAngle = cos(angle)
    let sinAngle = sin(angle)
    let halfX = (start.x - end.x) / 2
    let halfY = (start.y - end.y) / 2
    let x1 = cosAngle * halfX + sinAngle * halfY
    let y1 = -sinAngle * halfX + cosAngle * halfY

    let tooSmall = x1 * x1 / (radiusX * radiusX) + y1 * y1 / (radiusY * radiusY)
    if tooSmall > 1 {
      radiusX *= tooSmall.squareRoot()
      radiusY *= tooSmall.squareRoot()
    }

    let numerator =
      radiusX * radiusX * radiusY * radiusY - radiusX * radiusX * y1 * y1
      - radiusY * radiusY * x1 * x1
    let denominator = radiusX * radiusX * y1 * y1 + radiusY * radiusY * x1 * x1
    let magnitude = max(0, numerator / denominator).squareRoot()
    let factor = largeArc == sweep ? -magnitude : magnitude
    let centreX1 = factor * radiusX * y1 / radiusY
    let centreY1 = -factor * radiusY * x1 / radiusX
    let centre = CGPoint(
      x: cosAngle * centreX1 - sinAngle * centreY1 + (start.x + end.x) / 2,
      y: sinAngle * centreX1 + cosAngle * centreY1 + (start.y + end.y) / 2)

    let startAngle = atan2((y1 - centreY1) / radiusY, (x1 - centreX1) / radiusX)
    let endAngle = atan2((-y1 - centreY1) / radiusY, (-x1 - centreX1) / radiusX)
    var sweepAngle = endAngle - startAngle
    if !sweep && sweepAngle > 0 { sweepAngle -= 2 * .pi }
    if sweep && sweepAngle < 0 { sweepAngle += 2 * .pi }

    func onEllipse(_ theta: CGFloat) -> CGPoint {
      let x = radiusX * cos(theta)
      let y = radiusY * sin(theta)
      return CGPoint(
        x: centre.x + cosAngle * x - sinAngle * y, y: centre.y + sinAngle * x + cosAngle * y)
    }
    func tangent(_ theta: CGFloat) -> CGPoint {
      let x = -radiusX * sin(theta)
      let y = radiusY * cos(theta)
      return CGPoint(x: cosAngle * x - sinAngle * y, y: sinAngle * x + cosAngle * y)
    }

    let segments = max(1, Int((abs(sweepAngle) / (.pi / 2) - 1e-9).rounded(.up)))
    let step = sweepAngle / CGFloat(segments)
    let handle = 4 / 3 * tan(step / 4)
    return (0..<segments).map { index in
      let from = startAngle + CGFloat(index) * step
      let to = from + step
      let origin = onEllipse(from)
      let target = index == segments - 1 ? end : onEllipse(to)
      let leaving = tangent(from)
      let arriving = tangent(to)
      return .curve(
        to: target,
        control1: CGPoint(x: origin.x + handle * leaving.x, y: origin.y + handle * leaving.y),
        control2: CGPoint(x: target.x - handle * arriving.x, y: target.y - handle * arriving.y))
    }
  }
}

/// Reads the letters and numbers of a path's data in order.
private struct PathDataScanner {
  enum Token {
    case letter(Character)
    case number(CGFloat)
  }

  private let characters: [Character]
  private var index = 0
  private var tokenStart = 0

  init(_ text: String) {
    characters = Array(text)
  }

  /// Puts the token just read back, to be read again next.
  mutating func pushBack() {
    index = tokenStart
  }

  mutating func nextCommandOrNumber() -> Token? {
    skipSeparators()
    tokenStart = index
    guard index < characters.count else { return nil }
    let character = characters[index]
    if character.isLetter && character != "e" && character != "E" {
      index += 1
      return .letter(character)
    }
    return readNumber().map(Token.number)
  }

  mutating func number() -> CGFloat? {
    guard case .number(let value) = nextCommandOrNumber() else { return nil }
    return value
  }

  /// An arc's flag: a single `0` or `1`, which needs no separator after it.
  mutating func flag() -> Bool? {
    skipSeparators()
    guard index < characters.count, characters[index] == "0" || characters[index] == "1" else {
      return nil
    }
    index += 1
    return characters[index - 1] == "1"
  }

  mutating func point() -> CGPoint? {
    guard let x = number(), let y = number() else { return nil }
    return CGPoint(x: x, y: y)
  }

  private mutating func skipSeparators() {
    while index < characters.count, characters[index] == "," || characters[index].isWhitespace {
      index += 1
    }
  }

  /// A number such as `-0.94`, `.5` or `1e-3`. A sign or a second point ends the number before
  /// it, as in `1.5.5` or `3-2`.
  private mutating func readNumber() -> CGFloat? {
    let start = index
    if index < characters.count, characters[index] == "-" || characters[index] == "+" {
      index += 1
    }
    var seenPoint = false
    var seenExponent = false
    while index < characters.count {
      let character = characters[index]
      if character.isNumber {
        index += 1
      } else if character == ".", !seenPoint, !seenExponent {
        seenPoint = true
        index += 1
      } else if character == "e" || character == "E", !seenExponent {
        seenExponent = true
        index += 1
        if index < characters.count, characters[index] == "-" || characters[index] == "+" {
          index += 1
        }
      } else {
        break
      }
    }
    guard index > start, let value = Double(String(characters[start..<index])) else {
      return nil
    }
    return CGFloat(value)
  }
}
