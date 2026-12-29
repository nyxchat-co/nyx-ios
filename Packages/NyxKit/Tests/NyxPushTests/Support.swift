import Foundation
import NyxDomain
import NyxFoundation
import NyxProtocol
import NyxPushCore
import NyxTestSupport
import Testing
import os

@testable import NyxPush

/// The root of the nyx-ios repository, for the files the tests read from the source tree.
let repositoryRoot = URL(filePath: #filePath)
  .deletingLastPathComponent()  // Tests/NyxPushTests
  .deletingLastPathComponent()  // Tests
  .deletingLastPathComponent()  // Packages/NyxKit
  .deletingLastPathComponent()  // Packages
  .deletingLastPathComponent()  // the repository

/// The property list at `path`, relative to the repository.
func propertyList(_ path: String) throws -> [String: Any] {
  let data = try Data(contentsOf: repositoryRoot.appending(path: path))
  return try #require(
    try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
  )
}

/// Whether a file, not a directory, is at `url`.
func isFile(_ url: URL) -> Bool {
  var isDirectory: ObjCBool = false
  return FileManager.default.fileExists(
    atPath: url.path(percentEncoded: false), isDirectory: &isDirectory) && !isDirectory.boolValue
}

/// Whether anything is at `url`.
func exists(_ url: URL) -> Bool {
  FileManager.default.fileExists(atPath: url.path(percentEncoded: false))
}

// MARK: - The control plane

/// One push frame the registrar sent.
struct SentFrame: Sendable {
  let type: String
  let members: JSONObject
  let id: String

  /// The text of the body's member `name`, or "" for none: Android's `optString`.
  func member(_ name: String) -> String { members.optString(name) }

  /// The body's `wakes` as JSON text.
  var wakes: String? { members.optJSONArray("wakes")?.serialized() }
}

/// The control channel as the registrar sees it: answers in order, `.acked` when none is queued:
/// Android's `FakePushControl`.
final class FakePushControl: PushControl {
  private struct State: Sendable {
    var listsPush = true
    var listsApns = true
    var connection = 1
    var sent: [SentFrame] = []
    var answers: [ControlResult] = []
    var pending: TestGate?
    var onSend: @Sendable (SentFrame) -> Void = { _ in }
    var inFlight = 0
    var maxInFlight = 0
  }

  private let state = OSAllocatedUnfairLock(initialState: State())

  var listsPushFeature: Bool {
    get { state.withLock { $0.listsPush } }
    set { state.withLock { $0.listsPush = newValue } }
  }

  var listsApnsFeature: Bool {
    get { state.withLock { $0.listsApns } }
    set { state.withLock { $0.listsApns = newValue } }
  }

  /// The frames sent so far, oldest first.
  var sent: [SentFrame] { state.withLock { $0.sent } }

  /// The types of the frames sent so far.
  var sentTypes: [String] { sent.map(\.type) }

  /// Drops the record of the frames sent.
  func clearSent() {
    state.withLock { $0.sent = [] }
  }

  /// Queues `answer` for the next frame that is not answered by a queued one yet.
  func enqueue(_ answer: ControlResult) {
    state.withLock { $0.answers.append(answer) }
  }

  /// Drops the queued answers.
  func clearAnswers() {
    state.withLock { $0.answers = [] }
  }

  /// When set, every frame waits until the gate opens, and is then ACKed: Android's `pending`
  /// `CompletableDeferred`, which its tests complete with `Acked`.
  var pending: TestGate? {
    get { state.withLock { $0.pending } }
    set { state.withLock { $0.pending = newValue } }
  }

  /// The most frames that were out at once, waiting for their answers.
  var maxInFlight: Int { state.withLock { $0.maxInFlight } }

  /// Runs `action` at each frame, once it is recorded.
  func onSend(_ action: @escaping @Sendable (SentFrame) -> Void) {
    state.withLock { $0.onSend = action }
  }

  func listsPush() -> Bool { listsPushFeature }

  func listsApns() -> Bool { listsApnsFeature }

  func connectionID() -> Int? { state.withLock { $0.connection } }

  /// The socket went, and a new one authenticated.
  func reconnect() { state.withLock { $0.connection += 1 } }

  func send(_ type: String, members: JSONObject, id: String) async throws -> ControlResult {
    let frame = SentFrame(type: type, members: members, id: id)
    let (onSend, pending) = state.withLock { state in
      state.sent.append(frame)
      state.inFlight += 1
      state.maxInFlight = max(state.maxInFlight, state.inFlight)
      return (state.onSend, state.pending)
    }
    defer { state.withLock { $0.inFlight -= 1 } }
    onSend(frame)
    if let pending {
      try await pending.wait()
      return .acked
    }
    return state.withLock { state in
      state.answers.isEmpty ? .acked : state.answers.removeFirst()
    }
  }
}

// MARK: - The token

/// APNs as the registrar sees it: Android's `RecordingTokenClient`, which records Firebase's calls
/// as `delete` and `fetch`. The install keeps its token when it is unregistered and registered
/// again, as APNs does more often than not; with `rotates` set, each deletion drops it and the next
/// fetch hands out a new one, as FCM always does.
final class RecordingTokenClient: PushTokenClient {
  private struct State: Sendable {
    var calls: [String] = []
    var current: String?
    var next = 0
    var deleteFailure: (any Error)?
    var registered = false
    var fixedToken: String?
    var rotates = false
    var fetchGate: TestGate?
  }

  private let state = OSAllocatedUnfairLock(initialState: State())

  /// A client that hands out `token-1` at the first fetch and keeps it, or `token-2` and so on
  /// after each deletion while `rotates` is set; or `fixedToken` every time.
  init(fixedToken: String? = nil) {
    state.withLock { $0.fixedToken = fixedToken }
  }

  /// Every call so far, in order: `delete`, `fetch`.
  var calls: [String] { state.withLock { $0.calls } }

  /// Records `call` as if the registrar had made it, for an order check across fakes.
  func record(_ call: String) {
    state.withLock { $0.calls.append(call) }
  }

  func clearCalls() {
    state.withLock { $0.calls = [] }
  }

  /// The token APNs holds, or nil.
  var current: String? {
    get { state.withLock { $0.current } }
    set { state.withLock { $0.current = newValue } }
  }

  /// When set, every `deleteToken()` throws it.
  var deleteFailure: (any Error)? {
    get { state.withLock { $0.deleteFailure } }
    set { state.withLock { $0.deleteFailure = newValue } }
  }

  /// What `isRegistered()` answers: true once a token was asked for, false once deleted.
  var registered: Bool {
    get { state.withLock { $0.registered } }
    set { state.withLock { $0.registered = newValue } }
  }

  /// When true, a deletion drops the token, so the next fetch hands out a new one, as FCM does.
  /// False by default: the install keeps its token, as with APNs.
  var rotates: Bool {
    get { state.withLock { $0.rotates } }
    set { state.withLock { $0.rotates = newValue } }
  }

  /// When set, every fetch is recorded and then waits until the gate opens, as one APNs does not
  /// answer; cancelled, it throws `CancellationError`.
  var fetchGate: TestGate? {
    get { state.withLock { $0.fetchGate } }
    set { state.withLock { $0.fetchGate = newValue } }
  }

  func deleteToken() async throws {
    try state.withLock { state in
      state.calls.append("delete")
      if let failure = state.deleteFailure { throw failure }
      if state.rotates { state.current = nil }
      state.registered = false
    }
  }

  func fetchToken() async throws -> String {
    let gate = state.withLock { state in
      state.calls.append("fetch")
      state.registered = true
      return state.fetchGate
    }
    if let gate { try await gate.wait() }
    return state.withLock { state in
      if let fixed = state.fixedToken { return fixed }
      if let current = state.current { return current }
      state.next += 1
      let token = "token-\(state.next)"
      state.current = token
      return token
    }
  }

  func isRegistered() async -> Bool { registered }
}

// MARK: - The notifier

/// A `WakeNotifier` whose `canShowMessageWakes()` the test sets.
final class FakeWakeNotifier: WakeNotifier {
  private let canShowState = OSAllocatedUnfairLock(initialState: true)

  var canShow: Bool {
    get { canShowState.withLock { $0 } }
    set { canShowState.withLock { $0 = newValue } }
  }

  func notifyWake(_ kinds: Set<NotificationKind>) {}

  func canShowMessageWakes() async -> Bool { canShow }
}

// MARK: - The notification center

/// A notification center held in memory: the notifications on screen by identifier, in the order
/// they first appeared, as Android's shadow `NotificationManager` keeps them. A notification added
/// under an identifier on screen replaces it in place.
final class FakeUserNotificationCenter: UserNotificationCenter {
  /// One notification on screen.
  struct OnScreen: Sendable, Hashable {
    let identifier: String
    /// The local notification, or nil for a wake alert.
    let local: LocalNotification?
    let wakeAlert: WakeAlert?
    var date = Date.distantPast
    var olderKinds: Set<NotificationKind> = []
  }

  private struct State: Sendable {
    var now = Date.distantPast
    var settings = NotificationSettingsSnapshot(authorization: .authorized, alertsEnabled: true)
    var onScreen: [OnScreen] = []
    var added: [LocalNotification] = []
    var scheduled: [ScheduledNotification] = []
    var removed: [[String]] = []
    var removedPending: [[String]] = []
    var addFailure: (any Error)?
    var scheduleFailure: (any Error)?
    var authorizationAnswer: Result<Bool, TestFailure> = .success(true)
    var authorizationRequests = 0
    var settingsReads = 0
  }

  private let state = OSAllocatedUnfairLock(initialState: State())

  /// The date of what goes on screen from now on.
  var now: Date {
    get { state.withLock { $0.now } }
    set { state.withLock { $0.now = newValue } }
  }

  /// What `settings()` answers.
  var settings: NotificationSettingsSnapshot {
    get { state.withLock { $0.settings } }
    set { state.withLock { $0.settings = newValue } }
  }

  /// How many times the settings were read.
  var settingsReads: Int { state.withLock { $0.settingsReads } }

  /// The notifications on screen, oldest first.
  var onScreen: [OnScreen] { state.withLock { $0.onScreen } }

  /// The local notifications on screen, oldest first.
  var shown: [LocalNotification] { onScreen.compactMap(\.local) }

  /// The one local notification on screen: Android's `posted()`.
  func posted(sourceLocation: SourceLocation = #_sourceLocation) throws -> LocalNotification {
    let shown = shown
    try #require(shown.count == 1, "\(shown.count) on screen", sourceLocation: sourceLocation)
    return shown[0]
  }

  /// Every local notification added, in order.
  var added: [LocalNotification] { state.withLock { $0.added } }

  /// The notifications waiting for their time, one per identifier, as the system keeps them.
  var scheduled: [ScheduledNotification] { state.withLock { $0.scheduled } }

  /// When set, every `schedule(_:)` throws it.
  var scheduleFailure: (any Error)? {
    get { state.withLock { $0.scheduleFailure } }
    set { state.withLock { $0.scheduleFailure = newValue } }
  }

  /// The identifiers of each removal, in order.
  var removed: [[String]] { state.withLock { $0.removed } }

  /// The identifiers of each removal of the notifications not shown yet, in order.
  var removedPending: [[String]] { state.withLock { $0.removedPending } }

  /// When set, every `add(_:)` throws it.
  var addFailure: (any Error)? {
    get { state.withLock { $0.addFailure } }
    set { state.withLock { $0.addFailure = newValue } }
  }

  /// What the permission dialog answers.
  var authorizationAnswer: Result<Bool, TestFailure> {
    get { state.withLock { $0.authorizationAnswer } }
    set { state.withLock { $0.authorizationAnswer = newValue } }
  }

  /// How many times the dialog was raised.
  var authorizationRequests: Int { state.withLock { $0.authorizationRequests } }

  /// Puts a wake alert of the notification service extension on screen.
  func deliverWakeAlert(
    _ alert: WakeAlert, identifier: String, olderKinds: Set<NotificationKind> = []
  ) {
    state.withLock { state in
      state.onScreen.append(
        OnScreen(
          identifier: identifier, local: nil, wakeAlert: alert, date: state.now,
          olderKinds: olderKinds))
    }
  }

  /// The system shows the notification waiting under `identifier`: it leaves the waiting ones and
  /// goes on screen, as a notification that fired.
  func fire(identifier: String) {
    state.withLock { state in
      state.scheduled.removeAll { $0.identifier == identifier }
      state.onScreen.removeAll { $0.identifier == identifier }
      state.onScreen.append(OnScreen(identifier: identifier, local: nil, wakeAlert: nil))
    }
  }

  /// The user swipes every notification away: Android's `cancelAll()`.
  func dismissAll() {
    state.withLock { $0.onScreen = [] }
  }

  func settings() async -> NotificationSettingsSnapshot {
    state.withLock { state in
      state.settingsReads += 1
      return state.settings
    }
  }

  func add(_ notification: LocalNotification) async throws {
    try state.withLock { state in
      if let failure = state.addFailure { throw failure }
      state.added.append(notification)
      let entry = OnScreen(
        identifier: notification.identifier, local: notification, wakeAlert: nil, date: state.now)
      if let index = state.onScreen.firstIndex(where: { $0.identifier == notification.identifier })
      {
        state.onScreen[index] = entry
      } else {
        state.onScreen.append(entry)
      }
    }
  }

  func schedule(_ notification: ScheduledNotification) async throws {
    try state.withLock { state in
      if let failure = state.scheduleFailure { throw failure }
      state.scheduled.removeAll { $0.identifier == notification.identifier }
      state.scheduled.append(notification)
    }
  }

  func pendingIdentifiers() async -> [String] {
    state.withLock { $0.scheduled.map(\.identifier) }
  }

  func deliveredNotifications() async -> [DeliveredNotification] {
    state.withLock { state in
      state.onScreen.map {
        DeliveredNotification(
          identifier: $0.identifier, wakeAlert: $0.wakeAlert, date: $0.date,
          olderKinds: $0.olderKinds)
      }
    }
  }

  func removeNotifications(withIdentifiers identifiers: [String]) {
    state.withLock { state in
      state.removed.append(identifiers)
      state.onScreen.removeAll { identifiers.contains($0.identifier) }
      state.scheduled.removeAll { identifiers.contains($0.identifier) }
    }
  }

  func removePendingNotifications(withIdentifiers identifiers: [String]) {
    state.withLock { state in
      state.removedPending.append(identifiers)
      state.scheduled.removeAll { identifiers.contains($0.identifier) }
    }
  }

  func requestAuthorization() async throws -> Bool {
    let answer = state.withLock { state in
      state.authorizationRequests += 1
      return state.authorizationAnswer
    }
    return try answer.get()
  }
}

// MARK: - The push state

/// A push state store in a folder of its own, under `name` when given.
func pushStore(in folder: TemporaryFolder, _ name: String = "group") -> PushStateStore {
  PushStateStore(baseDirectory: folder.url.appending(path: name, directoryHint: .isDirectory))
}
