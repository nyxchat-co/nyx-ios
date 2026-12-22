import NyxProtocol
import Testing

/// `AndroidText.parseLong(_:)` and `AndroidText.parseInt(_:)`, Kotlin's `toLong()` and `toInt()`:
/// the readings `Long.parseLong` and `Integer.parseInt` give on Android, for the modules outside
/// NyxProtocol that read numbers they stored as text.
struct AndroidTextNumberTests {
  @Test("reads a sign and the decimal digits of any script, as Long.parseLong does")
  func readsLongs() {
    #expect(AndroidText.parseLong("20000") == 20_000)
    #expect(AndroidText.parseLong("+7") == 7)
    #expect(AndroidText.parseLong("-7") == -7)
    #expect(AndroidText.parseLong("\u{661}\u{662}") == 12)
    #expect(AndroidText.parseLong("9223372036854775807") == .max)
    #expect(AndroidText.parseLong("-9223372036854775808") == .min)
  }

  @Test("gives nil where Long.parseLong throws")
  func refusesLongs() {
    for text in ["", "+", "-", " 1", "1 ", "1.0", "0x10", "not a day", "9223372036854775808"] {
      #expect(AndroidText.parseLong(text) == nil, "\(text)")
    }
  }

  @Test("reads within the Int range only, as Integer.parseInt does")
  func readsInts() {
    #expect(AndroidText.parseInt("50") == 50)
    #expect(AndroidText.parseInt("2147483647") == .max)
    #expect(AndroidText.parseInt("-2147483648") == .min)
    #expect(AndroidText.parseInt("2147483648") == nil)
    #expect(AndroidText.parseInt("") == nil)
  }
}
