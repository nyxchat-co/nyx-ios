import Foundation
import NyxDomain
import UserNotifications

/// The content of a wake alert (`docs/protocols/push.md`, "What a woken app does"): the alert the
/// mediator sent, with the neutral `loc-key` text in the system's language, rewritten to the texts
/// of the kinds it carries in the app's language. The body holds the texts; the title and the
/// subtitle are empty, so nothing but the fixed texts shows. The sound and the rest of the content
/// stay as they came. The `userInfo` marks what the alert shows, so the next wake reads it back.
/// What the app knows about the chats that a wake alert may use, read from the push state: a wake
/// names no chat, so it is quiet only when every chat that can wake the phone is muted, and opens
/// a chat only when there is one.
public struct WakePresentation: Sendable, Hashable {
  /// Every chat that can wake this phone is muted for a time.
  public var quiet: Bool
  /// The internal id of the one chat that can wake this phone, or nil.
  public var chat: String?

  public init(quiet: Bool, chat: String?) {
    self.quiet = quiet
    self.chat = chat
  }

  /// No hint: the alert is shown as it came.
  public static let plain = WakePresentation(quiet: false, chat: nil)
}

public enum WakeContent {
  /// The `userInfo` key of every wake alert the extension delivers: the raw values of the kinds the
  /// alert shows, in the order it shows them. Its presence marks a wake alert.
  public static let kindsKey = "nyx.kinds"

  /// The `userInfo` key of the raw values of the kinds the alert shows that the push state does
  /// not hold (`WakeAlert.kinds`'s `unrecorded`), in the order it shows them.
  public static let unrecordedKey = "nyx.unrecorded"

  /// The `userInfo` key of the raw values of the kinds the alert took over from one that was
  /// already on screen for `freshFor`. A new alert replaces the one before and takes its own date, so
  /// without this a kind that waits for longer looks as new as the wake.
  public static let olderKey = "nyx.older"

  /// How long after its delivery a wake alert can be the start of the group call that rings: the
  /// ring follows the start's wake by its spread of up to 3 s and the push services' own delays.
  public static let freshFor: TimeInterval = 8

  /// The `userInfo` key of the internal id of the one chat a wake alert opens when tapped.
  public static let chatKey = "nyx.wakeChat"

  /// The content that shows `alert`, from the `original` content of the push. With a quiet
  /// `presentation` and only message kinds to show, the alert has no sound and is passive, so it
  /// waits in Notification Center without a banner; a lone chat kind names the one chat. An alert
  /// that shows "Call ended" is passive and has no sound either. `older` are the kinds of the alert
  /// it replaces that were on screen for long (`older(in:deliveredAt:now:)`).
  public static func content(
    for alert: WakeAlert,
    from original: UNNotificationContent,
    texts: WakeTexts,
    presentation: WakePresentation = .plain,
    older: Set<NotificationKind> = []
  ) -> UNNotificationContent {
    guard case .kinds(let kinds, let unrecorded) = alert else { return original }
    let shown = kinds.isEmpty ? [.message] : WakeTexts.ordered(kinds)
    let content: UNMutableNotificationContent
    if let copy = original.mutableCopy() as? UNMutableNotificationContent {
      content = copy
    } else {
      content = UNMutableNotificationContent()
      content.sound = .default
    }
    content.title = ""
    content.subtitle = ""
    content.body = texts.text(for: shown)
    content.userInfo[kindsKey] = shown.map(\.rawValue)
    content.userInfo[unrecordedKey] = shown.filter(unrecorded.contains).map(\.rawValue)
    content.userInfo[olderKey] = shown.filter(older.contains).map(\.rawValue)
    // "Call ended" is only ever the one new kind of its wake, so it never needs a sound.
    let quiet = presentation.quiet && shown.allSatisfy { $0 == .chat || $0 == .message }
    if quiet || shown.contains(.callEnded) {
      content.sound = nil
      content.interruptionLevel = .passive
    }
    if shown == [.chat], let chat = presentation.chat { content.userInfo[chatKey] = chat }
    return content
  }

  /// What the wake alert of `content` shows, or nil when it is not a wake alert this extension
  /// delivered. A kind this app does not know is dropped.
  public static func alert(of content: UNNotificationContent) -> WakeAlert? {
    guard let names = content.userInfo[kindsKey] as? [String] else { return nil }
    let unrecorded = content.userInfo[unrecordedKey] as? [String] ?? []
    return .kinds(kinds(named: names), unrecorded: Set(kinds(named: unrecorded)))
  }

  /// The kinds of the wake alert `content`, delivered at `date`, that a new one replacing it `now`
  /// takes over as older: all of them after `freshFor`, before it the ones it took over itself.
  public static func older(
    in content: UNNotificationContent, deliveredAt date: Date, now: Date = Date()
  ) -> Set<NotificationKind> {
    let isFresh = now.timeIntervalSince(date) < freshFor
    let names = content.userInfo[isFresh ? olderKey : kindsKey] as? [String]
    return Set(kinds(named: names ?? []))
  }

  /// Whether `content` is a wake alert this extension delivered.
  public static func isWakeAlert(_ content: UNNotificationContent) -> Bool {
    alert(of: content) != nil
  }

  /// The kinds `names` names, a name this app does not know dropped.
  private static func kinds(named names: [String]) -> [NotificationKind] {
    names.compactMap { name in
      NotificationKind.allCases.first { Array($0.rawValue.utf8) == Array(name.utf8) }
    }
  }
}

/// Hands one push's content to the system once (`UNNotificationServiceExtension`): the first of
/// `deliver(_:)` and `expire()` wins, and the other does nothing. `expire()` is for
/// `serviceExtensionTimeWillExpire`, at the end of the extension's time budget: it delivers the
/// neutral "New message", so a wake that could not be handled in time still shows the text of a
/// wake the app cannot read, in the app's language. That text is marked as unrecorded, since it
/// writes nothing, whatever the handler recorded meanwhile. Safe from any thread.
public final class WakeDelivery: @unchecked Sendable {
  // `contentHandler` is only taken under `lock`; `original` and `texts` never change.
  private let lock = NSLock()
  private var contentHandler: ((UNNotificationContent) -> Void)?
  private let original: UNNotificationContent
  private let texts: WakeTexts
  private let presentation: WakePresentation

  /// A delivery of the push whose content is `content` to `contentHandler`.
  public init(
    content: UNNotificationContent,
    texts: WakeTexts = WakeTexts(),
    presentation: WakePresentation = .plain,
    contentHandler: @escaping (UNNotificationContent) -> Void
  ) {
    self.original = content
    self.texts = texts
    self.presentation = presentation
    self.contentHandler = contentHandler
  }

  /// Delivers the content that shows `alert`, unless something was delivered already. `older` as in
  /// `WakeContent.content(for:from:texts:presentation:older:)`.
  public func deliver(_ alert: WakeAlert, older: Set<NotificationKind> = []) {
    let handler: ((UNNotificationContent) -> Void)? = lock.withLock {
      defer { contentHandler = nil }
      return contentHandler
    }
    handler?(
      WakeContent.content(
        for: alert, from: original, texts: texts, presentation: presentation, older: older))
  }

  /// Delivers the neutral "New message", unless something was delivered already.
  public func expire() {
    deliver(.neutralUnrecorded)
  }
}
