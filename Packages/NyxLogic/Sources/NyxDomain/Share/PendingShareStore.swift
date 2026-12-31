import NyxFoundation
import os

/// The one share waiting for the user to pick a conversation, in memory only: nyx-android's
/// `PendingShareStore`.
///
/// It lives and dies with the process: nothing of a share reaches a log or a saved state. It
/// survives the PIN, which is the point: a share that is parked while the app is locked waits here
/// until the picker can open.
///
/// Two stages. A share is *awaiting a target* from `offer(_:)` until `chooseTarget` or `take`; the
/// shell opens the picker whenever one is. A send to several chats takes it at once with `take`.
/// After `chooseTarget` the chat of that conversation takes it once with `claim(_:)`, which also drops it; a claim that comes late (see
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
    /// Moves on at each `offer` and `cancel`, so a share taken before one is not put back after it.
    var generation = 0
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

  /// The share that waits for a target now, read at once, or nil.
  public var awaitingContent: SharedContent? {
    state.withLock { Self.awaiting($0.pending) }
  }

  /// Replaces whatever waited with `content`.
  public func offer(_ content: SharedContent) {
    let replaced = state.withLock { state -> SharedContent? in
      let replaced = state.pending?.content
      state.pending = Pending(content: content, offeredAt: clock.monotonicNow)
      state.generation += 1
      publish(&state)
      return replaced
    }
    if let replaced { onDropped(replaced) }
  }

  /// The user picked `conversationId` for `content`; its chat claims the share next, with `text` in
  /// place of the shared one when the user edited it on the picker (empty: no text). False, changing
  /// nothing, when `content` is no longer the one waiting, was picked already, or waited more than
  /// `awaitingTimeToLive`.
  public func chooseTarget(
    _ content: SharedContent, _ conversationId: String, text: String? = nil
  ) -> Bool {
    let (chosen, expired) = state.withLock { state -> (Bool, SharedContent?) in
      let (waiting, expired) = waiting(&state)
      guard var current = waiting, current.content == content else { return (false, expired) }
      if let text { current.content.text = text.isEmpty ? nil : text }
      current.targetConversationId = conversationId
      current.chosenAt = clock.monotonicNow
      state.pending = current
      publish(&state)
      return (true, nil)
    }
    if let expired { onDropped(expired) }
    return chosen
  }

  /// Takes the share the picker shows, to send it to several chats: once, and only while `content`
  /// is still the one waiting. Its copies are the caller's from then on.
  ///
  /// - Returns: what `putBack` needs, or nil when the share no longer waits.
  public func take(_ content: SharedContent) -> Int? {
    let (ticket, expired) = state.withLock { state -> (Int?, SharedContent?) in
      let (waiting, expired) = waiting(&state)
      guard waiting?.content == content else { return (nil, expired) }
      state.pending = nil
      publish(&state)
      return (state.generation, nil)
    }
    if let expired { onDropped(expired) }
    return ticket
  }

  /// `content`, taken by a send that then stored nothing, waits again. After a newer share or a
  /// `cancel`, the app lock's too, it is dropped instead.
  public func putBack(_ content: SharedContent, ticket: Int) {
    let restored = state.withLock { state in
      guard state.generation == ticket, state.pending == nil else { return false }
      state.pending = Pending(content: content, offeredAt: clock.monotonicNow)
      publish(&state)
      return true
    }
    if !restored { onDropped(content) }
  }

  /// The share that still waits for a pick. One that waited too long is forgotten here, like a
  /// share that never came, and returned second, for the caller to drop outside the lock.
  private func waiting(_ state: inout State) -> (Pending?, SharedContent?) {
    guard let current = state.pending, current.targetConversationId == nil else {
      return (nil, nil)
    }
    if clock.monotonicNow - current.offeredAt > Self.awaitingTimeToLive {
      state.pending = nil
      publish(&state)
      return (nil, current.content)
    }
    return (current, nil)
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
      state.generation += 1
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
