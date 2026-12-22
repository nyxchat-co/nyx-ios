import NyxDomain
import os

/// A `DeviceEpochRepository` that holds `epoch`, or none, or fails to read it.
public final class FakeDeviceEpoch: DeviceEpochRepository, @unchecked Sendable {
  public struct ReadFailure: Error {}

  private let lock = OSAllocatedUnfairLock<(epoch: Int64?, failing: Bool, reads: Int)>(
    initialState: (nil, false, 0))

  public init(epoch: Int64? = nil, failing: Bool = false) {
    lock.withLock { $0 = (epoch, failing, 0) }
  }

  /// How many times the AUTH read the epoch.
  public var reads: Int { lock.withLock { $0.reads } }

  public func get() throws -> Int64? {
    try lock.withLock { state in
      state.reads += 1
      if state.failing { throw ReadFailure() }
      return state.epoch
    }
  }

  public func set(_ epoch: Int64) { lock.withLock { $0.epoch = epoch } }

  public func clear() { lock.withLock { $0.epoch = nil } }
}

/// The persistent superseded flag, in memory.
public final class FakeSuperseded: AccountSupersededRepository, @unchecked Sendable {
  private let cell = StateCell(false)
  private let reads = OSAllocatedUnfairLock<[@Sendable (Int) -> Void]>(initialState: [])
  private let memoryReads = OSAllocatedUnfairLock<[@Sendable (Int) -> Void]>(initialState: [])
  private let readCount = OSAllocatedUnfairLock(initialState: 0)
  private let memoryReadCount = OSAllocatedUnfairLock(initialState: 0)

  public init() {}

  /// Runs `hook` with the number of the read, after the flag is read for that time and before the
  /// read returns what it found: a 4001 close that lands between a caller's check and its next
  /// step.
  public func onRead(_ hook: @escaping @Sendable (Int) -> Void) {
    reads.withLock { $0.append(hook) }
  }

  /// Runs `hook` with the number of the read, as `onRead` does, for a read from memory only: the
  /// look `connect()` makes under its lock, after the first one that may reach the store.
  public func onMemoryRead(_ hook: @escaping @Sendable (Int) -> Void) {
    memoryReads.withLock { $0.append(hook) }
  }

  public var isSuperseded: Bool {
    let value = cell.value
    let number = readCount.withLock { count -> Int in
      count += 1
      return count
    }
    for hook in reads.withLock({ $0 }) { hook(number) }
    return value
  }

  /// The flag as the process holds it: no read of the store, so no `onRead` hook runs.
  public var isSupersededInMemory: Bool {
    let value = cell.value
    let number = memoryReadCount.withLock { count -> Int in
      count += 1
      return count
    }
    for hook in memoryReads.withLock({ $0 }) { hook(number) }
    return value
  }

  /// How many times the flag was read as a store read.
  public var readsSoFar: Int { readCount.withLock { $0 } }

  /// How many times the flag was read from memory only.
  public var memoryReadsSoFar: Int { memoryReadCount.withLock { $0 } }
  public func observeIsSuperseded() -> AsyncStream<Bool> { cell.observe() }
  public func markSuperseded() { cell.value = true }
}
