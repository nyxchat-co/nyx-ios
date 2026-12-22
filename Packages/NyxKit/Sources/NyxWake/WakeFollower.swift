import Foundation
import NyxDomain
import NyxFoundation
import NyxTor
import os

/// Where the follower reads the wake log from a position on and then as it grows.
/// `TorWakeLogClient` is the one that does it over Tor; a test hands in pages.
public protocol WakeLogStreamer: Sendable {
  func stream(day: UInt32, from: UInt64, attempt: Int) -> AsyncThrowingStream<
    WakeLogPage, any Error
  >
}

extension TorWakeLogClient: WakeLogStreamer {}

/// The wake log while the app is open (`docs/protocols/mailboxes.md`, "The wake log"): one stream on
/// the isolation key `nyx-wake`, from the stored cursor on, each page matched by `WakeHits` and
/// the slots that hit handed to `onHits`, which catches the mailboxes up and returns the keys it did not reach. A message to a mailbox
/// that no link is up for therefore reaches the open app within a stream batch, not at the next sweep.
///
/// A page is taken only when it is the one the stream owes: the next index of the day it is on, or
/// the first of a later day that is not past tomorrow. Any other frame ends the stream, which is
/// dialled again after a pause that doubles up to `backoffMax`, so a server that sends a page from
/// a far-away day cannot move the cursor there.
public final class WakeFollower: Sendable {
  static let backoffFirst: Duration = .seconds(5)
  static let backoffMax: Duration = .seconds(120)

  private let tor: any WakeTor
  private let bridges: @Sendable () throws -> TorBridgeChoice
  private let streamer: any WakeLogStreamer
  private let hits: WakeHits
  private let store: WakeTagStore
  private let onHits: @Sendable (Set<String>) async -> Set<String>
  private let sleep: @Sendable (Duration) async throws -> Void
  private let now: @Sendable () -> Int64
  private let catchUps = OSAllocatedUnfairLock(initialState: [UUID: Task<Void, Never>]())
  private let log = NyxLog(.push)

  public init(
    tor: any WakeTor, bridges: @escaping @Sendable () throws -> TorBridgeChoice,
    streamer: any WakeLogStreamer, hits: WakeHits, store: WakeTagStore,
    onHits: @escaping @Sendable (Set<String>) async -> Set<String>,
    sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
    now: @escaping @Sendable () -> Int64 = { SystemClock().currentTimeMillis }
  ) {
    self.tor = tor
    self.bridges = bridges
    self.streamer = streamer
    self.hits = hits
    self.store = store
    self.onHits = onHits
    self.sleep = sleep
    self.now = now
  }

  /// Follows the log until the task is cancelled, which also ends the catch-ups it started; with
  /// no wake key it waits for one. A stream that ends does not end a catch-up: the hit it carried
  /// is no longer pending, so it is the catch-up's alone.
  public func run() async {
    await withTaskCancellationHandler {
      var failures = 0
      while !Task.isCancelled {
        let progressed = await followOnce(attempt: failures)
        failures = progressed ? 0 : failures + 1
        let pause = min(Self.backoffMax, Self.backoffFirst * Double(1 << min(failures, 5)))
        guard (try? await sleep(pause)) != nil else { return }
      }
    } onCancel: {
      let running = catchUps.withLock { tasks in
        defer { tasks = [:] }
        return Array(tasks.values)
      }
      for task in running { task.cancel() }
    }
  }

  private func catchUp(_ keys: Set<String>) {
    let id = UUID()
    let task = Task { [onHits, catchUps, store] in
      // What a cancelled catch-up did not reach is owed again: it goes back to pending
      let owed = await onHits(keys)
      if !owed.isEmpty {
        try? store.update {
          var next = $0
          next.pending.formUnion(owed)
          return next
        }
      }
      catchUps.withLock { _ = $0.removeValue(forKey: id) }
    }
    catchUps.withLock { $0[id] = task }
  }

  /// One stream, from the cursor to its end. True when it carried at least one page.
  private func followOnce(attempt: Int) async -> Bool {
    guard !store.read().slots.isEmpty, await torReady() else { return false }
    let today = WakeClock.today(now: now())
    var expected = Self.start(cursor: store.read().cursor, today: today)
    // Asked from a coarse boundary, never from the exact cursor, which would be one phone's
    // pseudonym; `WakeHits` skips what the cursor has passed
    expected.index = WakeClock.coarse(expected.index)
    var progressed = false
    do {
      for try await page in streamer.stream(
        day: expected.day, from: expected.index, attempt: attempt)
      {
        guard accepts(page, after: expected) else {
          throw WakeLogReadError(reason: "a frame that is not the next page")
        }
        expected = (page.day, page.endIndex)
        progressed = true
        let keys = hits.apply(page)
        guard !keys.isEmpty else { continue }
        // The keys are handled here, so they are not left pending for the next session open
        try? store.update {
          var next = $0
          next.pending.subtract(keys)
          return next
        }
        catchUp(keys)
      }
    } catch {
      if !(error is CancellationError) { log.debug("Wake stream ended (\(errorTypeName(error)))") }
    }
    return progressed
  }

  /// Where the stream starts: the cursor, held to the days the log keeps and to no day after today.
  static func start(cursor: WakeCursor?, today: Int) -> (day: UInt32, index: UInt64) {
    let oldest = max(0, today - (AppConstants.Mailbox.wakeRetentionDays - 1))
    guard let cursor, Int(cursor.day) <= today else { return (UInt32(today), 0) }
    if Int(cursor.day) < oldest { return (UInt32(oldest), 0) }
    return (cursor.day, cursor.index)
  }

  private func accepts(_ page: WakeLogPage, after expected: (day: UInt32, index: UInt64)) -> Bool {
    if page.day == expected.day { return page.firstIndex == expected.index }
    // A day that rolled; the clock of the phone may be a little behind the log's
    return page.day > expected.day && Int(page.day) <= WakeClock.today(now: now()) + 1
      && page.firstIndex == 0
  }

  private func torReady() async -> Bool {
    do {
      _ = try await tor.start(choice: { try bridges() }, hold: .mailboxes)
    } catch {
      return false
    }
    for await status in tor.statusUpdates() {
      if status == .ready { return true }
      if case .failed = status { return false }
    }
    return false
  }
}
