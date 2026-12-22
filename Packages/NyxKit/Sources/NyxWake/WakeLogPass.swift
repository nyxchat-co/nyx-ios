import Foundation
import NyxDomain
import NyxFoundation
import NyxOnion
import NyxTor

/// What a pass needs of Tor: the controller's start with a hold, its release and its status.
public protocol WakeTor: Sendable {
  func statusUpdates() -> AsyncStream<TorStatus>
  /// Where the route stands: a pass ends at once while the phone has no network.
  var route: TorRoute { get }
  func start(choice: @Sendable () async throws -> TorBridgeChoice, hold: TorHold?) async throws
    -> TorStatus
  func release(_ hold: TorHold) async
  func holdAwake() async
  func releaseAwake() async
}

extension TorController: WakeTor {}

/// One read of the wake log by the closed app (`docs/protocols/mailboxes.md`, "The wake log"): start
/// Tor with the bridge choice and the remembered route the wake store holds (the keychain is not readable on a locked phone),
/// awake for the length of the pass whatever the background left it as, read the log from the cursor
/// on the isolation key `nyx-wake`, match, notify and store the hits and the cursor (`WakeHits`),
/// stop Tor. It never authenticates and
/// never opens the database, Navia or a key. An iOS refresh task lasts about 30 s: when Tor is not
/// ready in time, or the read does not finish, the pass ends without a notification and the next
/// task tries again.
public final class WakeLogPass: Sendable {
  private let tor: any WakeTor
  private let reader: any WakeLogReader
  private let hits: WakeHits
  private let store: WakeTagStore
  private let sleep: @Sendable (Duration) async throws -> Void
  private let now: @Sendable () -> Int64
  private let log = NyxLog(.push)

  public init(
    tor: any WakeTor, reader: any WakeLogReader, hits: WakeHits, store: WakeTagStore,
    sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
    now: @escaping @Sendable () -> Int64 = { SystemClock().currentTimeMillis }
  ) {
    self.tor = tor
    self.reader = reader
    self.hits = hits
    self.store = store
    self.sleep = sleep
    self.now = now
  }

  /// True when the pass is done or has nothing to do; false when it did not finish.
  public func run() async -> Bool {
    guard !store.read().slots.isEmpty else { return true }
    // A client the background put to sleep serves no read: it is awake for the pass, and sleeps
    // again after only if nothing else has woken it, the app coming to the foreground included
    await tor.holdAwake()
    var done = false
    if await started() { done = await finish() }
    await tor.release(.wake)
    await tor.releaseAwake()
    return done
  }

  private func started() async -> Bool {
    do {
      _ = try await tor.start(choice: { [store] in try store.bridges() }, hold: .wake)
      return !tor.route.offline
    } catch {
      log.warning("Wake pass: Tor not started (\(errorTypeName(error)))")
      return false
    }
  }

  private func finish() async -> Bool {
    guard await torReady() else { return false }
    return await withTaskGroup(of: Bool.self) { group in
      group.addTask { await self.readLog() }
      group.addTask {
        try? await self.sleep(AppConstants.Mailbox.wakePassMax)
        return false
      }
      let first = await group.next() ?? false
      group.cancelAll()
      return first
    }
  }

  private func torReady() async -> Bool {
    await withTaskGroup(of: Bool.self) { group in
      group.addTask {
        for await status in self.tor.statusUpdates() {
          if status == .ready { return true }
          // A stall is a step of the controller's ladder, not the end of the pass; the wait is
          // bounded by `wakeTorReady`
          if self.tor.route.offline { return false }
        }
        return false
      }
      group.addTask {
        try? await self.sleep(AppConstants.Mailbox.wakeTorReady)
        return false
      }
      let first = await group.next() ?? false
      group.cancelAll()
      return first
    }
  }

  private func readLog() async -> Bool {
    // The log of a new day rolls over a minute after midnight, when its first page can be there
    let today = WakeClock.today(now: now())
    if let cursor = store.read().cursor, Int(cursor.day) > today + 1 {
      // A cursor past tomorrow is a bad page's work: reading from it would never notify again.
      // Tomorrow's is a page of a log that rolled while this clock was behind
      try? store.update {
        var next = $0
        next.cursor = nil
        return next
      }
    }
    let first = max(
      Int(store.read().cursor?.day ?? UInt32(today)),
      today - (AppConstants.Mailbox.wakeRetentionDays - 1), 0)
    guard first <= today else { return true }
    do {
      for day in first...today {
        let day = UInt32(day)
        // Asked from a coarse boundary, never from the exact cursor (one phone's pseudonym)
        var from = WakeClock.coarse(
          store.read().cursor.flatMap { $0.day == day ? $0.index : nil } ?? 0)
        while let page = try await reader.page(day: day, from: from) {
          guard page.day == day, page.firstIndex == from else {
            throw WakeLogReadError(reason: "a page that is not the one asked for")
          }
          hits.apply(page)
          if page.entries.isEmpty { break }
          from = page.endIndex
        }
      }
      return true
    } catch {
      if !(error is CancellationError) {
        log.warning("Wake pass: log not read (\(errorTypeName(error)))")
      }
      return false
    }
  }
}
