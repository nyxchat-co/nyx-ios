import Testing

@testable import NyxDesignSystem

@Suite
struct MessageTextScaleTests {
  @Test("a scaled bubble style multiplies its size and line height, and leaves the rest")
  func scalesSizeAndLineHeight() {
    let style = NyxTypography.chatMessageBody.scaled(by: 1.3)

    #expect(abs(style.fontSize - NyxTypography.chatTextSize * 1.3) < 0.001)
    #expect(abs(style.lineHeight - .ui(22) * 1.3) < 0.001)
    #expect(style.fontFamily == NyxTypography.chatMessageBody.fontFamily)
    #expect(NyxTypography.chatMessageBody.scaled(by: 1) == NyxTypography.chatMessageBody)
  }
}
