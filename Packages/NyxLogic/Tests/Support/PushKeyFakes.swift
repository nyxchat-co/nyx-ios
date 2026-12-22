import CryptoKit
import NyxPushCore
import Security
import os

// The device push key store that NyxPushCoreTests and NyxPushTests share: the wake path opens wakes
// under its keys, and the app's push registrar makes and drops them.

/// `PushKeyStore` over keys held in memory: the device push key half of nyx-android's
/// `JcaPushKeystore`. It keeps the Keychain's shape: a key is 32 bytes in a slot, and a slot can be
/// made unreadable, as a Keychain that cannot read the item is.
public final class InMemoryPushKeyStore: PushKeyStore, Sendable {
  private struct State: Sendable {
    var keys: [DevicePushKeySlot: [UInt8]] = [:]
    var imports: [DevicePushKeySlot] = []
    var deletions: [DevicePushKeySlot] = []
    var unreadable: [DevicePushKeySlot: PushKeyKeychainError] = [:]
    var failingDeletions: Set<DevicePushKeySlot> = []
    var failingImports = false
  }

  private let state = OSAllocatedUnfairLock(initialState: State())
  private let readHook = OSAllocatedUnfairLock<(@Sendable () -> Void)?>(initialState: nil)

  public init() {}

  /// Runs `hook` on every read of a key, before the read: for a change another process makes
  /// while a wake is being opened.
  public func onRead(_ hook: @escaping @Sendable () -> Void) {
    readHook.withLock { $0 = hook }
  }

  /// The raw bytes of each key stored, by slot.
  public var keys: [DevicePushKeySlot: [UInt8]] { state.withLock { $0.keys } }

  /// Every slot imported into, in order, repeats included.
  public var imports: [DevicePushKeySlot] { state.withLock { $0.imports } }

  /// Every slot deleted, in order, repeats included.
  public var deletions: [DevicePushKeySlot] { state.withLock { $0.deletions } }

  /// Stores `bytes` in `slot` as the app's registrar would.
  public func importRaw(_ bytes: [UInt8], at slot: DevicePushKeySlot) {
    state.withLock {
      $0.keys[slot] = bytes
      $0.imports.append(slot)
    }
  }

  /// Drops every key and the record of the imports and deletions, as a fresh keystore starts:
  /// `importedKeys.clear()` of Android's tests.
  public func reset() {
    state.withLock {
      $0.keys = [:]
      $0.imports = []
      $0.deletions = []
    }
  }

  /// Makes reading `slot` throw `error`, as a Keychain that cannot read the item does.
  public func makeUnreadable(_ slot: DevicePushKeySlot, _ error: PushKeyKeychainError) {
    state.withLock { $0.unreadable[slot] = error }
  }

  /// Makes deleting `slot` throw.
  public func makeDeletionFail(_ slot: DevicePushKeySlot) {
    state.withLock { _ = $0.failingDeletions.insert(slot) }
  }

  /// Makes every import throw.
  public func makeImportsFail() {
    state.withLock { $0.failingImports = true }
  }

  public func importKey(_ key: SymmetricKey, at slot: DevicePushKeySlot) throws {
    let bytes = key.withUnsafeBytes { Array($0) }
    try state.withLock {
      if $0.failingImports { throw PushKeyKeychainError.status(errSecInteractionNotAllowed) }
      $0.keys[slot] = bytes
      $0.imports.append(slot)
    }
  }

  public func key(at slot: DevicePushKeySlot) throws -> SymmetricKey? {
    readHook.withLock { $0 }?()
    return try state.withLock {
      if let error = $0.unreadable[slot] { throw error }
      return $0.keys[slot].map { SymmetricKey(data: $0) }
    }
  }

  public func deleteKey(at slot: DevicePushKeySlot) throws {
    try state.withLock {
      $0.deletions.append(slot)
      if $0.failingDeletions.contains(slot) {
        throw PushKeyKeychainError.status(errSecInteractionNotAllowed)
      }
      $0.keys[slot] = nil
    }
  }
}
