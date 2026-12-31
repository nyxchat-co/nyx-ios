import NyxDomain
import NyxFoundation
import NyxNetwork
import NyxProtocol
import os

/// Holds the `delivered` receipts the handlers owe and sends them in batches
/// (`docs/protocols/whistles.md`, "Messages, receipts and the ratchet"): the port of nyx-android's
/// `DeliveredReceiptBatcher`. A receipt of a conversation that is not a whistle never travels
/// alone, since a frame of any kind wakes the peer's phone: it is held until a frame the user's
/// action writes to that sender goes out (`frameWent(to:)`), and then follows it. A whistle
/// thread's receipt is sent on its own: the first one owed to a sender in a conversation starts a
/// hold of a uniform random `minHold` to `maxHold`, and every id that arrives for the same pair
/// meanwhile goes out with it. Either way, the ids of a pair go out as one frame, at most
/// `maxIdsPerFrame` ids to a frame, through `MessageRepository.sendDeliveredReceipt`. Receipts for different conversations, or for different
/// senders of one conversation, are never put in one frame: the frame goes to one DID, and a group
/// member must not learn what another member's messages this device stored.
///
/// The hold takes away the instant echo, a frame that leaves within a round trip of the delivery
/// that caused it. It delays nothing the user wrote: only the receipt, which the app shows no
/// glyph for. `flushNow()` runs when the app leaves the foreground, and before the socket is taken
/// down on purpose (`DisconnectWebSocketUseCase`, the old phone's `SocketHoldImpl`); it sends the
/// whistle receipts and leaves the others for the next frame to their sender. A flush also waits
/// for a send a hold's timer has in hand, so a receipt owed when the disconnect was asked for is
/// handed over before the socket goes.
///
/// The queue is bounded (`maxPairs`, `maxIdsPerPair`), dropping the oldest, so a peer that never
/// writes cannot make it grow without end. It is in memory only, so a receipt owed when the process dies is lost, as one that the
/// socket dropped always was. A repeat of a stored message is answered again
/// (`IncomingChatMessageHandler`, the replayed case), through this queue like any other receipt. An
/// id leaves the queue when its frame is taken in hand, so a send that fails is not retried: one
/// attempt, and no failure reaches the handler.
///
/// The queue holds sender DIDs, so the app lock empties it (`onLocked()`): the receipts of a
/// session that ended are not sent behind the login screen, and the timers stop. The lock that
/// follows the end of the background time is the exception: `AppLockObserver` flushes before it,
/// while the session is still open. Nothing here is logged but fixed text and the type of a
/// failure.
public final class DeliveredReceiptBatcher:
  DeliveredReceiptQueue, PeerFrameFollower, AppLockCleanup, Sendable
{
  /// The shortest hold of a pair's receipts, in milliseconds.
  public static let minHoldMs: Int64 = 2_000

  /// The longest hold of a pair's receipts, in milliseconds. Under
  /// `AppConstants.Whistle.linkIdleClose`: the delivery's ACK restarts the idle close of the whistle
  /// link, which is still up when the receipt goes out.
  public static let maxHoldMs: Int64 = 8_000

  /// The most ids in one frame; the receiver reads 256.
  public static let maxIdsPerFrame = 64

  /// The most (conversation, sender) pairs held at once; past it the oldest pair is dropped.
  public static let maxPairs = 512

  /// The most ids held for one pair; past it the oldest id is dropped.
  public static let maxIdsPerPair = 1_024

  /// The longest `flushNow()` waits for the frames to be handed over.
  public static let flushWait: Duration = .seconds(3)

  /// One (conversation, sender) pair; the sender DID stays out of every log line.
  private struct Key: Hashable {
    let conversationId: String
    let senderDid: String
  }

  /// The ids owed to one pair, until `timer` sends them, or, with no timer, until a frame to the
  /// sender goes out. `serial` tells a timer whether the hold it was started for is still the
  /// pair's: a flush may have taken it and a newer one begun.
  private struct Held {
    let serial: Int
    var ids: [String]
    var timer: Task<Void, Never>?
  }

  private struct State {
    var held: [Key: Held] = [:]
    var nextSerial = 0
    var followingVisibility = false
  }

  private let messages: @Sendable () throws -> any MessageRepository
  private let visibility: any AppVisibility
  private let ridesAlong: @Sendable (String) async -> Bool
  private let clock: any Clock<Duration>
  private let pickHoldMs: @Sendable (ClosedRange<Int64>) -> Int64
  private let state = OSAllocatedUnfairLock(initialState: State())
  /// One send of owed receipts at a time, the take included: a flush that finds the map empty
  /// because a hold's timer took its ids waits for that send to reach the repository.
  private let sending = AsyncLock()
  private let log: NyxLog

  /// The visits `visibility` reports end the holds, and `clock` runs them. `messages` is read when
  /// a frame goes out, which is when the session is built, never before. `ridesAlong` tells whether
  /// the receipts of a conversation wait for a frame to their sender, which is every conversation
  /// but a whistle.
  public init(
    messages: @escaping @Sendable () throws -> any MessageRepository,
    visibility: any AppVisibility,
    ridesAlong: @escaping @Sendable (String) async -> Bool,
    clock: any Clock<Duration> = ContinuousClock(),
    pickHoldMs: @escaping @Sendable (ClosedRange<Int64>) -> Int64 = { .random(in: $0) },
    log: NyxLog = NyxLog(.chat)
  ) {
    self.messages = messages
    self.visibility = visibility
    self.ridesAlong = ridesAlong
    self.clock = clock
    self.pickHoldMs = pickHoldMs
    self.log = log
  }

  public func enqueue(conversationId: String, senderDid: String, id: String) {
    if id.isEmpty || AndroidText.isBlank(senderDid) { return }
    // The tasks begun here outlive the frame that called, and send for chats of their own
    MailboxReach.$current.withValue(nil) {
      add(conversationId: conversationId, senderDid: senderDid, id: id)
    }
  }

  private func add(conversationId: String, senderDid: String, id: String) {
    followVisibility()

    let key = Key(conversationId: conversationId, senderDid: senderDid)
    let dropped = state.withLock { state -> Task<Void, Never>? in
      if let owed = state.held[key] {
        if !owed.ids.contains(id) {
          state.held[key]?.ids.append(id)
          if owed.ids.count >= Self.maxIdsPerPair { state.held[key]?.ids.removeFirst() }
        }
        return nil
      }
      var dropped: Task<Void, Never>?
      if state.held.count >= Self.maxPairs,
        let oldest = state.held.min(by: { $0.value.serial < $1.value.serial })?.key
      {
        dropped = state.held.removeValue(forKey: oldest)?.timer
      }
      let serial = state.nextSerial
      state.nextSerial += 1
      let hold = Duration.milliseconds(pickHoldMs(Self.minHoldMs...Self.maxHoldMs))
      let timer = Task { [clock] in
        do { try await clock.sleep(for: hold) } catch { return }
        try? await self.sending.withLock {
          if await self.ridesAlong(key.conversationId) {
            self.park(key, serial: serial)
            return
          }
          guard let ids = self.take(key, serial: serial) else { return }
          await self.send(key, ids)
        }
      }
      state.held[key] = Held(serial: serial, ids: [id], timer: timer)
      return dropped
    }
    dropped?.cancel()
  }

  public func frameWent(to peerDid: String) {
    Task { [self] in
      try? await sending.withLock {
        for entry in takeAll(senderDid: peerDid) { await send(entry.key, entry.ids) }
      }
    }
  }

  public func flushNow() async throws(CancellationError) {
    do {
      _ = try await withTimeoutOrNil(Self.flushWait, clock: clock) { [self] in
        try await sending.withLock {
          for entry in await takeAllAlone() { await send(entry.key, entry.ids) }
        }
      }
    } catch {
      throw CancellationError()
    }
    // A cancelled caller ends `send` quietly; it still gets its cancellation back
    if Task.isCancelled { throw CancellationError() }
  }

  /// Drops every owed receipt and stops its timer; the lock calls it before the session closes.
  @MainActor public func onLocked() {
    _ = takeAll()
  }

  /// Every pair's ids in the order their holds began, with its timer stopped.
  private func takeAll() -> [(key: Key, ids: [String])] {
    let all = state.withLock { state in
      defer { state.held = [:] }
      return state.held.sorted { $0.value.serial < $1.value.serial }
    }
    // A hold that ended while this took the map has taken its ids already and is not among them
    for (_, held) in all { held.timer?.cancel() }
    return all.map { ($0.key, $0.value.ids) }
  }

  /// Every pair owed to `senderDid`, with its timer stopped.
  private func takeAll(senderDid: String) -> [(key: Key, ids: [String])] {
    let taken = state.withLock { state in
      let keys = state.held.keys.filter { $0.senderDid.utf8.elementsEqual(senderDid.utf8) }
      return keys.compactMap { key in state.held.removeValue(forKey: key).map { (key, $0) } }
        .sorted { $0.1.serial < $1.1.serial }
    }
    for (_, held) in taken { held.timer?.cancel() }
    return taken.map { ($0.0, $0.1.ids) }
  }

  /// Every pair whose receipts may go on their own, which `flushNow()` sends.
  private func takeAllAlone() async -> [(key: Key, ids: [String])] {
    var found: Set<Key> = []
    for key in state.withLock({ Array($0.held.keys) }) where !(await ridesAlong(key.conversationId))
    {
      found.insert(key)
    }
    let alone = found
    let taken = state.withLock { state in
      alone.compactMap { key in state.held.removeValue(forKey: key).map { (key, $0) } }
        .sorted { $0.1.serial < $1.1.serial }
    }
    for (_, held) in taken { held.timer?.cancel() }
    return taken.map { ($0.0, $0.1.ids) }
  }

  /// Ends the hold `serial` began on `key`, leaving its ids for the next frame to the sender.
  private func park(_ key: Key, serial: Int) {
    state.withLock { state in
      guard state.held[key]?.serial == serial else { return }
      state.held[key]?.timer = nil
    }
  }

  /// The ids of `key` when its hold is still the one `serial` began, and then it has none.
  private func take(_ key: Key, serial: Int) -> [String]? {
    state.withLock { state in
      guard state.held[key]?.serial == serial else { return nil }
      return state.held.removeValue(forKey: key)?.ids
    }
  }

  /// One frame per `maxIdsPerFrame` ids. The repository swallows its own failures, so only a
  /// cancellation ends the loop.
  private func send(_ key: Key, _ ids: [String]) async {
    for start in stride(from: 0, to: ids.count, by: Self.maxIdsPerFrame) {
      let batch = Array(ids[start..<min(start + Self.maxIdsPerFrame, ids.count)])
      do {
        try await messages().sendDeliveredReceipt(
          conversationId: key.conversationId, senderDid: key.senderDid, ids: batch)
      } catch is CancellationError {
        return
      } catch {
        log.debug("Could not send a batch of delivered receipts: \(errorTypeName(error))")
      }
    }
  }

  /// Flushes when the app leaves the foreground, from the first receipt on: nothing is owed
  /// before one, so there is nothing to flush earlier.
  private func followVisibility() {
    let first = state.withLock { state in
      defer { state.followingVisibility = true }
      return !state.followingVisibility
    }
    if !first { return }
    let stops = visibility.stops
    Task { [self] in
      for await _ in stops { try? await flushNow() }
    }
  }
}
