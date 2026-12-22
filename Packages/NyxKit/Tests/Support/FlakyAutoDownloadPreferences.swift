import NyxDomain
import os

/// A string store whose reads and writes a test can fail, key by key: the encrypted preferences
/// with a Keychain that misbehaves.
public final class FlakyAutoDownloadPreferences: AutoDownloadPreferences {
  public struct Unreadable: Error {}

  private let state = OSAllocatedUnfairLock(
    initialState: (values: [String: String](), unreadable: Set<String>(), writable: true))

  public init() {}

  public var values: [String: String] {
    get { state.withLock { $0.values } }
    set { state.withLock { $0.values = newValue } }
  }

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
    try state.withLock { state in
      guard state.writable else { throw Unreadable() }
      state.values[key] = value
    }
  }
}
