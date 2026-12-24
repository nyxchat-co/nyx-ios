import os

/// The live observations of a `NyxDatabase` and whether it is locked: what ends every stream at
/// the lock, without an error, and keeps a later `observe(_:)` from starting one.
///
/// `StoreObservation` registers each stream here when it starts and takes it out when it ends.
/// `lockAndFinishAll()` sets the lock flag and finishes every registered stream in one step, so a
/// stream is either registered before the lock and finished by it, or refused after it.
final class ObservationRegistry: Sendable {
  private struct State {
    var isLocked = false
    var nextID: UInt64 = 0
    var finishers: [UInt64: @Sendable () -> Void] = [:]
  }

  private let state = OSAllocatedUnfairLock(uncheckedState: State())

  /// Whether the database is locked: its streams end quietly and none starts.
  var isLocked: Bool { state.withLock { $0.isLocked } }

  /// The number of streams registered.
  var count: Int { state.withLock { $0.finishers.count } }

  /// Registers a stream, whose `finish` ends it without an error and stops its observation.
  ///
  /// - Returns: the stream's id, or nil when the database is locked and `finish` was not kept.
  func register(finish: @escaping @Sendable () -> Void) -> UInt64? {
    state.withLock { state in
      guard !state.isLocked else { return nil }
      state.nextID += 1
      state.finishers[state.nextID] = finish
      return state.nextID
    }
  }

  /// Takes a stream out, once it has ended.
  func unregister(_ id: UInt64) {
    state.withLock { $0.finishers[id] = nil }
  }

  /// Locks, then finishes every registered stream without an error.
  func lockAndFinishAll() {
    let finishers = state.withLock { state in
      state.isLocked = true
      defer { state.finishers = [:] }
      return Array(state.finishers.values)
    }
    for finish in finishers { finish() }
  }

  /// Finishes every registered stream without an error and without locking: the streams of a pool
  /// that was replaced end, and start again on the new one.
  func finishAll() {
    let finishers = state.withLock { state in
      defer { state.finishers = [:] }
      return Array(state.finishers.values)
    }
    for finish in finishers { finish() }
  }

  /// Unlocks, for the next open.
  func unlock() {
    state.withLock { $0.isLocked = false }
  }
}
