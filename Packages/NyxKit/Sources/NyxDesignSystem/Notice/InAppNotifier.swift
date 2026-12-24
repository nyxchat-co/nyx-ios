import Observation
import SwiftUI

/// What a notice says about the action it follows. Only the icon and the title of an error take
/// the error colour.
public enum NoticeTone: Hashable, Sendable {
  case success
  case info
  case error
}

/// A button on the notice, "Undo" or "Retry".
public struct NoticeAction {
  public let label: String
  public let perform: @MainActor () -> Void

  public init(label: String, perform: @escaping @MainActor () -> Void) {
    self.label = label
    self.perform = perform
  }
}

/// One short message for the glass banner. No message content, code or phrase ever goes into `title`
/// or `body`, and one that names a person is `isPastPinOnly`.
public struct Notice {
  public let tone: NoticeTone
  public let title: String
  public let body: String?
  public let action: NoticeAction?
  /// Shows only while the app is unlocked: the banner's window is above the login screen too.
  public let isPastPinOnly: Bool
  /// An error of the app itself rather than of a screen behind a call, so it does not wait for the
  /// call to end.
  public let showsOverCalls: Bool
  /// Set for a notice that stays until the person puts it away, and called when they do.
  public let onDismiss: (@MainActor () -> Void)?

  public init(
    tone: NoticeTone, title: String, body: String? = nil, action: NoticeAction? = nil,
    isPastPinOnly: Bool = false, showsOverCalls: Bool = false,
    onDismiss: (@MainActor () -> Void)? = nil
  ) {
    self.tone = tone
    self.title = title
    self.body = body
    self.action = action
    self.isPastPinOnly = isPastPinOnly
    self.showsOverCalls = showsOverCalls
    self.onDismiss = onDismiss
  }

  /// How long it stays, or nil until the person puts it away.
  var time: Duration? {
    guard onDismiss == nil else { return nil }
    return action == nil ? InAppNotifier.duration : InAppNotifier.durationWithAction
  }

  /// Whether it would cover the ring or the controls of a call it has nothing to do with.
  var waitsForCallEnd: Bool { tone == .error && !showsOverCalls && onDismiss == nil }

  /// Two notices that read the same collapse into one on screen.
  func reads(as other: Notice) -> Bool {
    tone == other.tone && title == other.title && body == other.body
      && action?.label == other.action?.label
  }
}

/// Where the app says that something happened: a copy, a save, a failed action. The banner at the
/// root of the app (`inAppNotices(_:)`) shows what arrives here, so a screen only calls `show` on
/// the notifier in its environment, and a view model that tells a screen by stream leaves the
/// call to that screen.
///
/// One notice at a time: a different one replaces the current, the latest feedback being the one
/// that matters, and one that reads the same only restarts the clock. It stays while the user
/// touches it and goes after `duration`, or `durationWithAction` when it carries an action; one with
/// `onDismiss` has no clock, and is back once a notice over it has gone.
@MainActor
@Observable
public final class InAppNotifier {
  public nonisolated static let duration = Duration.seconds(4)
  public nonisolated static let durationWithAction = Duration.seconds(6)

  /// A notice on screen; `id` changes with each new message and not when a duplicate extends the time.
  public struct Shown: Identifiable {
    public let id: Int
    public let notice: Notice
  }

  public private(set) var current: Shown?

  /// Whether the app is locked, which the root keeps. A lock drops an `isPastPinOnly` notice at
  /// once, without the slide that would carry it over the login screen.
  @ObservationIgnored public var isLocked = false {
    didSet {
      guard isLocked, current?.notice.isPastPinOnly == true else { return }
      withTransaction(\.disablesAnimations, true) { dismiss() }
    }
  }

  /// Whether a ring or a call is up, which the root keeps. An error from the screens behind it waits
  /// for its end, and is dropped once its own time has passed.
  @ObservationIgnored public var isCallUp = false {
    didSet {
      guard isCallUp != oldValue else { return }
      if isCallUp {
        guard let notice = current?.notice, notice.waitsForCallEnd else { return }
        dismiss()
        waitForCallEnd(notice)
      } else if let notice = waiting {
        waiting = nil
        waitingTimer?.cancel()
        show(notice)
      }
    }
  }

  /// The notice with `onDismiss`, on screen or under a later one.
  @ObservationIgnored private var lasting: Shown?
  @ObservationIgnored private(set) var waiting: Notice?
  @ObservationIgnored private var waitingTimer: Task<Void, Never>?
  @ObservationIgnored private var timer: Task<Void, Never>?
  @ObservationIgnored private var isTouched = false
  @ObservationIgnored private var lastID = 0
  @ObservationIgnored private let sleep: @Sendable (Duration) async throws -> Void
  @ObservationIgnored private let announce: @MainActor (String) -> Void

  /// `sleep` and `announce` are the clock and VoiceOver; a test hands its own.
  public init(
    sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
    announce: @escaping @MainActor (String) -> Void = InAppNotifier.announceToVoiceOver
  ) {
    self.sleep = sleep
    self.announce = announce
  }

  public func show(_ notice: Notice) {
    if notice.isPastPinOnly, isLocked { return }
    if isCallUp, notice.waitsForCallEnd { return waitForCallEnd(notice) }
    if let showing = current, showing.notice.reads(as: notice) {
      current = Shown(id: showing.id, notice: notice)
    } else {
      isTouched = false
      lastID += 1
      current = Shown(id: lastID, notice: notice)
      announce(
        [notice.tone.spokenLabel, notice.title, notice.body].compactMap { $0 }.joined(
          separator: ", "))
    }
    if notice.onDismiss != nil { lasting = current }
    arm()
  }

  public func show(_ tone: NoticeTone, _ title: String, body: String? = nil) {
    show(Notice(tone: tone, title: title, body: body))
  }

  public func dismiss() {
    timer?.cancel()
    isTouched = false
    if current?.id == lasting?.id { lasting = nil }
    current = lasting
  }

  /// The person put the notice away.
  func putAway() {
    let notice = current?.notice
    dismiss()
    notice?.onDismiss?()
  }

  /// Takes `notice` down with the screen it belongs to.
  public func withdraw(_ notice: Notice) {
    if lasting?.notice.reads(as: notice) == true, lasting?.id != current?.id { lasting = nil }
    if current?.notice.reads(as: notice) == true { dismiss() }
  }

  /// A finger is on the banner: the clock stops.
  func hold() {
    isTouched = true
    timer?.cancel()
  }

  /// The finger left: the full time runs again.
  func release() {
    isTouched = false
    arm()
  }

  private func arm() {
    timer?.cancel()
    guard let shown = current, !isTouched, let time = shown.notice.time else { return }
    timer = Task { [sleep] in
      do { try await sleep(time) } catch { return }
      guard !Task.isCancelled else { return }
      if current?.id == shown.id { current = lasting }
    }
  }

  private func waitForCallEnd(_ notice: Notice) {
    guard let time = notice.time else { return }
    waiting = notice
    waitingTimer?.cancel()
    waitingTimer = Task { [sleep] in
      do { try await sleep(time) } catch { return }
      guard !Task.isCancelled else { return }
      waiting = nil
    }
  }

  /// Speaks `text` after what VoiceOver is saying, as a polite live region does.
  public static func announceToVoiceOver(_ text: String) {
    UIAccessibility.post(
      notification: .announcement,
      argument: NSAttributedString(
        string: text, attributes: [.accessibilitySpeechQueueAnnouncement: true]))
  }
}
