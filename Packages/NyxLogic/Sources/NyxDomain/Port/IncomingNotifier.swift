/// How the inbound handlers tell the person holding the phone that something arrived while Nyx was
/// not in front of them (`docs/protocols/push.md`, "What a woken app does"). The handlers decide
/// what was stored; the UI layer decides how that looks.
///
/// Only the inbound handlers call it, so nothing this device sends posts a notification.
public protocol IncomingNotifier: Sendable {
  /// Something of `kind` was stored. Posts that kind's fixed notification while the app is not in
  /// the foreground, and nothing while it is. Never throws.
  func notifyIncoming(_ kind: NotificationKind)
}

/// Takes back what `IncomingNotifier` posted once the user has seen what it announces
/// (`docs/protocols/push.md`, "What a woken app does": each kind's notification stays until the
/// user opens the list that shows it, the chat list for chat messages and connections, the Whistles
/// tab for whistle messages).
///
/// A port of its own rather than part of `IncomingNotifier`, so the inbound handlers stay the only
/// callers that can post.
///
/// The app lock calls neither function: what was posted before or after the lock stays in
/// Notification Center until the user is past the PIN and on the list that shows it (R7).
public protocol IncomingNotificationsClearer: Sendable {
  /// Removes the notifications of `kinds` and forgets when they last alerted; the others stay as
  /// they are. For a list on screen with the kinds it shows, and for a logout with all of them.
  /// Never throws.
  func clearIncoming(_ kinds: Set<NotificationKind>)

  /// Keeps the notifications but forgets when they last alerted, so the next arrival of each kind
  /// alerts even while its notification still shows. For the app's return to the foreground: an
  /// arrival after the user has been in the app is news again. Never throws.
  func forgetAlerts()
}

extension IncomingNotificationsClearer {
  /// `clearIncoming(_:)` for every kind.
  public func clearIncoming() {
    clearIncoming(Set(NotificationKind.allCases))
  }
}

/// How a push wake shows what it announced (`docs/protocols/push.md`, "The push"): the only thing a
/// wake does. It shares the notifications of `IncomingNotifier`, one per kind.
///
/// A port of its own rather than part of `IncomingNotifier`: a wake posts in the foreground too,
/// silently, where a stored arrival posts nothing, and the push registrar asks it whether a message
/// wake can show at all.
public protocol WakeNotifier: Sendable {
  /// A wake announced `kinds`: posts the notification of each, every time, duplicates included.
  /// In the foreground it posts silently; outside it, a kind's notification alerts as a stored
  /// arrival's does. Nothing without the user's permission. Never throws.
  func notifyWake(_ kinds: Set<NotificationKind>)

  /// Whether a message wake can show: notifications are allowed and their alerts are on. The
  /// registrar registers `message` only while this holds. Asynchronous, where Android's is
  /// not, because iOS hands out the notification settings only through a callback. Never throws.
  func canShowMessageWakes() async -> Bool
}

/// Raises the system's notification permission dialog, with no Nyx screen in front of it
/// (`docs/protocols/push.md`, "Registration"), and reports what the user allowed there. The UI
/// layer implements it.
public protocol NotificationPermissionPrompter: Sendable {
  /// One element each time the user allows notifications in the dialog. The push registration
  /// registers message wakes only while they can show, and the dialog is usually still open
  /// when the first connection after the PIN brings it up to date, so the connection's start-up
  /// brings it up to date again on each grant.
  ///
  /// Hot: each access returns a new stream that sees only the grants made while it is iterated.
  var grants: AsyncStream<Void> { get }

  /// Shows the dialog the next time the app is in the foreground.
  func requestNotificationPermission()
}
