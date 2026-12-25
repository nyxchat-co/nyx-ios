import NyxDomain
import NyxL10n
import Testing

@testable import FeatureSettings

struct TorSettingsCopyTests {
  @Test(
    "should say the saved webtunnel lines cannot be reached when every route failed with them",
    arguments: [
      (true, L10nKey.torFailureUnreachableWebtunnel), (false, .torFailureUnreachableSnowflake),
    ])
  func unreachableNamesTheBridge(hasLines: Bool, key: L10nKey) {
    let reason = TorSettingsCopy.reason(
      .other, route: TorRouteState(unreachable: true), hasLines: hasLines)

    #expect(reason == L10n.string(key))
  }

  @Test(
    "should show the move until every chat moved, with why the rest has not",
    arguments: [
      (0, 1, 1, "0 of 1 chats moved", "Waiting for the other person to open Nyx."),
      (0, 1, 0, "0 of 1 chats moved", "The rest move one at a time over the coming days."),
      (1, 1, 0, nil, nil),
    ] as [(Int, Int, Int, String?, String?)])
  func moveProgress(moved: Int, total: Int, waiting: Int, count: String?, note: String?) {
    let move = MailboxMigrationProgress(moved: moved, total: total, waiting: waiting)
      .shown(atMaximum: true)
    #expect(move.map(TorSettingsCopy.progress) == count)
    #expect(move.map(TorSettingsCopy.progressNote) == note)
  }

  @Test("should count every chat, and say nothing of the contacts when only quiet chats are left")
  func quietChatsStayCounted() {
    let move = MailboxMigrationProgress(moved: 4, total: 5, quiet: 1).shown(atMaximum: true)

    #expect(move.map(TorSettingsCopy.progress) == "4 of 5 chats moved")
    #expect(
      move.map(TorSettingsCopy.progressNote)
        == "The rest move on their own. You don't need to do anything.")
  }

  @Test(
    "should show the move back below Maximum with the chats that are off their mailbox",
    arguments: [
      (1, 3, 0, "2 of 3 chats moved back", "The rest move back one at a time while Nyx is open."),
      (2, 3, 1, "1 of 3 chats moved back", "Waiting for the other person to open Nyx."),
    ] as [(Int, Int, Int, String, String)])
  func moveBackProgress(onMailbox: Int, total: Int, waitingBack: Int, count: String, note: String) {
    let move = MailboxMigrationProgress(moved: onMailbox, total: total, waitingBack: waitingBack)
      .shown(atMaximum: false)
    #expect(move.map(TorSettingsCopy.progress) == count)
    #expect(move.map(TorSettingsCopy.progressNote) == note)
  }
}
