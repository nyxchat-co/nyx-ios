import CryptoKit
import Foundation

/// Where a device push key lives: two Keychain items that take turns (`docs/protocols/push.md`,
/// "Registration"), the port of nyx-android's `DevicePushKeySlot`. The current slot, which the push
/// state records (`PushState.currentKey`), holds the key the mediator seals wakes under; the other
/// one holds the key of the registration in flight, the pending key, until its ACK makes it
/// current. Rotating is then one write of the push state, and the ACK deletes the key of the slot
/// that was current.
public enum DevicePushKeySlot: String, Sendable, Hashable, CaseIterable, Codable {
  case a
  case b

  /// The Keychain account of the slot's item, Android's Keystore alias.
  public var alias: String {
    switch self {
    case .a: "nyx_device_push_key_a"
    case .b: "nyx_device_push_key_b"
    }
  }

  /// How the push state records the slot.
  public var wire: String { rawValue }

  /// The slot that is not this one.
  public var other: DevicePushKeySlot { self == .a ? .b : .a }

  /// The slot recorded as `wire`, or nil for none.
  public static func fromWire(_ wire: String?) -> DevicePushKeySlot? {
    guard let wire else { return nil }
    return allCases.first { Array($0.wire.utf8) == Array(wire.utf8) }
  }
}

/// Where the device push keys are kept: the two Keychain items of `DevicePushKeySlot` and nothing
/// else, the iOS side of nyx-android's `PushKeystore`. `PushKeyKeychain` is the one
/// implementation.
///
/// Android imports each key into the Keystore, which opens a wake without handing the key out;
/// the iOS Keychain hands the key to the process, so `DevicePushKeys` opens the wake with CryptoKit.
/// Every call blocks on the Keychain, so callers make them off the main thread.
public protocol PushKeyStore: Sendable {
  /// Stores `key`, 32 bytes, in `slot`, replacing whatever was there.
  func importKey(_ key: SymmetricKey, at slot: DevicePushKeySlot) throws

  /// The key in `slot`, or nil when there is none.
  ///
  /// - Throws: when the Keychain cannot be read.
  func key(at slot: DevicePushKeySlot) throws -> SymmetricKey?

  /// Deletes the key in `slot`, if there is one.
  func deleteKey(at slot: DevicePushKeySlot) throws
}

/// The device push keys (`docs/protocols/push.md`, "Registration"), the port of nyx-android's
/// `DevicePushKeys`: 32 random bytes per registration attempt, kept in the Keychain, sent once in
/// `push-register`. They open a wake's `p` and nothing else; they are neither Navia nor database
/// keys, so opening a wake needs no PIN and leaves the KeyGate closed (R1). Every call blocks on
/// the Keychain.
public struct DevicePushKeys: Sendable {
  /// The length of a device push key: AES-256.
  public static let keyLength = 32

  private let store: any PushKeyStore

  public init(store: any PushKeyStore) {
    self.store = store
  }

  /// A fresh device push key in `slot`, replacing whatever was there. Returns it for the one frame
  /// that carries it; CryptoKit holds its bytes and wipes them when the last copy of the key is
  /// released.
  public func create(in slot: DevicePushKeySlot) throws -> SymmetricKey {
    let key = SymmetricKey(size: .bits256)
    try store.importKey(key, at: slot)
    return key
  }

  /// The plaintext of `sealed` under the key in `current`, then under the other slot's; with no
  /// current slot, under A, then B. Nil when it opens under neither. A slot whose key cannot be
  /// read counts as one it does not open under, so the other slot is still tried; never throws.
  public func open(current: DevicePushKeySlot?, sealed: WakePayload.Sealed) -> Data? {
    let order = current.map { [$0, $0.other] } ?? DevicePushKeySlot.allCases
    for slot in order {
      // A wake sealed under another key fails its tag here. So does a key of another size, and
      // a Keychain that cannot be read gives no key: each opens nothing, and the other slot is
      // tried.
      guard let key = try? store.key(at: slot),
        let box = try? AES.GCM.SealedBox(combined: sealed.nonce + sealed.ciphertext),
        let plaintext = try? AES.GCM.open(box, using: key, authenticating: WakePayload.aad)
      else { continue }
      return plaintext
    }
    return nil
  }

  /// The key in `slot`, to register a second platform (`apns-voip`) under the key the wakes are
  /// opened with. Nil when the slot holds none or cannot be read.
  public func existing(in slot: DevicePushKeySlot) -> SymmetricKey? {
    (try? store.key(at: slot)) ?? nil
  }

  /// Deletes the key in `slot`.
  public func delete(_ slot: DevicePushKeySlot) throws {
    try store.deleteKey(at: slot)
  }

  /// Deletes the keys in both slots. Both deletions are tried; the first failure is thrown once
  /// both have run.
  public func deleteAll() throws {
    var failure: (any Error)?
    for slot in DevicePushKeySlot.allCases {
      do {
        try delete(slot)
      } catch {
        failure = failure ?? error
      }
    }
    if let failure { throw failure }
  }
}
