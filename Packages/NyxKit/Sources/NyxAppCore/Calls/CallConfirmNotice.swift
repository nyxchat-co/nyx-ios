import UserNotifications

/// The "Open Nyx to confirm this call" notice: a call answered on the system's surface waits for
/// the IP question, which only the open app can ask. A tap on it is a plain launch.
enum CallConfirmNotice {
  private static let identifier = "nyx.call.confirm"

  static func show(_ shown: Bool, title: String) async {
    let center = UNUserNotificationCenter.current()
    guard shown else {
      center.removeDeliveredNotifications(withIdentifiers: [identifier])
      return
    }
    // Asked for again as the call moves from its ring to its answer: it alerts once
    let isUp = await center.deliveredNotifications().contains {
      $0.request.identifier == identifier
    }
    if isUp { return }
    // Generic, like the other call notices: no name, no mailbox
    let content = UNMutableNotificationContent()
    content.title = title
    content.interruptionLevel = .timeSensitive
    let request = UNNotificationRequest(identifier: identifier, content: content, trigger: nil)
    try? await center.add(request)
  }
}
