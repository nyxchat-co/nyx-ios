import Testing

@testable import NyxDesignSystem

struct FormatShortFileSizeTests {
  @Test("zero bytes read as a number, not as a word")
  func zeroIsNumeric() {
    #expect(formatShortFileSize(0).hasPrefix("0 "))
  }
}
