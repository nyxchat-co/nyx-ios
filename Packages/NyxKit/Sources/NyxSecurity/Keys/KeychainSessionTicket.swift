import Foundation
import NyxDomain
import NyxFoundation
import Security
import os

/// `SessionTicket` over the Keychain (`docs/parity.md`, IA2).
///
/// `issue(_:)` draws a random 32-byte key that stays in this object's memory alone, seals the two
/// data keys under it with AES-256-GCM (`KeyVault.seal`), and stores `nonce || sealed` (92 bytes)
/// in one generic password of the service `service` in the app's private access group, which the
/// notification service extension does not list: readable only while the device is unlocked, on
/// this device only, never synchronized (`KeychainStore`). A locked device therefore holds the
/// sealed keys behind its passcode and the key that opens them in a suspended process; neither
/// alone opens anything.
///
/// `redeem()` takes the key out first, so a ticket serves one redeem, and removes the item whatever
/// it finds. A process that ends takes the key with it: the item it left opens nothing and goes at
/// the next `issue(_:)` or `discard()`. No Secure Enclave key wraps it: the key never leaves memory.
///
/// CryptoKit keeps a copy of the key in its `SymmetricKey`, which no wipe reaches.
public final class KeychainSessionTicket: SessionTicket {
  /// The Keychain service of the item.
  static let service = "com.nyx.nyxchat.resume"

  static let account = "resume_ticket"

  private static let nonceBytes = 12

  /// `nonce || ciphertext || tag`.
  static let itemBytes = nonceBytes + UnwrappedKeys.blockBytes + 16

  private static let aad = Array(service.utf8)

  private struct State {
    /// The key the stored ticket is sealed under.
    var key: SecretBytes?
    /// False only once this process has removed the item: a process starts not knowing what the
    /// one before it left.
    var itemMayExist = true
  }

  // Unchecked: `SecretBytes` is not `Sendable`, and the key only moves in and out under the lock.
  private let state = OSAllocatedUnfairLock(uncheckedState: State())
  private let store: KeychainStore
  private let presence: (any PresenceLooking)?
  private let log: NyxLog

  /// The ticket in the app's private access group `accessGroup`. The presence check refuses the
  /// redeem once its first reminder is out or its erase is due, and restarts no count: a return
  /// with no PIN is no proof of presence.
  public convenience init(accessGroup: String, presence: (any PresenceLooking)?) {
    self.init(
      accessGroup: accessGroup, items: SecurityFrameworkItemCalls(), presence: presence,
      log: NyxLog(.keys))
  }

  init(
    accessGroup: String, items: any KeychainItemCalls, presence: (any PresenceLooking)?,
    log: NyxLog
  ) {
    store = KeychainStore(service: Self.service, accessGroup: accessGroup, items: items)
    self.presence = presence
    self.log = log
  }

  /// The access group of the item, for the wiring test.
  var accessGroup: String { store.accessGroup }

  /// Whether a ticket is held, for the tests.
  var isHeld: Bool {
    state.withLockUnchecked { $0.key != nil }
  }

  public func issue(_ keys: UnwrappedKeys) throws {
    takeKey()?.wipe()
    let key = try SecureRandom.secret(count: 32)
    do {
      let nonce = try SecureRandom.bytes(count: Self.nonceBytes)
      let block = keys.toBlock()
      defer { block.wipe() }
      let sealed = try KeyVault.seal(kek: key, nonce: nonce, aad: Self.aad, block: block)
      try store.delete(account: Self.account)
      state.withLockUnchecked { $0.itemMayExist = true }
      guard try store.add(Data(nonce + sealed), account: Self.account) else {
        throw KeychainError(status: errSecDuplicateItem)
      }
    } catch {
      key.wipe()
      throw error
    }
    let raced = state.withLockUnchecked { state -> SecretBytes? in
      defer { state.key = key }
      return state.key
    }
    raced?.wipe()
  }

  @concurrent
  public func redeem() async throws -> UnwrappedKeys? {
    guard let key = takeKey() else {
      removeItem()
      return nil
    }
    defer { key.wipe() }
    let item: Data?
    do {
      item = try store.read(account: Self.account)
    } catch {
      removeItem()
      throw error
    }
    removeItem()
    guard let item, item.count == Self.itemBytes else {
      log.security("Resume ticket missing or of the wrong size")
      return nil
    }
    let keys: UnwrappedKeys
    do {
      let bytes = [UInt8](item)
      let block = try KeyVault.open(
        kek: key, nonce: Array(bytes[..<Self.nonceBytes]), aad: Self.aad,
        sealed: Array(bytes[Self.nonceBytes...]))
      defer { block.wipe() }
      keys = try UnwrappedKeys.fromBlock(block)
    } catch {
      log.security("Resume ticket did not open: \(errorTypeName(error))")
      return nil
    }
    if let presence, await presence.refusesResume() {
      keys.zero()
      return nil
    }
    return keys
  }

  public func discard() {
    let (key, itemMayExist) = state.withLockUnchecked { state in
      defer { state.key = nil }
      return (state.key, state.itemMayExist)
    }
    key?.wipe()
    if key != nil || itemMayExist { removeItem() }
  }

  private func takeKey() -> SecretBytes? {
    state.withLockUnchecked { state in
      defer { state.key = nil }
      return state.key
    }
  }

  /// Removes the item; a refusal leaves an item no key opens, which the next removal takes.
  private func removeItem() {
    do {
      try store.delete(account: Self.account)
      state.withLockUnchecked { $0.itemMayExist = false }
    } catch {
      log.security("Resume ticket not removed: \(errorTypeName(error))")
    }
  }
}
