import SwiftUI
import Testing

@testable import NyxDesignSystem

/// `VectorPath`: the `android:pathData` of a vector drawable, read into absolute commands and
/// fitted to a frame.
struct VectorPathTests {
  @Test("should read absolute moves, lines, curves and closes")
  func absoluteCommands() {
    let commands = VectorPath.parse("M1,2L3,4H5V6C7,8 9,10 11,12Z")

    #expect(
      commands == [
        .move(CGPoint(x: 1, y: 2)),
        .line(CGPoint(x: 3, y: 4)),
        .line(CGPoint(x: 5, y: 4)),
        .line(CGPoint(x: 5, y: 6)),
        .curve(
          to: CGPoint(x: 11, y: 12), control1: CGPoint(x: 7, y: 8),
          control2: CGPoint(x: 9, y: 10)),
        .close,
      ])
  }

  @Test("should mirror the previous curve's second control point for a smooth curve")
  func smoothCurve() {
    let commands = VectorPath.parse("M0,0C1,1 2,2 3,3s4,1 5,0S9,9 10,10")

    #expect(
      commands == [
        .move(CGPoint(x: 0, y: 0)),
        .curve(
          to: CGPoint(x: 3, y: 3), control1: CGPoint(x: 1, y: 1),
          control2: CGPoint(x: 2, y: 2)),
        .curve(
          to: CGPoint(x: 8, y: 3), control1: CGPoint(x: 4, y: 4),
          control2: CGPoint(x: 7, y: 4)),
        .curve(
          to: CGPoint(x: 10, y: 10), control1: CGPoint(x: 9, y: 2),
          control2: CGPoint(x: 9, y: 9)),
      ])
  }

  @Test("should read relative commands from the current point")
  func relativeCommands() {
    let commands = VectorPath.parse("m10,10l5,0h-2v3c1,1 2,2 3,3z")

    #expect(
      commands == [
        .move(CGPoint(x: 10, y: 10)),
        .line(CGPoint(x: 15, y: 10)),
        .line(CGPoint(x: 13, y: 10)),
        .line(CGPoint(x: 13, y: 13)),
        .curve(
          to: CGPoint(x: 16, y: 16), control1: CGPoint(x: 14, y: 14),
          control2: CGPoint(x: 15, y: 15)),
        .close,
      ])
  }

  @Test("should draw lines for the coordinates that follow a move, and repeat a command")
  func impliedCommands() {
    #expect(
      VectorPath.parse("M0,0 10,0 10,10") == [
        .move(.zero), .line(CGPoint(x: 10, y: 0)), .line(CGPoint(x: 10, y: 10)),
      ])
    #expect(
      VectorPath.parse("m1,1 2,2") == [.move(CGPoint(x: 1, y: 1)), .line(CGPoint(x: 3, y: 3))])
    #expect(
      VectorPath.parse("M0,0H1 2") == [
        .move(.zero), .line(CGPoint(x: 1, y: 0)), .line(CGPoint(x: 2, y: 0)),
      ])
  }

  @Test("should read numbers run together, with exponents and leading points")
  func numberForms() {
    #expect(
      VectorPath.parse("M.5-1.5L1e1,2E-1") == [
        .move(CGPoint(x: 0.5, y: -1.5)), .line(CGPoint(x: 10, y: 0.2)),
      ])
    #expect(
      VectorPath.parse("M1.5.5") == [.move(CGPoint(x: 1.5, y: 0.5))])
  }

  @Test("should start a new subpath from where the last one closed")
  func closeReturnsToStart() {
    #expect(
      VectorPath.parse("M2,2L4,4Zl1,0") == [
        .move(CGPoint(x: 2, y: 2)), .line(CGPoint(x: 4, y: 4)), .close,
        .line(CGPoint(x: 3, y: 2)),
      ])
  }

  @Test("should refuse what it does not read, and draw nothing for it")
  func refusals() {
    #expect(VectorPath.parse("M0,0X1,1") == nil)
    #expect(VectorPath.parse("M0") == nil)
    #expect(VectorPath.parse("M0,0A1,1 0 2 1 2,2") == nil)
    #expect(VectorPath.parse("10,10") == nil)
    #expect(VectorPath("M0,0X1,1", viewport: CGSize(width: 4, height: 4)).commands.isEmpty)
  }

  @Test("should read quadratics as the cubics that draw them, and mirror the control for T")
  func quadraticCurves() {
    let commands = VectorPath.parse("M0,0Q3,3 6,0t6,0") ?? []
    let expected: [[CGPoint]] = [
      [CGPoint(x: 6, y: 0), CGPoint(x: 2, y: 2), CGPoint(x: 4, y: 2)],
      [CGPoint(x: 12, y: 0), CGPoint(x: 8, y: -2), CGPoint(x: 10, y: -2)],
    ]

    #expect(commands.count == 3)
    for (command, points) in zip(commands.dropFirst(), expected) {
      guard case .curve(let end, let control1, let control2) = command else {
        Issue.record("the quadratic is not a curve")
        return
      }
      for (found, wanted) in zip([end, control1, control2], points) {
        #expect(abs(found.x - wanted.x) < 1e-9 && abs(found.y - wanted.y) < 1e-9)
      }
    }
  }

  @Test("should read an arc as quarter-turn cubics that end on its end point")
  func arcCurves() throws {
    // A half circle of radius 5 from (0,0) to (10,0), through (5,-5) when swept clockwise
    let commands = try #require(VectorPath.parse("M0,0A5,5 0 0 1 10,0"))

    #expect(commands.count == 3)
    guard case .curve(let end, _, _) = commands[2] else {
      Issue.record("the arc is not a curve")
      return
    }
    #expect(end == CGPoint(x: 10, y: 0))
    let bounds = VectorPath("M0,0A5,5 0 0 1 10,0", viewport: CGSize(width: 10, height: 10))
      .path(in: CGRect(x: 0, y: 0, width: 10, height: 10)).boundingRect
    #expect(abs(bounds.width - 10) < 0.001 && abs(bounds.height - 5) < 0.001)
  }

  @Test("should read relative arcs, flags with no separator, and a line for a zero radius")
  func arcForms() throws {
    let compact = try #require(VectorPath.parse("M0,0a5,5 0 0110,0"))
    let spaced = try #require(VectorPath.parse("M0,0A5,5 0 0 1 10,0"))
    #expect(compact == spaced)
    #expect(
      VectorPath.parse("M1,1A0,5 0 0 1 4,4") == [
        .move(CGPoint(x: 1, y: 1)), .line(CGPoint(x: 4, y: 4)),
      ])
    #expect(VectorPath.parse("M1,1A5,5 0 0 1 1,1") == [.move(CGPoint(x: 1, y: 1))])
  }

  @Test("should repeat a relative arc and a relative line whose arguments follow without a letter")
  func repeatedRelativeArcsAndLines() throws {
    let repeated = try #require(VectorPath.parse("m1 1a2 2 0 0 1 2 2 2 2 0 0 1 2 -2l1 1 1 1"))
    let written = try #require(
      VectorPath.parse("M1 1a2 2 0 0 1 2 2a2 2 0 0 1 2 -2l1 1l1 1"))
    #expect(repeated == written)
    #expect(repeated.last == .line(CGPoint(x: 7, y: 3)))
  }

  @Test("should draw a full circle from two arcs, with the large-arc flag choosing the longer way")
  func circleFromTwoArcs() throws {
    let box = CGRect(x: 0, y: 0, width: 24, height: 24)
    let circle = VectorPath(
      "M12 8.8a3.2 3.2 0 1 0 0 6.4a3.2 3.2 0 1 0 0-6.4z", viewport: CGSize(width: 24, height: 24)
    ).path(in: box).boundingRect
    #expect(abs(circle.minX - 8.8) < 0.001 && abs(circle.maxX - 15.2) < 0.001)

    let long = VectorPath("M0,0A5,5 0 1 1 6,0", viewport: CGSize(width: 12, height: 12))
      .path(in: CGRect(x: 0, y: 0, width: 12, height: 12)).boundingRect
    #expect(long.height > 5)
  }

  @Test("should fit the viewport into the frame and centre it")
  func fitsAndCentres() {
    // A 10 by 10 square in a 10 by 10 viewport, drawn into a 40 by 20 frame: scaled by 2 to
    // the frame's height and centred across its width.
    let path = VectorPath("M0,0H10V10H0Z", viewport: CGSize(width: 10, height: 10))
      .path(in: CGRect(x: 0, y: 0, width: 40, height: 20))

    #expect(path.boundingRect == CGRect(x: 10, y: 0, width: 20, height: 20))
  }

  @Test("should read the drawables the app draws")
  func appDrawables() {
    for data in NyxLogo.pathData {
      #expect(VectorPath.parse(data)?.isEmpty == false)
    }
  }
}
