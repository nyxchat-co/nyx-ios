import NyxDomain
import NyxL10n

/// The texts of a wake alert (`docs/protocols/push.md`, "What a woken app does"): each kind's fixed
/// text from the string catalog, in the app's language, the one picked in the app (kept in the app
/// group's defaults, which the extension reads) or else the system's. These are the strings
/// nyx-android's `SystemIncomingNotifier` shows, one notification per kind; no text names a sender,
/// a conversation, an organisation or a count.
///
/// A chat, a whistle and a wake the app cannot read all show the neutral "New message", as on
/// Android, so nothing on the lock screen says the phone holds a whistle. The kind stays in the
/// notification's `userInfo`, which the app routes a tap by and the lock screen never shows.
///
/// iOS shows one alert where Android shows one notification per kind (plan O3), so the alert shows
/// the text of each kind it carries, in the order Android posts them, joined by `separator`; a text
/// two kinds share shows once.
public struct WakeTexts: Sendable {
  /// What stands between the texts of two kinds.
  public static let separator = " · "

  private let localizer: Localizer

  /// The texts as `localizer` looks them up.
  public init(localizer: Localizer = .shared) {
    self.localizer = localizer
  }

  /// The catalog key of `kind`'s text, Android's string resource.
  public static func key(for kind: NotificationKind) -> L10nKey {
    switch kind {
    case .chat, .whistle, .message: .notificationNewMessage
    case .connection: .notificationConnection
    case .reaction: .notificationReactionBody
    case .missedCall, .missedGroupCall: .callNotificationMissed
    case .callEnded: .callEnded
    }
  }

  /// The text of `kind`.
  public func text(for kind: NotificationKind) -> String {
    localizer.string(Self.key(for: kind))
  }

  /// The texts of `kinds`, each once, in the order of `NotificationKind.allCases` (chat, whistle,
  /// connection, the neutral kind), where kinds with one text show it once at its first kind; the
  /// neutral text alone when `kinds` is empty.
  public func text(for kinds: some Sequence<NotificationKind>) -> String {
    var keys: [L10nKey] = []
    for kind in Self.ordered(kinds) where !keys.contains(Self.key(for: kind)) {
      keys.append(Self.key(for: kind))
    }
    guard !keys.isEmpty else { return neutral }
    return keys.map { localizer.string($0) }.joined(separator: Self.separator)
  }

  /// The neutral "New message", for a wake the app cannot read.
  public var neutral: String { text(for: .message) }

  /// `kinds`, each once, in the order of `NotificationKind.allCases`.
  public static func ordered(_ kinds: some Sequence<NotificationKind>) -> [NotificationKind] {
    let set = Set(kinds)
    return NotificationKind.allCases.filter(set.contains)
  }
}
