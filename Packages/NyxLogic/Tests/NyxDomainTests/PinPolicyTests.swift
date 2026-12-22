import NyxFoundation
import Testing

@testable import NyxDomain

/// `PinPolicy`: what the app accepts as a PIN. Ported from nyx-android's `PinPolicyTest`.
@Suite
struct PinPolicyTests {
  @Test("the length is the app's constant")
  func length() {
    #expect(PinPolicy.length == 6)
    #expect(PinPolicy.length == AppConstants.Security.pinLength)
  }

  @Test("takes six digits", arguments: ["123456", "000000", "987650"])
  func accepts(pin: String) {
    #expect(PinPolicy.isValid(pin))
  }

  @Test(
    "refuses anything that is not exactly six ASCII digits",
    arguments: [
      "", "1", "12345", "1234567", "12345a", "abcdef", "12 456", "      ", "12\n456",
      "١٢٣٤٥٦",  // Arabic-Indic digits are no '0'...'9'
      "12345\u{1D7CE}",  // six characters but seven UTF-16 units
      "😀😀😀",
    ])
  func refuses(pin: String) {
    #expect(!PinPolicy.isValid(pin))
  }
}
