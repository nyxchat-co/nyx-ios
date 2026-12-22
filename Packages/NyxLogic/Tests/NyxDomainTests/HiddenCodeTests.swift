import NyxLogicTestSupport
import Testing

@testable import NyxDomain

/// What a secret code may be, and the reveal that opens the hidden list (nyx-android's
/// `HiddenRevealTest`).
struct HiddenCodeTests {
  @Test("should take four to eight ASCII digits as a code")
  func validCodes() {
    for code in ["1234", "00000000", "9876543", "0000"] {
      #expect(HiddenCodePolicy.isValid(code), "\(code)")
    }
  }

  @Test("should refuse a code of another length or with another character")
  func invalidCodes() {
    for code in ["", "123", "123456789", "12 34", "12a4", "١٢٣٤", "１２３４", "12\u{301}34", "-1234"] {
      #expect(!HiddenCodePolicy.isValid(code), "\(code)")
    }
  }

  @Test("should count a code's length in UTF-16 code units, as Kotlin does")
  func codeUnits() {
    // One character to Swift, four code units: never a digit anyway
    #expect(!HiddenCodePolicy.isValid("😀😀"))
    #expect(!HiddenCodePolicy.isValid("12😀"))
  }

  @Test("should allow 20 guesses of an unlocked session")
  func budget() {
    #expect(HiddenCodePolicy.maxFailedGuesses == 20)
    #expect(HiddenCodePolicy.minLength == 4 && HiddenCodePolicy.maxLength == 8)
  }

  @Test("should start concealed, open on reveal and close on conceal")
  func revealCycle() {
    let reveal = HiddenReveal()
    #expect(!reveal.isRevealed)

    reveal.reveal()
    #expect(reveal.isRevealed)

    reveal.conceal()
    #expect(!reveal.isRevealed)
  }

  @Test("should be concealed by the app lock")
  @MainActor
  func lockConceals() {
    let reveal = HiddenReveal()
    reveal.reveal()

    reveal.onLocked()

    #expect(!reveal.isRevealed)
  }

  @Test("should tell an observer of each change, the current value first")
  func observe() async {
    let reveal = HiddenReveal()
    var values: [Bool] = []
    var stream = reveal.revealed.makeAsyncIterator()

    values.append(await stream.next() ?? true)
    reveal.reveal()
    values.append(await stream.next() ?? false)
    reveal.conceal()
    values.append(await stream.next() ?? true)

    #expect(values == [false, true, false])
  }
}
