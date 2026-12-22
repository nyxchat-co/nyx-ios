import Foundation
import NyxL10n
import UserNotifications

/// How a share staged by the extension reaches the app: the extension opens `appLink`, and where
/// the system does not let it, posts a notification the user taps, which the app takes back.
///
/// The notification is generic: it names no file and no text, carries nothing of the share, and
/// reads the same whether or not the app is locked. It shows its banner, since the user is waiting
/// for it, and makes no sound. It has one fixed identifier, so a second share replaces the first and one
/// notification waits at most. The app withdraws it once it has taken the share or the share has
/// lapsed, and a wipe withdraws it too.
public struct ShareHandoff: Sendable {
  public static let identifier = "nyx.share.staged"
  /// The category the app tells the notification by when it is tapped.
  public static let categoryIdentifier = "nyx.share.staged"
  /// A Universal Link of the app that carries nothing: it only brings Nyx to the front.
  public static let appLink = {
    var link = URLComponents()
    link.scheme = "https"
    link.host = "invite.nyxchat.co"
    link.path = "/i"
    link.fragment = "share"
    guard let url = link.url else { preconditionFailure("the link of the app is not a URL") }
    return url
  }()

  private let center: any ShareHandoffCenter

  public init(center: any ShareHandoffCenter = SystemShareHandoffCenter()) {
    self.center = center
  }

  /// Posts the notification at once.
  public func announce() async {
    await center.post(
      identifier: Self.identifier, category: Self.categoryIdentifier,
      body: L10n.string(.shareNotificationOpenToFinish))
  }

  /// The extension's message after a share was staged: it points at the notification only when
  /// notifications may be shown.
  public func stagedMessage() async -> L10nKey {
    Self.stagedMessage(notificationsAllowed: await center.allowsNotifications())
  }

  static func stagedMessage(notificationsAllowed: Bool) -> L10nKey {
    notificationsAllowed ? .shareExtensionTapNotification : .shareExtensionOpenNyx
  }

  /// Takes the notification back, delivered or not.
  public func withdraw() {
    center.withdraw(identifier: Self.identifier)
  }
}

/// What `ShareHandoff` needs from the system's notification center.
public protocol ShareHandoffCenter: Sendable {
  func post(identifier: String, category: String, body: String) async
  func withdraw(identifier: String)
  /// Whether the app may show notifications at all.
  func allowsNotifications() async -> Bool
}

public struct SystemShareHandoffCenter: ShareHandoffCenter {
  public init() {}

  /// `UNUserNotificationCenter.current()` traps outside an app or extension bundle, as in a test
  /// runner, where there is no notification to post or take back.
  private static let hasCenter = ["app", "appex"].contains(Bundle.main.bundleURL.pathExtension)

  /// A refused permission or a failed post leaves the share staged: the user can still open Nyx.
  public func post(identifier: String, category: String, body: String) async {
    guard Self.hasCenter else { return }
    let content = UNMutableNotificationContent()
    content.body = body
    content.categoryIdentifier = category
    content.sound = nil
    content.interruptionLevel = .active
    try? await UNUserNotificationCenter.current().add(
      UNNotificationRequest(identifier: identifier, content: content, trigger: nil))
  }

  public func withdraw(identifier: String) {
    guard Self.hasCenter else { return }
    let center = UNUserNotificationCenter.current()
    center.removeDeliveredNotifications(withIdentifiers: [identifier])
    center.removePendingNotificationRequests(withIdentifiers: [identifier])
  }

  public func allowsNotifications() async -> Bool {
    guard Self.hasCenter else { return false }
    let settings = await UNUserNotificationCenter.current().notificationSettings()
    return switch settings.authorizationStatus {
    case .authorized, .provisional, .ephemeral: true
    case .denied, .notDetermined: false
    @unknown default: false
    }
  }
}
