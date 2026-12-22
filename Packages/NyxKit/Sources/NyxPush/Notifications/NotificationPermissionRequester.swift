import NyxDomain
import NyxFoundation
import os

/// `NotificationPermissionPrompter` over the system's permission dialog
/// (`UNUserNotificationCenter.requestAuthorization`): the port of nyx-android's
/// `NotificationPermissionRequester`.
///
/// Android's `MainActivity` owns the permission launcher and raises the dialog while it is
/// started; iOS raises it from anywhere, so this type raises it itself, once the app is in the
/// foreground. A request made while the app is not in the foreground waits for its next start; a
/// second request before the dialog was raised is the same request. The user's answer goes
/// through `onResult(_:)`: a grant reaches `grants`, a denial nowhere. Constructing it asks the
/// system nothing. Safe from any thread.
public final class NotificationPermissionRequester: NotificationPermissionPrompter {
  private struct State: Sendable {
    var requestPending = false
    var grantsHandedOn = 0
    var nextReader = 0
    var readers: [Int: AsyncStream<Void>.Continuation] = [:]
  }

  private let center: any UserNotificationCenter
  private let visibility: any AppVisibility
  private let log: NyxLog
  private let state = OSAllocatedUnfairLock(initialState: State())

  /// The requester of `center`'s dialog, raised while `visibility` says the app is in the
  /// foreground.
  public convenience init(center: any UserNotificationCenter, visibility: any AppVisibility) {
    self.init(center: center, visibility: visibility, log: NyxLog(.push))
  }

  init(center: any UserNotificationCenter, visibility: any AppVisibility, log: NyxLog) {
    self.center = center
    self.visibility = visibility
    self.log = log
  }

  /// One element for each grant from the moment of the access on, and nothing for a denial: a
  /// `SharedFlow` without replay. Grants the reader has not taken yet are merged into one.
  public var grants: AsyncStream<Void> { grants(bufferingPolicy: .bufferingNewest(1)) }

  /// `grants` buffering what its reader has not taken yet by `bufferingPolicy`: unbounded in the
  /// tests, so they count every element a reader is handed.
  func grants(bufferingPolicy: AsyncStream<Void>.Continuation.BufferingPolicy) -> AsyncStream<Void>
  {
    let (stream, continuation) = AsyncStream.makeStream(
      of: Void.self, bufferingPolicy: bufferingPolicy)
    let id = state.withLock { state in
      defer { state.nextReader += 1 }
      state.readers[state.nextReader] = continuation
      return state.nextReader
    }
    continuation.onTermination = { [weak self] _ in
      _ = self?.state.withLock { $0.readers.removeValue(forKey: id) }
    }
    return stream
  }

  /// Raises the dialog the next time the app is in the foreground, at once when it is; nothing
  /// more while a request waits for that.
  public func requestNotificationPermission() {
    let alreadyPending = state.withLock { state in
      defer { state.requestPending = true }
      return state.requestPending
    }
    guard !alreadyPending else { return }
    Task { await raiseDialog() }
  }

  /// The user's answer to the dialog: a grant goes to `grants`, a denial nowhere.
  public func onResult(_ granted: Bool) {
    guard granted else { return }
    let readers = state.withLock { state in
      state.grantsHandedOn += 1
      return Array(state.readers.values)
    }
    for reader in readers { reader.yield() }
  }

  /// Ends every `grants` stream once its reader has taken what it holds, for the tests that count
  /// the elements a reader was handed.
  func finishGrants() {
    let readers = state.withLock { Array($0.readers.values) }
    for reader in readers { reader.finish() }
  }

  /// Whether a request waits for its dialog.
  var isRequestPending: Bool { state.withLock { $0.requestPending } }

  /// How many grants were handed on, for the tests, which cannot count the elements a stream
  /// merges.
  var grantCount: Int { state.withLock { $0.grantsHandedOn } }

  private func raiseDialog() async {
    // Taken before the check, so a start between the two is not missed.
    let starts = visibility.starts
    if !visibility.isVisible() {
      for await _ in starts { break }
    }
    state.withLock { $0.requestPending = false }
    let granted: Bool
    do {
      granted = try await center.requestAuthorization()
    } catch {
      log.warning("Notification permission not asked: \(errorTypeName(error))")
      granted = false
    }
    onResult(granted)
  }
}
