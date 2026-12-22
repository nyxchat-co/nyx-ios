import NyxL10n
import Testing

@testable import NyxAttachments

/// `TransferNotifications` (`docs/protocols/attachments.md`, "On the device"): one fixed title per
/// phase, in the app's language, and nothing of what moves. nyx-android has no test of its own for
/// `TransferNotifications`; these cases are iOS's own.
@Suite
struct TransferNotificationsTests {
  @Test("should title each phase with its fixed text in the app's language")
  func titlesEachPhase() {
    let notifications = TransferNotifications()
    #expect(notifications.of(.prepare) == L10n.string(.notificationTransferPreparing))
    #expect(notifications.of(.upload) == L10n.string(.notificationTransferSending))
    #expect(notifications.of(.download) == L10n.string(.notificationTransferDownloading))
    #expect(notifications.preparing() == notifications.of(.prepare))
    #expect(notifications.sending() == notifications.of(.upload))
    #expect(notifications.downloading() == notifications.of(.download))
  }

  @Test("should ask for nothing but the three fixed keys")
  func readsOnlyFixedKeys() {
    let notifications = TransferNotifications(text: { "[\($0.rawValue)]" })
    #expect(
      TransferPhase.allCases.map(notifications.of) == [
        "[notification_transfer_preparing]", "[notification_transfer_sending]",
        "[notification_transfer_downloading]",
      ])
  }
}
