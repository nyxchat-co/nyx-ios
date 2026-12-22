import os

/// Runs operations one at a time per key, in the order they arrive, and operations of different
/// keys side by side.
///
/// The counterpart of the per-key `Mutex`es of nyx-android: the per-conversation send queues of
/// `MessageRepositoryImpl` (a group fan-out never holds up another chat) and the per-DID locks of
/// `MediatorAuthAdvertiser`. Each key has an `AsyncLock`, so the order, cancellation and
/// reentrancy rules are that lock's: first come, first served; a task cancelled while it waits
/// throws `CancellationError` and its operation never runs; an operation must not run another
/// operation of its own key, which would wait for itself.
///
/// A key's lock exists while an operation of the key runs or waits, and is dropped when the last
/// one leaves, so the executor holds only the keys in hand.
public final class KeyedSerialExecutor<Key: Hashable & Sendable>: Sendable {
  private struct Entry: Sendable {
    let lock = AsyncLock()
    /// The operations of the key that run or wait.
    var users = 0
  }

  private let entries = OSAllocatedUnfairLock(initialState: [Key: Entry]())

  public init() {}

  /// Runs `operation` on the caller's actor once every earlier operation of `key` has finished.
  ///
  /// - Throws: `CancellationError` when the task is cancelled while it waits for its turn, in
  ///   which case `operation` does not run; otherwise whatever `operation` throws.
  public func run<T>(
    _ key: Key,
    isolation: isolated (any Actor)? = #isolation,
    _ operation: () async throws -> T
  ) async throws -> T {
    let lock = entries.withLock { entries in
      var entry = entries[key] ?? Entry()
      entry.users += 1
      entries[key] = entry
      return entry.lock
    }
    defer {
      entries.withLock { entries in
        guard var entry = entries[key] else { return }
        entry.users -= 1
        entries[key] = entry.users == 0 ? nil : entry
      }
    }
    return try await lock.withLock(isolation: isolation, operation)
  }

  /// The number of keys with an operation that runs or waits.
  var activeKeyCount: Int { entries.withLock { $0.count } }

  /// The number of operations of `key` waiting for their turn, for a test that waits until an
  /// operation is queued behind another.
  public func waiterCount(for key: Key) -> Int {
    entries.withLock { $0[key]?.lock }?.waiterCount ?? 0
  }
}
