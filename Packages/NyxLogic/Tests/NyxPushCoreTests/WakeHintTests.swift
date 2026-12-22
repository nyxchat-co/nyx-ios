import Foundation
import NyxDomain
import Testing
import UserNotifications

@testable import NyxL10n
@testable import NyxPushCore

/// Pins what a message wake may know about the chats: quiet only while every chat that can wake the
/// phone is muted for a time, a named chat only when there is exactly one; and what the alert does
/// with it: no sound and a passive level for a quiet wake, never for a connection, and the chat id
/// in the alert's `userInfo` only for a lone chat kind.
@Suite(.timeLimit(.minutes(1)))
struct WakeHintTests {
  private static let now: Int64 = 1_000_000
  private static let hour: Int64 = 3_600_000

  private func chat(
    _ id: String, muted: Int64? = nil, hidden: Bool = false, direct: Bool = true
  ) -> WakeChat {
    WakeChat(id: id, mutedUntilMs: muted, isHidden: hidden, isDirect: direct)
  }

  @Test("should be quiet until the first mute ends while every waking chat is muted")
  func quietWhileAllMuted() {
    let hint = WakeHint.of(
      [chat("a", muted: Self.now + 2 * Self.hour), chat("b", muted: Self.now + Self.hour)],
      nowMs: Self.now)

    #expect(hint.quietUntilMs == Self.now + Self.hour)
  }

  @Test("should not be quiet while one chat is unmuted or its mute has run out")
  func notQuiet() {
    let open = WakeHint.of([chat("a", muted: Self.now + Self.hour), chat("b")], nowMs: Self.now)
    let ended = WakeHint.of(
      [chat("a", muted: Self.now + Self.hour), chat("b", muted: Self.now - 1)], nowMs: Self.now)

    #expect(open.quietUntilMs == 0)
    #expect(ended.quietUntilMs == 0)
  }

  @Test("should name only the one visible direct chat, never a group or a hidden chat")
  func soleChat() {
    #expect(WakeHint.of([chat("a")], nowMs: Self.now).soleChat == "a")
    #expect(WakeHint.of([chat("a"), chat("b")], nowMs: Self.now).soleChat == nil)
    #expect(WakeHint.of([chat("g", direct: false)], nowMs: Self.now).soleChat == nil)
    #expect(WakeHint.of([chat("a", hidden: true)], nowMs: Self.now).soleChat == nil)
    // a hidden chat leaves no trace: the same answer as without it
    #expect(WakeHint.of([chat("a"), chat("h", hidden: true)], nowMs: Self.now).soleChat == "a")
    #expect(WakeHint.of([], nowMs: Self.now).soleChat == nil)
  }

  private func content(
    _ kinds: [NotificationKind], _ presentation: WakePresentation
  ) throws -> UNNotificationContent {
    let defaults = try #require(UserDefaults(suiteName: "NyxPushCoreTests.\(UUID().uuidString)"))
    let localizer = Localizer(defaults: defaults, systemLanguages: { ["en-US"] })
    localizer.preferredLanguage = .english
    let pushed = UNMutableNotificationContent()
    pushed.sound = .default
    return WakeContent.content(
      for: .kinds(kinds), from: pushed, texts: WakeTexts(localizer: localizer),
      presentation: presentation)
  }

  @Test("should show a quiet chat wake without a sound and passively")
  func quietAlert() throws {
    let content = try content([.chat], WakePresentation(quiet: true, chat: nil))

    #expect(content.sound == nil)
    #expect(content.interruptionLevel == .passive)
  }

  @Test("should keep the sound for a connection, quiet or not")
  func connectionStaysLoud() throws {
    let content = try content([.chat, .connection], WakePresentation(quiet: true, chat: nil))

    #expect(content.sound != nil)
    #expect(content.interruptionLevel == .active)
  }

  @Test("should name the one chat in a lone chat alert and never in a mixed one")
  func chatInAlert() throws {
    let presentation = WakePresentation(quiet: false, chat: "chat-1")

    #expect(try content([.chat], presentation).userInfo[WakeContent.chatKey] as? String == "chat-1")
    #expect(try content([.chat, .connection], presentation).userInfo[WakeContent.chatKey] == nil)
  }
}
