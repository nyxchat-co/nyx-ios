import NyxDomain
import os

/// `RatchetSessions` that records what the connection asks of it, as nyx-android's tests mock it.
///
/// `flushUntilCancelled(onSessionReady:)` records the call and parks until cancelled, the way the
/// real one does; `sessionReady(_:)` runs the callback it was given, as a session arriving would.
public final class FakeRatchetSessions: RatchetSessions {
  private struct State: Sendable {
    var inits: [String] = []
    var flushes = 0
    var announcements = 0
    var onSessionReady: (@Sendable () async -> Void)?
    var onMailboxSession: (@Sendable (RatchetPair) async -> Void)?
    var mailboxReaders = 0
    var served: [String] = []
  }

  private let state = OSAllocatedUnfairLock(initialState: State())

  public init() {}

  /// The messages `handleInit(_:)` was given, in order.
  public var inits: [String] { state.withLock { $0.inits } }

  /// How many times `flushUntilCancelled(onSessionReady:)` was called.
  public var flushes: Int { state.withLock { $0.flushes } }

  /// How many times `announceRestored()` was called.
  public var announcements: Int { state.withLock { $0.announcements } }

  /// Runs the callback of the flush that is parked, as a session becoming ready would, or the
  /// mailboxes' reader's when `pair` is one of a mailbox.
  public func sessionReady(_ pair: RatchetPair? = nil) async {
    if let pair {
      let callback = state.withLock { $0.onMailboxSession }
      await callback?(pair)
    } else {
      let callback = state.withLock { $0.onSessionReady }
      await callback?()
    }
  }

  /// How many readers of the mailboxes' sessions run now.
  public var mailboxReaders: Int { state.withLock { $0.mailboxReaders } }

  public func mailboxSessions(
    onSessionReady: @escaping @Sendable (RatchetPair) async -> Void
  ) -> @Sendable () async -> Void {
    state.withLock { $0.onMailboxSession = onSessionReady }
    return { [state] in
      state.withLock { $0.mailboxReaders += 1 }
      while !Task.isCancelled { try? await Task.sleep(for: .milliseconds(20)) }
      state.withLock { $0.mailboxReaders -= 1 }
    }
  }

  /// The mailboxes `serveMailbox(_:)` was called for, in order.
  public var served: [String] { state.withLock { $0.served } }

  public func serveMailbox(_ did: String) async -> [RatchetPair] {
    state.withLock { $0.served.append(did) }
    return []
  }

  public func handleInit(_ message: String) async {
    state.withLock { $0.inits.append(message) }
  }

  public func flushUntilCancelled(
    onSessionReady: @escaping @Sendable () async -> Void
  ) async {
    state.withLock {
      $0.flushes += 1
      $0.onSessionReady = onSessionReady
    }
    // Parks until the connection ends, as the real flush does
    while !Task.isCancelled { try? await Task.sleep(for: .milliseconds(20)) }
  }

  public func announceRestored() async {
    state.withLock { $0.announcements += 1 }
  }
}
