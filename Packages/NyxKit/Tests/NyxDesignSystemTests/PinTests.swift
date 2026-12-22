import Foundation
import NyxDomain
import Testing

@testable import NyxDesignSystem

/// `PinIndicators`: the cases of nyx-android's `PinIndicatorsTest`, and the colour of each dot.
struct PinIndicatorsTests {
  @Test("no digit entered reports zero")
  func emptyPin() {
    #expect(enteredPinDigitCount("") == 0)
  }

  @Test("a partial PIN reports its digit count")
  func partialPin() {
    #expect(enteredPinDigitCount("123") == 3)
  }

  @Test("a complete PIN reports the full count of six")
  func completePin() {
    #expect(pinIndicatorCount == 6)
    #expect(enteredPinDigitCount("123456") == 6)
  }

  @Test("a draft longer than the row clamps to the indicator count")
  func longerDraft() {
    #expect(enteredPinDigitCount("1234567") == 6)
  }

  @Test("a custom indicator count is honoured")
  func customCount() {
    #expect(enteredPinDigitCount("123456", indicatorCount: 4) == 4)
  }

  @Test("the count is in UTF-16 code units, as Kotlin's String.length")
  func utf16Count() {
    // One emoji is two UTF-16 code units.
    #expect(enteredPinDigitCount("1\u{1F600}") == 3)
  }

  @Test("dots and rings are the content colour, the dot is the error red while the PIN is wrong")
  func markColors() {
    #expect(PinIndicators.markColor(isError: false, in: .dark).argb == 0xFFFF_FFFF)
    #expect(PinIndicators.markColor(isError: true, in: .dark).argb == 0xFFEF_4444)
  }
}

/// `PinKeyboard`'s keys: the layout of `PinKeyboard.kt` and what a press of each key reports.
struct PinKeyboardTests {
  @Test("the keys are 1 to 9 in three rows, then a blank, 0 and the backspace")
  func layout() {
    #expect(
      PinKeyboardKey.rows == [
        [.digit("1"), .digit("2"), .digit("3")],
        [.digit("4"), .digit("5"), .digit("6")],
        [.digit("7"), .digit("8"), .digit("9")],
        [nil, .digit("0"), .backspace],
      ]
    )
  }

  @Test("the keyboard has no biometric key: every key is a digit or the backspace")
  func noBiometricKey() {
    let keys = PinKeyboardKey.rows.flatMap { $0 }.compactMap { $0 }
    #expect(keys.count == 11)
    let digits = keys.compactMap { key -> Character? in
      if case .digit(let digit) = key { return digit }
      return nil
    }
    #expect(digits.sorted() == Array("0123456789"))
    #expect(keys.filter { $0 == .backspace }.count == 1)
    // The one blank slot is left of 0.
    #expect(PinKeyboardKey.rows.flatMap { $0 }.filter { $0 == nil }.count == 1)
  }

  @Test("a digit key reports its digit and never the backspace")
  func digitPress() {
    for digit in "0123456789" {
      var pressed: [String] = []
      var backspaces = 0
      PinKeyboardKey.digit(digit).press(
        onKeyPress: { pressed.append($0) }, onBackspace: { backspaces += 1 })
      #expect(pressed == [String(digit)])
      #expect(backspaces == 0)
    }
  }

  @Test("the backspace key reports a backspace and no digit")
  func backspacePress() {
    var pressed: [String] = []
    var backspaces = 0
    PinKeyboardKey.backspace.press(
      onKeyPress: { pressed.append($0) }, onBackspace: { backspaces += 1 })
    #expect(pressed.isEmpty)
    #expect(backspaces == 1)
  }

  @Test("each key has the Android test tag as its accessibility identifier")
  func identifiers() {
    #expect(PinKeyboardKey.digit("7").accessibilityIdentifier == "pin_key_7")
    #expect(PinKeyboardKey.digit("0").accessibilityIdentifier == "pin_key_0")
    #expect(PinKeyboardKey.backspace.accessibilityIdentifier == "pin_key_backspace")
  }
}

/// The stars of `PinIndicators`: which one a slot gets, and how they move.
struct PinShapeTests {
  @Test("consecutive slots never show the same star")
  func neighboursDiffer() {
    var generator = SeededGenerator(seed: 7)
    for _ in 0..<200 {
      let stars = PinStarSlots(count: pinIndicatorCount)
        .stars(entered: pinIndicatorCount, using: &generator)
      for (a, b) in zip(stars, stars.dropFirst()) { #expect(a != b) }
    }
  }

  @Test("a slot keeps its star while its digit stays")
  func slotKeepsStar() {
    var generator = SeededGenerator(seed: 3)
    let slots = PinStarSlots(count: pinIndicatorCount)
    let two = slots.stars(entered: 2, using: &generator)
    #expect(slots.stars(entered: 2, using: &generator) == two)
    let four = slots.stars(entered: 4, using: &generator)
    #expect(Array(four.prefix(2)) == Array(two.prefix(2)))
    #expect(four[4] == nil)
  }

  @Test("a deleted slot forgets its star and may draw another on retype")
  func retypeDraws() {
    var generator = SeededGenerator(seed: 5)
    let slots = PinStarSlots(count: pinIndicatorCount)
    _ = slots.stars(entered: 3, using: &generator)
    #expect(slots.stars(entered: 2, using: &generator)[2] == nil)
    let retyped = Set(
      (0..<200).map { _ -> PinStar? in
        _ = slots.stars(entered: 2, using: &generator)
        return slots.stars(entered: 3, using: &generator)[2]
      })
    #expect(retyped.count > 1)
  }

  @Test("every star is drawn from the random source alone")
  func everyStarDrawn() {
    var generator = SeededGenerator(seed: 11)
    let seen = Set((0..<500).map { _ in PinStar.next(after: nil, using: &generator) })
    #expect(seen == Set(PinStar.allCases))
  }

  @Test("every star is sampled at the same count, reaches the same radius and fits the cell")
  func sameOuterRadius() {
    for star in PinStar.allCases {
      #expect(star.radii.count == PinStar.sampleCount)
      #expect(abs((star.radii.max() ?? 0) - PinStar.outerRadius) < 1e-9)
      #expect(
        star.radii.allSatisfy {
          $0 > (PinStar.asteriskRadii.max() ?? 0) && $0 <= PinStar.cellUnits / 2
        })
    }
  }

  @Test(
    "the asterisk every star ends as is sampled at the same count and stays inside its arm reach")
  func asteriskIsTheEnd() {
    #expect(PinStar.asteriskRadii.count == PinStar.sampleCount)
    #expect(abs((PinStar.asteriskRadii.max() ?? 0) - PinStar.asteriskRadius) < 0.05)
    #expect(abs((PinStar.asteriskRadii.min() ?? 0) - 2 * PinStar.asteriskHalfWidth) < 0.05)
  }

  @Test("a PIN animation plays unless Reduce Motion is on, and then it is already at its end")
  func reduceMotionIsStatic() {
    let now = Date()
    let still = PinMarkEvent.play(.append, delay: 0, reduceMotion: true, now: now)
    #expect(still.start == nil)
    #expect(still.milliseconds(at: now) == 350)
    let moving = PinMarkEvent.play(.delete, delay: 0.066, reduceMotion: false, now: now)
    #expect(moving.milliseconds(at: now) == 0)
    #expect(moving.milliseconds(at: now.addingTimeInterval(0.066 + 1)) == 350)
  }

  @Test("the easing curves run from 0 to 1 and stay between")
  func curves() {
    for curve in [PinCurve.shrink, PinCurve.settle] {
      #expect(abs(curve.value(at: 0)) < 1e-6)
      #expect(abs(curve.value(at: 1) - 1) < 1e-6)
      #expect(curve.value(at: 0.5) > 0 && curve.value(at: 0.5) < 1)
    }
  }
}

/// A generator that gives the same numbers for the same seed (SplitMix64).
private struct SeededGenerator: RandomNumberGenerator {
  var state: UInt64

  init(seed: UInt64) { state = seed }

  mutating func next() -> UInt64 {
    state &+= 0x9E37_79B9_7F4A_7C15
    var z = state
    z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
    z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
    return z ^ (z >> 31)
  }
}
