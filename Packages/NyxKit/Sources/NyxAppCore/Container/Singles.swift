import Foundation

/// The instances a container hands out, each built the first time it is asked for and the same
/// one every time after: Hilt's `@Singleton` behind a `dagger.Lazy`, which `DoubleCheck` builds
/// once.
///
/// A build that throws stores nothing, so the next request builds again: a session part asked
/// for before the PIN fails on the closed key gate and is built once the gate is open. Each key
/// has a recursive lock of its own, held across its build, as `DoubleCheck` locks each binding:
/// two threads asking for the same instance get one build between them, and a request for any
/// other instance never waits on it, so a long build, the session's database open, holds up only
/// what needs its instance. A build that asks for the instances it needs takes their locks in
/// turn, on the same thread; since the graph has no cycle, no two builds wait on each other. A
/// build that asks for itself, a cycle, would recurse until the stack runs out.
///
/// `@unchecked Sendable`: `values`, `builds` and `buildLocks` are read and written only under
/// `lock`, which is never held across a build, and `values` holds `Sendable` values only.
final class Singles: @unchecked Sendable {
  private let lock = NSLock()
  private var values: [String: any Sendable] = [:]
  private var builds: [String] = []
  /// The lock of each key's build, made at the key's first request.
  private var buildLocks: [String: NSRecursiveLock] = [:]

  /// The instance under `key`, built by `make` when there is none yet.
  func value<Value: Sendable>(_ key: String, _ make: () throws -> Value) rethrows -> Value {
    if let value = stored(key, as: Value.self) { return value }
    let buildLock = lock.withLock {
      if let buildLock = buildLocks[key] { return buildLock }
      let buildLock = NSRecursiveLock()
      buildLocks[key] = buildLock
      return buildLock
    }
    buildLock.lock()
    defer { buildLock.unlock() }
    // Built by the request this one waited for
    if let value = stored(key, as: Value.self) { return value }
    let value = try make()
    lock.withLock {
      values[key] = value
      builds.append(key)
    }
    return value
  }

  /// Whether the instance under `key` has been built.
  func isBuilt(_ key: String) -> Bool {
    lock.withLock { values[key] != nil }
  }

  /// The keys built so far, in the order their builds ended, for the tests.
  var built: [String] {
    lock.withLock { builds }
  }

  private func stored<Value>(_ key: String, as _: Value.Type) -> Value? {
    lock.withLock { values[key] as? Value }
  }
}
