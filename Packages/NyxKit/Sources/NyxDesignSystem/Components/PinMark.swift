import SwiftUI

/// What a `PinMark` is playing: a digit arriving, or a digit leaving for the empty ring.
struct PinMarkEvent: Equatable {
  enum Kind: Equatable {
    case append
    case delete
  }

  /// How long either animation runs.
  static let duration: TimeInterval = 0.35  // `pinMarkFillDuration`

  let kind: Kind
  /// When the event was made, which is when the clock below starts ticking.
  let created: Date
  /// When the animation itself begins, after any stagger; `nil` when it is not to be seen.
  let start: Date?

  /// An event that has already played to its end.
  static func resting(_ kind: Kind) -> PinMarkEvent {
    PinMarkEvent(kind: kind, created: .now, start: nil)
  }

  /// A `kind` event at `now`, begun `delay` seconds later; with Reduce Motion on it is already at
  /// its end.
  static func play(
    _ kind: Kind, delay: TimeInterval, reduceMotion: Bool, now: Date = .now
  ) -> PinMarkEvent {
    PinMarkEvent(kind: kind, created: now, start: reduceMotion ? nil : now + delay)
  }

  /// How far into the animation `date` is, in milliseconds.
  func milliseconds(at date: Date) -> Double {
    guard let start else { return Self.duration * 1000 }
    return min(max(date.timeIntervalSince(start), 0), Self.duration) * 1000
  }
}

/// The frames of an event, one every 60th of a second from its creation to its end, then no more,
/// so a still row costs nothing.
private struct PinMarkSchedule: TimelineSchedule {
  let event: PinMarkEvent

  func entries(from startDate: Date, mode: Mode) -> [Date] {
    guard let start = event.start else { return [event.created] }
    let end = start.addingTimeInterval(PinMarkEvent.duration)
    let frames = Int(end.timeIntervalSince(event.created) * 60) + 1
    return (0...frames).map { event.created.addingTimeInterval(Double($0) / 60) }
  }
}

/// A cubic Bezier easing from (0, 0) to (1, 1) with control points (x1, y1) and (x2, y2).
struct PinCurve {
  let x1, y1, x2, y2: Double

  func value(at progress: Double) -> Double {
    let x = min(max(progress, 0), 1)
    var low = 0.0
    var high = 1.0
    for _ in 0..<24 {
      let mid = (low + high) / 2
      if Self.bezier(mid, x1, x2) < x { low = mid } else { high = mid }
    }
    return Self.bezier((low + high) / 2, y1, y2)
  }

  private static func bezier(_ t: Double, _ p1: Double, _ p2: Double) -> Double {
    let u = 1 - t
    return 3 * u * u * t * p1 + 3 * u * t * t * p2 + t * t * t
  }

  /// The shape's shrink after it has popped in.
  static let shrink = PinCurve(x1: 0.7, y1: 0, x2: 0.6, y2: 1)
  /// The blob settling into the asterisk.
  static let settle = PinCurve(x1: 0.3, y1: 0, x2: 0.8, y2: 1)
}

/// One of the six marks of `PinIndicators`: a hollow asterisk until its digit is entered, a filled one after.
struct PinMark: View {
  /// When the shape has fully popped in, in milliseconds.
  private static let popEnd = 67.0
  /// The end of the append animation.
  private static let appendEnd = PinMarkEvent.duration * 1000
  /// How small the shape ends, as a fraction of its full size, inside the asterisk.
  private static let shapeEndScale = 0.25
  /// How much smaller than the shape the blob starts.
  private static let blobScale = 0.93
  /// The filled asterisk's end of the delete shrink and where the ring starts to grow, in milliseconds.
  private static let shrinkEnd = 150.0
  private static let fillShrunkScale = 0.43
  private static let ringStartScale = 0.65
  private static let ringLineUnits = 1.5

  /// The star of the digit; `nil` while the slot is empty.
  let star: PinStar?
  let filled: Bool
  let isError: Bool
  /// How long to wait before the dot starts leaving, so a cleared row goes one mark at a time.
  let clearDelay: TimeInterval
  let reduceMotion: Bool
  /// Points to a cell unit.
  let unit: Double
  let palette: NyxPalette

  @State private var event: PinMarkEvent
  /// Whether the dot was the error red while it was on show, so it fades out in that colour.
  @State private var dotIsError: Bool

  init(
    star: PinStar?, filled: Bool, isError: Bool, clearDelay: TimeInterval,
    reduceMotion: Bool, unit: Double, palette: NyxPalette
  ) {
    self.star = star
    self.filled = filled
    self.isError = isError
    self.clearDelay = clearDelay
    self.reduceMotion = reduceMotion
    self.unit = unit
    self.palette = palette
    _event = State(initialValue: .resting(filled ? .append : .delete))
    _dotIsError = State(initialValue: isError && filled)
  }

  var body: some View {
    TimelineView(PinMarkSchedule(event: event)) { context in
      frame(atMilliseconds: event.milliseconds(at: context.date))
    }
    .frame(width: PinStar.cellUnits * unit, height: PinStar.cellUnits * unit)
    .onChange(of: filled) { _, isFilled in
      dotIsError = isError
      event = .play(
        isFilled ? .append : .delete, delay: isFilled ? 0 : clearDelay, reduceMotion: reduceMotion)
    }
    .onChange(of: isError) { _, nowError in
      if filled { dotIsError = nowError }
    }
  }

  private var dotColor: Color {
    PinIndicators.markColor(isError: dotIsError, in: palette).color
  }

  private func frame(atMilliseconds ms: Double) -> some View {
    ZStack {
      switch event.kind {
      case .append: append(atMilliseconds: ms)
      case .delete: delete(atMilliseconds: ms)
      }
    }
  }

  /// The shape pops in over 67 ms, then shrinks on `PinCurve.shrink` while the blob, which shows
  /// from 67 ms, eases from 0.93 of the shape to the asterisk on `PinCurve.settle`.
  private func append(atMilliseconds ms: Double) -> some View {
    let popping = ms < Self.popEnd
    let progress = popping ? 0 : (ms - Self.popEnd) / (Self.appendEnd - Self.popEnd)
    let shapeScale =
      popping
      ? ms / Self.popEnd : 1 - (1 - Self.shapeEndScale) * PinCurve.shrink.value(at: progress)
    let settled = PinCurve.settle.value(at: progress)
    guard let radii = star?.radii, ms < Self.appendEnd else {
      return AnyView(filledAsterisk(scale: unit, color: dotColor))
    }
    let blob = zip(radii, PinStar.asteriskRadii).map { shape, target in
      let from = shape * Self.blobScale
      return from + (target - from) * settled
    }
    return AnyView(
      ZStack {
        PinMarkShape(radii: radii, scale: unit * shapeScale).fill(dotColor)
        if !popping {
          PinMarkShape(radii: blob, scale: unit).fill(dotColor)
          PinMarkShape(radii: blob, scale: unit).stroke(
            dotColor,
            style: StrokeStyle(lineWidth: Self.ringLineUnits * unit * settled, lineJoin: .round))
        }
      })
  }

  /// The asterisk filled, with the outline's stroke added so it is as big as the empty slot. The
  /// stroke is `ringLineUnits` wide at a scale of `unit`.
  private func filledAsterisk(scale: Double, color: Color) -> some View {
    ZStack {
      PinAsteriskShape(scale: scale).fill(color)
      PinAsteriskShape(scale: scale).stroke(
        color, style: StrokeStyle(lineWidth: Self.ringLineUnits * scale, lineJoin: .round))
    }
  }

  /// The filled asterisk shrinks to 0.43 over 150 ms, then fades over the next 200 ms, while the
  /// outline, there from the start at 0.65, grows to full over those 200 ms. All linear.
  private func delete(atMilliseconds ms: Double) -> some View {
    let shrinking = min(ms / Self.shrinkEnd, 1)
    let fading = max(ms - Self.shrinkEnd, 0) / (Self.appendEnd - Self.shrinkEnd)
    let dotScale = 1 - (1 - Self.fillShrunkScale) * shrinking
    let ringScale = Self.ringStartScale + (1 - Self.ringStartScale) * fading
    return ZStack {
      PinAsteriskShape(scale: unit * ringScale)
        .stroke(
          palette.content.color,
          style: StrokeStyle(
            lineWidth: Self.ringLineUnits * unit * ringScale, lineJoin: .round))
      filledAsterisk(scale: unit * dotScale, color: dotColor)
        .compositingGroup()
        .opacity(1 - fading)
    }
  }
}
