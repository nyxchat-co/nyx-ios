import NyxPushCore
import UserNotifications
import os

/// The notification service extension: what a push wake shows (`docs/protocols/push.md`, "The
/// push", the push protocol). Every wake arrives as an alert with `mutable-content: 1`, the neutral
/// `loc-key` text and the sealed payload `p`; this extension opens `p` with the device push key and
/// shows the texts of the kinds it carries in the app's language, or the neutral "New message".
///
/// It is thin: `PushWakeHandler` decides what the alert shows, from the push state of the app group
/// and the device push keys of the shared Keychain group, and `WakeDelivery` hands the content to
/// the system once. Every wake alert has the collapse id `m`, so it replaces the one before, and
/// it shows the kinds of the one on screen that still show too (plan O3). The extension never
/// touches the database, Navia or the KeyGate: it links NyxPushCore and NyxL10n only
/// (`NSEKeyFreeTests`). When the time budget runs out first, it delivers the neutral text.
final class NotificationService: UNNotificationServiceExtension {
  private let delivery = OSAllocatedUnfairLock<WakeDelivery?>(initialState: nil)

  override func didReceive(
    _ request: UNNotificationRequest,
    withContentHandler contentHandler: @escaping (UNNotificationContent) -> Void
  ) {
    let handler = PushWakeHandler.appGroup()
    let delivery = WakeDelivery(
      content: request.content, presentation: handler?.presentation() ?? .plain,
      contentHandler: contentHandler)
    self.delivery.withLock { $0 = delivery }
    let data = WakePayload.data(of: request.content.userInfo)
    UNUserNotificationCenter.current().getDeliveredNotifications { delivered in
      let onScreen = delivered.lazy.compactMap { WakeContent.alert(of: $0.request.content) }.first
      let alert =
        handler?.onMessage(data, onScreen: onScreen) ?? .neutralUnrecorded
      delivery.deliver(alert)
    }
  }

  override func serviceExtensionTimeWillExpire() {
    delivery.withLock { $0 }?.expire()
  }
}
