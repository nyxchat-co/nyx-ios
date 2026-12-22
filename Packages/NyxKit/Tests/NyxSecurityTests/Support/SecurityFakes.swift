import Foundation
import NyxDomain
import NyxFoundation
import Security
import os

@testable import NyxSecurity

/// A `KeychainStoring` in memory, which counts its calls and can be told to refuse them.
final class InMemoryKeychainStore: KeychainStoring {
  private struct State {
    var items: [String: Data] = [:]
    var calls = 0
    var writes = 0
    var failure: OSStatus?
    var writeFailure: OSStatus?
    var storedBeforeNextAdd: Data?

    /// Counts a call, and throws the failure when one is set.
    mutating func call() throws {
      calls += 1
      if let failure { throw KeychainError(status: failure) }
    }
  }

  private let state = OSAllocatedUnfairLock(initialState: State())

  /// Every call made so far, failed ones included.
  var calls: Int { state.withLock { $0.calls } }

  /// Every `add` and `write` call made so far, failed ones included.
  var writes: Int { state.withLock { $0.writes } }

  /// The items, by account.
  var items: [String: Data] { state.withLock { $0.items } }

  /// Makes every later call throw `KeychainError(status:)`, or succeed again for nil.
  func fail(with status: OSStatus?) {
    state.withLock { $0.failure = status }
  }

  /// Makes every later `add` and `write` throw `KeychainError(status:)` while reads and deletes
  /// still work, or succeed again for nil.
  func failWrites(with status: OSStatus?) {
    state.withLock { $0.writeFailure = status }
  }

  /// Stores `value` under the account of the next `add` just before it runs, as another process
  /// racing to the same item would.
  func storeBeforeNextAdd(_ value: Data) {
    state.withLock { $0.storedBeforeNextAdd = value }
  }

  /// Sets the item of `account` directly, counting no call.
  func seed(_ value: Data?, account: String) {
    state.withLock { $0.items[account] = value }
  }

  func read(account: String) throws -> Data? {
    try state.withLock { state in
      try state.call()
      return state.items[account]
    }
  }

  func add(_ value: Data, account: String) throws -> Bool {
    try state.withLock { state in
      state.writes += 1
      try state.call()
      if let writeFailure = state.writeFailure { throw KeychainError(status: writeFailure) }
      if let raced = state.storedBeforeNextAdd {
        state.storedBeforeNextAdd = nil
        state.items[account] = raced
      }
      guard state.items[account] == nil else { return false }
      state.items[account] = value
      return true
    }
  }

  func write(_ value: Data, account: String) throws {
    try state.withLock { state in
      state.writes += 1
      try state.call()
      if let writeFailure = state.writeFailure { throw KeychainError(status: writeFailure) }
      state.items[account] = value
    }
  }

  func delete(account: String) throws {
    try state.withLock { state in
      try state.call()
      state.items[account] = nil
    }
  }

  func deleteAll() throws {
    try state.withLock { state in
      try state.call()
      state.items.removeAll()
    }
  }
}

/// An `InstallMarking` in memory, which can be told to fail its writes.
final class InMemoryInstallMarker: InstallMarking {
  private struct State {
    var present = false
    var writeFails = false
  }

  private let state = OSAllocatedUnfairLock(initialState: State())

  /// Makes every later `create()` throw, or succeed again for false.
  func failWrites(_ fails: Bool) {
    state.withLock { $0.writeFails = fails }
  }

  func exists() -> Bool {
    state.withLock { $0.present }
  }

  func create() throws {
    try state.withLock { state in
      if state.writeFails { throw CocoaError(.fileWriteNoPermission) }
      state.present = true
    }
  }

  func remove() throws {
    state.withLock { $0.present = false }
  }
}

/// A `KeyWrapping` that stores a secret behind a fixed prefix, so a test knows the bytes it wraps.
final class TransparentKeyWrapper: KeyWrapping {
  static let prefix = Data("wrapped:".utf8)

  private let prepared = OSAllocatedUnfairLock(initialState: 0)

  /// How many times `prepareKey()` ran.
  var prepareCount: Int { prepared.withLock { $0 } }

  func prepareKey() throws {
    prepared.withLock { $0 += 1 }
  }

  func hasKey() throws -> Bool { prepareCount > 0 }

  func wrap(_ secret: SecretBytes) throws -> Data {
    Self.prefix + secret.withUnsafeBytes { Data($0) }
  }

  func unwrap(_ wrapped: Data) throws -> SecretBytes {
    guard wrapped.starts(with: Self.prefix) else { throw KeyWrapError.unwrapFailed }
    return SecretBytes(copying: wrapped.dropFirst(Self.prefix.count))
  }

  func deleteKey() throws {
    prepared.withLock { $0 = 0 }
  }
}

extension SecretBytes {
  /// The bytes, copied, for an assertion.
  var bytes: [UInt8] { withUnsafeBytes { Array($0) } }
}
