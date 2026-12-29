import Foundation
import NyxDomain
import NyxPushCore

/// Keeps "New message" off the screen while a VoIP push rings (`docs/protocols/group-calls.md`,
/// "Ring wake"): the start of a group call wakes the phone as a message does, so the lock screen
/// would show a call and a message for the one call. Before the unlock nothing says what a wake was
/// for, so every wake alert that shows only "New message" and came from `WakeContent.freshFor`
/// before the ring until its end is taken off, whatever it was for. One that waits for longer
/// stays, and so does one that shows another kind too, since an alert cannot be edited.
///
/// It may have been a message, so it is put back without a sound once the ring is over, unless the
/// person opened the app, a "Missed call" stands there, or the session is open and has nothing
/// unread. What was taken off is kept in memory only.
public actor RingNotices {
  public struct Ports: Sendable {
    /// Whether the ring of a push is on: it rings, or its answer waits for the PIN or the call.
    let isRinging: @Sendable () async -> Bool
    /// Whether the app is on screen and unlocked.
    let isOpened: @Sendable () async -> Bool
    /// The steps of the mediator's queue while nothing of it is being worked on, nil while
    /// something is or with no authenticated connection.
    let queueSteps: @Sendable () -> Int?
    /// Whether the open session says that no chat has anything unread.
    let isAllRead: @Sendable () async -> Bool
    /// Keeps the process running for the work after the ring, which may be all that did.
    let inBackgroundTime: @Sendable (@Sendable () async -> Void) async -> Void
    let now: @Sendable () -> Date
    let sleep: @Sendable (Duration) async -> Void

    public init(
      isRinging: @escaping @Sendable () async -> Bool,
      isOpened: @escaping @Sendable () async -> Bool,
      queueSteps: @escaping @Sendable () -> Int?,
      isAllRead: @escaping @Sendable () async -> Bool,
      inBackgroundTime: @escaping @Sendable (@Sendable () async -> Void) async -> Void,
      now: @escaping @Sendable () -> Date = { Date() },
      sleep: @escaping @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) }
    ) {
      self.isRinging = isRinging
      self.isOpened = isOpened
      self.queueSteps = queueSteps
      self.isAllRead = isAllRead
      self.inBackgroundTime = inBackgroundTime
      self.now = now
      self.sleep = sleep
    }
  }

  /// The system tells an app behind of no delivery, so the screen is read this often.
  static let pollPeriod = Duration.milliseconds(250)
  /// How long after the ring its "Missed call" can take: the extension records the cancel, which
  /// ends the ring, before the system shows its alert.
  static let missedCallWait = Duration.seconds(3)

  private static let messageKinds: Set<NotificationKind> = [.chat, .message]
  private static let missedKinds: Set<NotificationKind> = [.missedCall, .missedGroupCall]

  private let center: any UserNotificationCenter
  private let notifier: SystemIncomingNotifier
  private let ports: Ports
  private var isWatching = false
  private var held: Set<NotificationKind> = []

  public init(center: any UserNotificationCenter, notifier: SystemIncomingNotifier, ports: Ports) {
    self.center = center
    self.notifier = notifier
    self.ports = ports
  }

  /// A push's call was reported to the system. Returns when its ring is over and what it owes is
  /// settled. A ring that comes meanwhile is watched by the call before it.
  public func ringStarted() async {
    guard !isWatching else { return }
    isWatching = true
    defer { isWatching = false }
    held = []
    let begun = ports.now()
    while true {
      if await ports.isRinging() {
        if await ports.isOpened() { return }
        await takeOff(since: begun.addingTimeInterval(-WakeContent.freshFor))
        await ports.sleep(Self.pollPeriod)
      } else if held.isEmpty {
        return
      } else {
        await ports.inBackgroundTime { await self.settle(since: begun) }
      }
    }
  }

  private func takeOff(since: Date) async {
    for notification in await center.deliveredNotifications() where notification.date >= since {
      guard case .kinds(let kinds, _) = notification.wakeAlert,
        Self.messageKinds.isSuperset(of: kinds), notification.olderKinds.isEmpty
      else { continue }
      center.removeNotifications(withIdentifiers: [notification.identifier])
      held.formUnion(kinds)
    }
  }

  private func settle(since begun: Date) async {
    // A connection just made is idle too, before its first delivery
    let steps = ports.queueSteps()
    await ports.sleep(Self.missedCallWait)
    guard await !ports.isRinging() else { return }
    let owed = held
    held = []
    if await ports.isOpened() { return }
    if await showsMissedCall(since: begun) { return }
    if let steps, steps == ports.queueSteps(), await ports.isAllRead() { return }
    // Both say "New message"
    await notifier.putBack(owed.contains(.chat) ? .chat : .message)
  }

  private func showsMissedCall(since begun: Date) async -> Bool {
    let own = Self.missedKinds.map(SystemIncomingNotifier.identifier)
    return await center.deliveredNotifications().contains { notification in
      guard notification.date >= begun else { return false }
      if own.contains(notification.identifier) { return true }
      guard case .kinds(let kinds, _) = notification.wakeAlert else { return false }
      return !Self.missedKinds.intersection(kinds).subtracting(notification.olderKinds).isEmpty
    }
  }
}
