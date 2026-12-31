import NyxDomain
import os

/// A string store whose reads and writes a test can fail, key by key: the encrypted preferences
/// with a Keychain that misbehaves.
public final class FlakyAutoDownloadPreferences: AutoDownloadPreferences {
  public struct Unreadable: Error {}

  private let state = OSAllocatedUnfairLock(
    initialState: (
      values: [String: String](), unreadable: Set<String>(), writable: true,
      writes: [[String: String]]()
    ))

  public init() {}

  public var values: [String: String] {
    get { state.withLock { $0.values } }
    set { state.withLock { $0.values = newValue } }
  }

  /// What each write stored, oldest first.
  public var writes: [[String: String]] { state.withLock { $0.writes } }

  /// From now on, reading `key` throws.
  public func unreadable(_ key: String) { state.withLock { _ = $0.unreadable.insert(key) } }

  /// From now on, reading `key` works again.
  public func readable(_ key: String) { state.withLock { _ = $0.unreadable.remove(key) } }

  /// Whether writes go through.
  public func writable(_ writable: Bool) { state.withLock { $0.writable = writable } }

  public func getString(_ key: String) throws -> String? {
    try state.withLock { state in
      if state.unreadable.contains(key) { throw Unreadable() }
      return state.values[key]
    }
  }

  public func putString(_ key: String, _ value: String) throws {
    try putStrings([key: value])
  }

  public func putStrings(_ values: [String: String]) throws {
    try state.withLock { state in
      guard state.writable else { throw Unreadable() }
      state.values.merge(values) { _, new in new }
      state.writes.append(values)
    }
  }
}
