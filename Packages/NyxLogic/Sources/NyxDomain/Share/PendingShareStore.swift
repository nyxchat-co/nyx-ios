import NyxFoundation
import os

/// The one share waiting for the user to pick a conversation, in memory only: nyx-android's
/// `PendingShareStore`.
///
/// It lives and dies with the process: nothing of a share reaches a log or a saved state. It
/// survives the PIN, which is the point: a share that is parked while the app is locked waits here
/// until the picker can open.
///
/// Two stages. A share is *awaiting a target* from `offer(_:)` until `chooseTarget(_:)`; the shell
/// opens the picker whenever one is. After `chooseTarget(_:)` the chat of that conversation takes
/// it once with `claim(_:)`, which also drops it; a claim that comes late (see
/// `targetTimeToLive`) finds nothing, so a conversation opened by hand much later never receives
/// an old share. A share nobody places within `awaitingTimeToLive` is dropped at the next pick; a
/// newer `offer(_:)` replaces it at once.
///
/// `onDropped` is iOS's own: it gets the content that leaves without a successful claim (replaced,
/// expired, claimed too late, cancelled), so the copies the app made for it can be removed. Android
/// holds only provider URIs and has nothing to remove.
public final class PendingShareStore: Sendable {
  /// The chat opens within moments of the pick; past this the pick is forgotten.
  public static let targetTimeToLive: Duration = .seconds(15)

  /// A share left unplaced this long, an abandoned picker say, is dropped at the next pick.
  public static let awaitingTimeToLive: Duration = .seconds(600)

  private struct Pending {
    var content: SharedContent
    var offeredAt: ContinuousClock.Instant
    var targetConversationId: String?
    var chosenAt: ContinuousClock.Instant?
  }

  private struct Reader {
    var continuation: AsyncStream<SharedContent?>.Continuation
    /// What the reader was last given, so it is told only of a change.
    var last: SharedContent??
  }

  private struct State {
    var pending: Pending?
    var readers: [Int: Reader] = [:]
    var nextReader = 0
  }

  private let clock: any NyxClock
  private let onDropped: @Sendable (SharedContent) -> Void
  private let state = OSAllocatedUnfairLock(initialState: State())

  public init(
    clock: any NyxClock = SystemClock(),
    onDropped: @escaping @Sendable (SharedContent) -> Void = { _ in }
  ) {
    self.clock = clock
    self.onDropped = onDropped
  }

  /// The share the picker still has to place, or nil: the one now, then each change to it.
  ///
  /// Hot, as Android's flow is: every stream starts with what waits at the time it is read, and
  /// only a change is yielded after that.
  public var awaitingTarget: AsyncStream<SharedContent?> {
    let (stream, continuation) = AsyncStream.makeStream(
      of: SharedContent?.self, bufferingPolicy: .bufferingNewest(1))
    state.withLock { state in
      let id = state.nextReader
      state.nextReader += 1
      let current = Self.awaiting(state.pending)
      continuation.yield(current)
      state.readers[id] = Reader(continuation: continuation, last: .some(current))
      continuation.onTermination = { [weak self] _ in
        self?.state.withLock { _ = $0.readers.removeValue(forKey: id) }
      }
    }
    return stream
  }

  /// How many streams of `awaitingTarget` are open: what a test waits on before it expects a
  /// reader to have seen the store.
  var readerCount: Int {
    state.withLock { $0.readers.count }
  }

  /// Whether a share waits for a target now, read at once. Nothing expires on a read, as nothing
  /// does on Android's flow: the lapse of `awaitingTimeToLive` is acted on at the next pick.
  public var isAwaitingTarget: Bool {
    state.withLock { Self.awaiting($0.pending) != nil }
  }

  /// Replaces whatever waited with `content`.
  public func offer(_ content: SharedContent) {
    let replaced = state.withLock { state -> SharedContent? in
      let replaced = state.pending?.content
      state.pending = Pending(content: content, offeredAt: clock.monotonicNow)
      publish(&state)
      return replaced
    }
    if let replaced { onDropped(replaced) }
  }

  /// The user picked `conversationId`; its chat claims the share next. False when none waits, the
  /// share was picked already, or it waited more than `awaitingTimeToLive`.
  public func chooseTarget(_ conversationId: String) -> Bool {
    let (chosen, expired) = state.withLock { state -> (Bool, SharedContent?) in
      guard var current = state.pending, current.targetConversationId == nil else {
        return (false, nil)
      }
      let now = clock.monotonicNow
      if now - current.offeredAt > Self.awaitingTimeToLive {
        // Waited too long for a pick: forgotten, like a share that never came
        state.pending = nil
        publish(&state)
        return (false, current.content)
      }
      current.targetConversationId = conversationId
      current.chosenAt = now
      state.pending = current
      publish(&state)
      return (true, nil)
    }
    if let expired { onDropped(expired) }
    return chosen
  }

  /// The share `chooseTarget(_:)` aimed at `conversationId`, handed over once; nil for any other
  /// chat, and nil, the share dropped, when the pick is older than `targetTimeToLive`.
  public func claim(_ conversationId: String) -> SharedContent? {
    let (claimed, late) = state.withLock { state -> (SharedContent?, SharedContent?) in
      guard let current = state.pending, current.targetConversationId == conversationId else {
        return (nil, nil)
      }
      state.pending = nil
      publish(&state)
      guard let chosenAt = current.chosenAt, clock.monotonicNow - chosenAt <= Self.targetTimeToLive
      else { return (nil, current.content) }
      return (current.content, nil)
    }
    if let late { onDropped(late) }
    return claimed
  }

  /// The user backed out of the picker, or the app locked.
  public func cancel() {
    let dropped = state.withLock { state -> SharedContent? in
      let dropped = state.pending?.content
      state.pending = nil
      publish(&state)
      return dropped
    }
    if let dropped { onDropped(dropped) }
  }

  private static func awaiting(_ pending: Pending?) -> SharedContent? {
    guard let pending, pending.targetConversationId == nil else { return nil }
    return pending.content
  }

  /// Tells each reader what waits, when that is not what it was last told.
  private func publish(_ state: inout State) {
    let current = Self.awaiting(state.pending)
    for (id, reader) in state.readers where reader.last != .some(current) {
      reader.continuation.yield(current)
      state.readers[id]?.last = .some(current)
    }
  }
}
