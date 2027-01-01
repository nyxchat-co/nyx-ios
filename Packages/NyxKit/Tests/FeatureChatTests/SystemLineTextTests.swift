import Foundation
import NyxDesignSystem
import NyxL10n
import NyxProtocol
import Testing

@testable import FeatureChat

/// The sentences of a system line: nyx-android's `SystemLineText`.
@Suite
struct SystemLineTextTests {
  private static let english = Locale(identifier: "en_US")

  @Test("a duration is the largest whole unit that holds it exactly")
  func durationUnits() {
    #expect(ChatTimerSheet.duration(300, locale: Self.english) == "5 minutes")
    #expect(ChatTimerSheet.duration(3_600, locale: Self.english) == "1 hour")
    #expect(ChatTimerSheet.duration(86_400, locale: Self.english) == "1 day")
    #expect(ChatTimerSheet.duration(604_800, locale: Self.english) == "1 week")
    #expect(ChatTimerSheet.duration(172_800, locale: Self.english) == "2 days")
    #expect(ChatTimerSheet.duration(90, locale: Self.english) == "90 seconds")
  }

  @Test("the timer sentence names who set it, or no one when it is unknown")
  func timerSentences() {
    let set = SystemLine.timerChanged(secs: 3_600, byDid: "did:peer:2.Ez6LSpAlice")
    let off = SystemLine.timerChanged(secs: 0, byDid: nil)

    #expect(
      SystemLineText.of(set, byName: nil, byOwn: true, locale: Self.english)
        == L10n.string(.chatTimerSetYou, "1 hour"))
    #expect(
      SystemLineText.of(set, byName: "Alice", byOwn: false, locale: Self.english)
        == L10n.string(.chatTimerSetOther, "Alice", "1 hour"))
    #expect(
      SystemLineText.of(set, byName: nil, byOwn: false, locale: Self.english)
        == L10n.string(.chatTimerSetUnknown, "1 hour"))
    #expect(
      SystemLineText.of(off, byName: nil, byOwn: true, locale: Self.english)
        == L10n.string(.chatTimerOffYou))
    #expect(
      SystemLineText.of(off, byName: "Alice", byOwn: false, locale: Self.english)
        == L10n.string(.chatTimerOffOther, "Alice"))
    #expect(
      SystemLineText.of(off, byName: nil, byOwn: false, locale: Self.english)
        == L10n.string(.chatTimerOffUnknown))
  }

  @Test("a member line says who joined, left, was removed and by whom, or is the admin now")
  func memberSentences() {
    let rows:
      [(line: SystemLine, byName: String?, byOwn: Bool, memberName: String, expected: String)] = [
        (
          .memberChanged(event: .joined, memberDid: "did:a", byDid: nil), nil, false, "Alice",
          "Alice joined the group."
        ),
        (
          .memberChanged(event: .left, memberDid: "did:a", byDid: nil), nil, false, "Alice",
          "Alice left the group."
        ),
        (
          .memberChanged(event: .removed, memberDid: "did:a", byDid: "did:me"), "Me", true,
          "Alice", "You removed Alice from the group."
        ),
        (
          .memberChanged(event: .removed, memberDid: "did:a", byDid: "did:b"), "Bob", false,
          "Alice", "Bob removed Alice from the group."
        ),
        (
          .memberChanged(event: .admin, memberDid: "did:a", byDid: nil), nil, false, "Alice",
          "Alice is now the admin."
        ),
        (
          .memberChanged(event: .admin, memberDid: "did:me", byDid: nil), nil, true, "Me",
          "You are now the admin."
        ),
      ]
    for row in rows {
      #expect(
        SystemLineText.of(
          row.line, byName: row.byName, byOwn: row.byOwn, memberName: row.memberName,
          locale: Self.english) == row.expected)
    }
  }
}
