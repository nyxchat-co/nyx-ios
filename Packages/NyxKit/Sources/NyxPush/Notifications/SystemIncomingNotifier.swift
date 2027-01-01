import Foundation
import NyxDomain
import NyxFoundation
import NyxPushCore
import os

/// `IncomingNotifier` over the system's notifications (`docs/protocols/push.md`, "What a woken app
/// does"), the `WakeNotifier` of push wakes, and the `IncomingNotificationsClearer` that takes them
/// back.
///
/// Each `NotificationKind` has one local notification of its own, under a fixed identifier and a
/// thread of its own, with one fixed text in the app's language (`WakeTexts`) as its body and
/// nothing else: no sender, no conversation, no organisation, no count. A new arrival of a kind
/// replaces that kind's notification, so Notification Center holds at most one per kind. It
/// alerts when it appears, and an update alerts again at most once per `realertInterval`; in
/// between it updates passively, without a sound. Its `userInfo` names the kind
/// (`SystemUserNotificationCenter.kindKey`), for the app's tap handling to route by, as Android
/// routes it: the chat list for a chat message, a connection or the neutral "New message", the
/// Whistles tab for a whistle message, the Calls tab for a missed call. The notifications stay
/// until they are tapped, the user swipes them away, or `clearIncoming(_:)` runs for their kind.
///
/// A stored arrival posts nothing while the app is in the foreground; a wake posts there too,
/// passively (`notifyWake(_:)`). Nothing is posted while the user does not allow notifications.
///
/// iOS shows a push wake as an alert of the notification service extension, which this type does
/// not post: the extension coalesces the kinds of every wake into one alert (plan O3) and records
/// them in the push state (`PushState.kindsShown`). Clearing a kind also takes it out of that
/// record, so the next wake alert drops it, and takes off the screen every wake alert whose kinds
/// have all been cleared, now or before; one that shows another kind too stays, since an alert
/// cannot be edited.
///
/// A missed call's notice is also told which call it was posted for, so that it can be withdrawn
/// (`withdrawMissed(_:callID:)`) once none of the calls it stands for is left. That record is in
/// memory: a notice it knows nothing of stays.
///
/// The protocols' calls return at once and never throw. The work runs after them, one call at a
/// time in the order they were made, since the system's center answers asynchronously, where
/// Android's answers at once. Safe from any thread.
public final class SystemIncomingNotifier: IncomingNotifier, WakeNotifier,
  IncomingNotificationsClearer
{
  /// An update to a kind's notification on screen alerts at most once in this long.
  public static let realertInterval: Duration = .seconds(30 * 60)

  /// The prefix of each kind's thread identifier, Android's group key.
  static let threadPrefix = "com.nyx.nyxchat.notification."

  private let worker: Worker
  private let jobs: AsyncStream<Job>.Continuation
  private let isInForeground: @Sendable () -> Bool

  /// The notifier of `center`, recording what it clears in `pushState` (the app group's push
  /// state, or nil without one), with the texts of `texts`, and `visibility` saying whether the
  /// app is in the foreground. Constructing it asks the system nothing.
  public convenience init(
    center: any UserNotificationCenter,
    pushState: PushStateStore?,
    visibility: any AppVisibility,
    texts: WakeTexts = WakeTexts()
  ) {
    self.init(
      center: center, pushState: pushState, texts: texts,
      isInForeground: { visibility.isVisible() }, clock: SystemClock(), log: NyxLog(.push))
  }

  init(
    center: any UserNotificationCenter,
    pushState: PushStateStore?,
    texts: WakeTexts,
    isInForeground: @escaping @Sendable () -> Bool,
    clock: any NyxClock,
    log: NyxLog
  ) {
    let worker = Worker(
      center: center, pushState: pushState, texts: texts, clock: clock, log: log)
    let (stream, jobs) = AsyncStream.makeStream(of: Job.self)
    self.worker = worker
    self.jobs = jobs
    self.isInForeground = isInForeground
    Task {
      for await job in stream {
        await worker.run(job)
      }
    }
  }

  deinit {
    jobs.finish()
  }

  /// The identifier of `kind`'s notification: one fixed identifier per kind. It never leaves the
  /// app, so each kind keeps its own and is replaced and cleared on its own.
  public static func identifier(for kind: NotificationKind) -> String {
    switch kind {
    case .chat: "nyx.kind.chat"
    case .whistle: "nyx.kind.whistle"
    case .connection: "nyx.kind.connection"
    case .message: "nyx.kind.message"
    case .reaction: "nyx.kind.reaction"
    case .missedCall: "nyx.kind.missedCall"
    case .callEnded: "nyx.kind.callEnded"
    case .missedGroupCall: "nyx.kind.missedGroupCall"
    }
  }

  /// The thread of `kind`'s notification, Android's notification group. The lock screen stacks
  /// by thread, so a chat, a whistle and an unreadable wake, which all say "New message", share
  /// one: nothing tells a whistle from a chat.
  public static func threadIdentifier(for kind: NotificationKind) -> String {
    switch kind {
    case .chat, .whistle, .message: threadPrefix + "chat"
    case .connection: threadPrefix + "connection"
    case .reaction: threadPrefix + "reaction"
    case .missedCall, .callEnded, .missedGroupCall: threadPrefix + "call"
    }
  }

  public func notifyIncoming(_ kind: NotificationKind) {
    guard !isInForeground() else { return }
    jobs.yield(.incoming(kind))
  }

  /// Posts the notification of each of `kinds`, every time, duplicates included, in the
  /// order of `NotificationKind.allCases`. In the foreground each posts passively and leaves the
  /// alert interval as it is; outside it, each alerts as a stored arrival of its kind does.
  public func notifyWake(_ kinds: Set<NotificationKind>) {
    jobs.yield(.wake(kinds, passively: isInForeground()))
  }

  /// Posts the notification of `kind` without a sound, for what arrived long after it was sent;
  /// nothing while the app is in the foreground.
  public func notifyQuietly(_ kind: NotificationKind) {
    guard !isInForeground() else { return }
    jobs.yield(.wake([kind], passively: true))
  }

  /// Posts the notification of `kind` again, without a sound, for one that was taken off the screen
  /// and is owed after all. Returns once it is posted.
  public func putBack(_ kind: NotificationKind) async {
    jobs.yield(.wake([kind], passively: true))
    await idle()
  }

  /// Notifications allowed, and their alerts on, where every wake shows.
  public func canShowMessageWakes() async -> Bool {
    await worker.center.settings().showsNotifications
  }

  /// Takes off the screen the notifications of `kinds` only, and the wake alerts left with no kind
  /// the user has not seen, and takes `kinds` out of the push state's `kindsShown`.
  public func clearIncoming(_ kinds: Set<NotificationKind>) {
    jobs.yield(.clear(kinds))
  }

  /// Posts the missed-call notification of `kind` for the call `callID`, nil where nothing names
  /// it; nothing while the app is in the foreground.
  public func notifyMissed(_ kind: NotificationKind, callID: String?) {
    guard !isInForeground() else { return }
    jobs.yield(.missed(kind, callID: callID, post: nil))
  }

  /// The same for a notification of `kind` the caller builds itself and `post` shows, under the
  /// kind's identifier.
  public func postMissed(
    _ kind: NotificationKind, callID: String?, post: @escaping @Sendable () async -> Void
  ) {
    jobs.yield(.missed(kind, callID: callID, post: post))
  }

  /// The call `callID` is no longer to be told of. The notification of `kind` posted here goes once
  /// it stands for no call; a wake alert of the extension is left as it is.
  public func withdrawMissed(_ kind: NotificationKind, callID: String) {
    jobs.yield(.withdrawMissed(kind, callID: callID))
  }

  public func forgetAlerts() {
    jobs.yield(.forgetAlerts)
  }

  /// Returns once every call made before it has run: for the tests, which read the center after,
  /// and for a background task, which must not end before its notifications are posted.
  public func idle() async {
    await withCheckedContinuation { continuation in
      jobs.yield(.barrier(continuation))
    }
  }

  // MARK: - The work

  /// One call, as it is queued.
  private enum Job: Sendable {
    case incoming(NotificationKind)
    case wake(Set<NotificationKind>, passively: Bool)
    case clear(Set<NotificationKind>)
    case missed(NotificationKind, callID: String?, post: (@Sendable () async -> Void)?)
    case withdrawMissed(NotificationKind, callID: String)
    case forgetAlerts
    case barrier(CheckedContinuation<Void, Never>)
  }

  /// What the missed-call notification of one kind stands for.
  private struct Covered {
    var calls: Set<String> = []
    /// It stands for a call that nothing can name too, so it is never withdrawn.
    var hasUnnamed = false
  }

  /// Runs the calls one at a time. Only its job loop calls `run(_:)`, so the alert times are read
  /// and written by one job at a time, as Android's are under their lock.
  private final class Worker: Sendable {
    let center: any UserNotificationCenter
    private let pushState: PushStateStore?
    private let texts: WakeTexts
    private let clock: any NyxClock
    private let log: NyxLog

    /// When each kind last alerted, on the monotonic clock. Memory only, like the token.
    private let lastAlertAt = OSAllocatedUnfairLock<[NotificationKind: ContinuousClock.Instant]>(
      initialState: [:])
    private let covered = OSAllocatedUnfairLock<[NotificationKind: Covered]>(initialState: [:])

    init(
      center: any UserNotificationCenter, pushState: PushStateStore?, texts: WakeTexts,
      clock: any NyxClock, log: NyxLog
    ) {
      self.center = center
      self.pushState = pushState
      self.texts = texts
      self.clock = clock
      self.log = log
    }

    func run(_ job: Job) async {
      switch job {
      case .incoming(let kind):
        await notifyIncoming(kind)
      case .wake(let kinds, let passively):
        await notifyWake(kinds, passively: passively)
      case .clear(let kinds):
        await clearIncoming(kinds)
      case .missed(let kind, let callID, let post):
        await notifyMissed(kind, callID: callID, post: post)
      case .withdrawMissed(let kind, let callID):
        withdrawMissed(kind, callID: callID)
      case .forgetAlerts:
        lastAlertAt.withLock { $0.removeAll() }
      case .barrier(let continuation):
        continuation.resume()
      }
    }

    private func notifyIncoming(_ kind: NotificationKind) async {
      guard await center.settings().allowsNotifications else { return }
      await cover(kind, callID: nil)
      await add(kind)
    }

    private func add(_ kind: NotificationKind) async {
      let alerts = await shouldAlert(kind)
      do {
        try await center.add(notification(of: kind, alerts: alerts))
      } catch {
        // The inbound handler that called this went on to its receipt either way. The type only.
        log.warning("Notification not posted: \(errorTypeName(error))")
      }
    }

    private func notifyWake(_ kinds: Set<NotificationKind>, passively: Bool) async {
      guard await center.settings().allowsNotifications else { return }
      for kind in WakeTexts.ordered(kinds) {
        await cover(kind, callID: nil)
        var alerts = false
        if !passively { alerts = await shouldAlert(kind) }
        do {
          try await center.add(notification(of: kind, alerts: alerts))
        } catch {
          log.warning("Wake notification not posted: \(errorTypeName(error))")
          return
        }
      }
    }

    private func notifyMissed(
      _ kind: NotificationKind, callID: String?, post: (@Sendable () async -> Void)?
    ) async {
      guard await center.settings().allowsNotifications else { return }
      await cover(kind, callID: callID)
      if let post { await post() } else { await add(kind) }
    }

    /// Records, before a post of a missed call's `kind`, what the notification stands for from now
    /// on. One that is gone from the screen stands for nothing any more; one on the screen that was
    /// not recorded here stands for calls that nothing can name.
    private func cover(_ kind: NotificationKind, callID: String?) async {
      guard kind == .missedCall || kind == .missedGroupCall else { return }
      let isShowing = await isShowing(kind)
      covered.withLock { covered in
        var notice = isShowing ? covered[kind] ?? Covered(hasUnnamed: true) : Covered()
        if let callID { notice.calls.insert(callID) } else { notice.hasUnnamed = true }
        covered[kind] = notice
      }
    }

    private func withdrawMissed(_ kind: NotificationKind, callID: String) {
      let isEmpty = covered.withLock { covered -> Bool in
        guard var notice = covered[kind], notice.calls.remove(callID) != nil else { return false }
        covered[kind] = notice
        return notice.calls.isEmpty && !notice.hasUnnamed
      }
      guard isEmpty else { return }
      covered.withLock { $0[kind] = nil }
      center.removeNotifications(withIdentifiers: [SystemIncomingNotifier.identifier(for: kind)])
      lastAlertAt.withLock { $0[kind] = nil }
    }

    private func isShowing(_ kind: NotificationKind) async -> Bool {
      let identifier = SystemIncomingNotifier.identifier(for: kind)
      return await center.deliveredNotifications().contains { $0.identifier == identifier }
    }

    private func clearIncoming(_ kinds: Set<NotificationKind>) async {
      covered.withLock { covered in
        for kind in kinds { covered[kind] = nil }
      }
      let ordered = WakeTexts.ordered(kinds)
      center.removeNotifications(withIdentifiers: ordered.map(SystemIncomingNotifier.identifier))
      lastAlertAt.withLock { times in
        for kind in ordered { times[kind] = nil }
      }
      do {
        try pushState?.update { state in
          var next = state
          next.kindsShown.subtract(kinds)
          return next
        }
      } catch {
        log.warning("Wake kinds not cleared: \(errorTypeName(error))")
      }
      // Read in this order: the extension records a kind before the alert that shows it is delivered
      let delivered = await center.deliveredNotifications()
      let recorded = pushState?.read().kindsShown ?? Set(NotificationKind.allCases)
      let wakeAlerts = delivered.filter { notification in
        guard case .kinds(let shown, let unrecorded) = notification.wakeAlert else { return false }
        return recorded.union(unrecorded).subtracting(kinds).isDisjoint(with: shown)
      }
      if !wakeAlerts.isEmpty {
        center.removeNotifications(withIdentifiers: wakeAlerts.map(\.identifier))
      }
    }

    /// Whether this post of `kind` alerts. A kind whose notification is not on screen alerts in
    /// any case; one that is alerts again only once `realertInterval` has passed since it last
    /// did, or when nothing is known of its last alert (`forgetAlerts()`).
    private func shouldAlert(_ kind: NotificationKind) async -> Bool {
      let now = clock.monotonicNow
      let showing = await isShowing(kind)
      return lastAlertAt.withLock { times in
        let alert =
          !showing
          || times[kind].map { $0.duration(to: now) >= SystemIncomingNotifier.realertInterval }
            ?? true
        if alert { times[kind] = now }
        return alert
      }
    }

    private func notification(of kind: NotificationKind, alerts: Bool) -> LocalNotification {
      LocalNotification(
        identifier: SystemIncomingNotifier.identifier(for: kind),
        kind: kind,
        body: texts.text(for: kind),
        threadIdentifier: SystemIncomingNotifier.threadIdentifier(for: kind),
        alerts: alerts)
    }
  }
}
