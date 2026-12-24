import Testing

@testable import NyxDesignSystem

@Suite struct NoticeToneIconTests {
  @Test func errorShowsTheExclamationMarkAndSuccessTheCheck() {
    #expect(NoticeTone.error.glowIcon == .exclamationMark)
    #expect(NoticeTone.success.glowIcon == .check)
  }
}
