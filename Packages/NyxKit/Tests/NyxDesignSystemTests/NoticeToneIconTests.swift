import Testing

@testable import NyxDesignSystem

@Suite struct NoticeToneIconTests {
  @Test func errorShowsTheCrossAndSuccessTheCheck() {
    #expect(NoticeTone.error.glowIcon == .x)
    #expect(NoticeTone.success.glowIcon == .check)
  }
}
