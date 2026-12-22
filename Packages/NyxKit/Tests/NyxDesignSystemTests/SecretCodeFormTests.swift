import Testing

@testable import NyxDesignSystem

/// What the secret code form lets into its entries.
@MainActor
struct SecretCodeFormTests {
  @Test("the entries take digits only, at most eight, whatever is typed or pasted")
  func digitsOnly() {
    #expect(SecretCodeForm.digits("48a2 9") == "4829")
    #expect(SecretCodeForm.digits("١٢٣٤") == "")
    #expect(SecretCodeForm.digits("1234567890") == "12345678")
    #expect(SecretCodeForm.digits("") == "")
  }
}
