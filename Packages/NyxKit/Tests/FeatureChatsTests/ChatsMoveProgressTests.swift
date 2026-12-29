import NyxDomain
import NyxL10n
import Testing

@testable import FeatureChats

/// The strip above the chat list shows the move onto mailboxes at Maximum and the move back below
/// it, and only while a chat is left to move.
struct ChatsMoveProgressTests {
  struct Row: Sendable {
    let atMaximum: Bool
    let moved: Int
    let total: Int
    let shown: Bool
  }

  private static let rows = [
    Row(atMaximum: true, moved: 0, total: 2, shown: true),
    Row(atMaximum: true, moved: 1, total: 3, shown: true),
    Row(atMaximum: true, moved: 2, total: 2, shown: false),
    Row(atMaximum: true, moved: 0, total: 0, shown: false),
    // Below Maximum `moved` is the chats still on a mailbox: none, so nothing to move back
    Row(atMaximum: false, moved: 0, total: 2, shown: false),
    Row(atMaximum: false, moved: 1, total: 2, shown: true),
    Row(atMaximum: false, moved: 2, total: 2, shown: true),
  ]

  @Test(arguments: rows)
  @MainActor
  func showsTheCountOnlyWhileChatsAreLeftToMove(row: Row) {
    let progress = MailboxMigrationProgress(moved: row.moved, total: row.total)
    let visible = ChatsViewModel.visibleMove(atMaximum: row.atMaximum, progress: progress)
    #expect((visible != nil) == row.shown)
  }

  @Test
  @MainActor
  func countsTheChatsMovedBackBelowMaximum() {
    let progress = MailboxMigrationProgress(moved: 1, total: 3, waitingBack: 1)

    let visible = ChatsViewModel.visibleMove(atMaximum: false, progress: progress)

    #expect(visible == MailboxMigrationProgress(moved: 2, total: 3, waiting: 1, back: true))
  }

  @Test
  @MainActor
  func leavesOutTheChatsWhoseContactDidNotFollow() {
    let left = MailboxMigrationProgress(moved: 2, total: 5, quiet: 1)
    #expect(
      ChatsViewModel.visibleMove(atMaximum: true, progress: left)
        == MailboxMigrationProgress(moved: 2, total: 4))

    let done = MailboxMigrationProgress(moved: 4, total: 5, quiet: 1)
    #expect(ChatsViewModel.visibleMove(atMaximum: true, progress: done) == nil)

    let back = MailboxMigrationProgress(moved: 1, total: 5, quietBack: 1)
    #expect(ChatsViewModel.visibleMove(atMaximum: false, progress: back) == nil)
  }

  @Test(arguments: [
    (false, false, L10nKey.maxAnonymityListBanner),
    (false, true, .maxAnonymityListBannerWaiting),
    (true, false, .maxAnonymityListBannerBack),
    (true, true, .maxAnonymityListBannerBackWaiting),
  ])
  func wordsTheStripForItsDirection(back: Bool, onlyWaiting: Bool, key: L10nKey) {
    let move = MailboxMigrationProgress(
      moved: 0, total: 1, waiting: onlyWaiting ? 1 : 0, back: back)

    #expect(ChatsStateView.bannerKey(move) == key)
  }

  @Test
  @MainActor
  func showsNothingBeforeTheFirstReading() {
    #expect(ChatsViewModel.visibleMove(atMaximum: true, progress: nil) == nil)
  }

  @Test(arguments: [(1, 3, 2, true), (1, 3, 1, false), (0, 2, 0, false)])
  func saysWaitingOnlyWhenEveryChatLeftWaitsForItsContact(
    moved: Int, total: Int, waiting: Int, onlyWaiting: Bool
  ) {
    let progress = MailboxMigrationProgress(moved: moved, total: total, waiting: waiting)
    #expect(progress.onlyWaiting == onlyWaiting)
  }
}
