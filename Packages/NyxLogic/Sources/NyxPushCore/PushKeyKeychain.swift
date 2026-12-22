import CryptoKit
import Foundation
import Security

/// `PushKeyStore` over the iOS Keychain: the two device push key items and nothing else, the iOS
/// side of nyx-android's `AndroidPushKeystore` (plan R6).
///
/// Each key is a generic password of the service `com.nyx.nyxchat.push`, under its slot's alias,
/// in the shared Keychain access group that the app and the notification service extension both
/// list (`$(AppIdentifierPrefix)com.nyx.nyxchat.shared`), passed explicitly on every call, so no
/// item lands in a group by the order of `keychain-access-groups`. It is
/// `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`, so the extension reads it while the device
/// is locked, once it has been unlocked after boot, as Android's key needs no user authentication;
/// it never syncs and never leaves the device in a backup. It is neither a Navia nor a database
/// key. Constructing this value touches nothing.
public struct PushKeyKeychain: PushKeyStore {
  /// The service of both items.
  public static let service = "com.nyx.nyxchat.push"

  /// The Info.plist key whose value is the shared access group, written as
  /// `$(AppIdentifierPrefix)com.nyx.nyxchat.shared` and expanded by the build.
  public static let accessGroupInfoKey = "NyxSharedKeychainAccessGroup"

  /// The shared access group without the team prefix the build puts before it.
  public static let sharedGroupSuffix = "com.nyx.nyxchat.shared"

  /// The access group of both items.
  public let accessGroup: String

  private let calls: any KeychainCalls

  /// The keys in `accessGroup`.
  public init(accessGroup: String) {
    self.init(accessGroup: accessGroup, calls: SecurityKeychainCalls())
  }

  /// The keys in the shared access group named in `bundle`'s Info.plist, or nil when it names
  /// none: no `NyxSharedKeychainAccessGroup`, a value the build did not expand, or one that is not
  /// the shared group.
  public init?(bundle: Bundle) {
    guard let group = Self.sharedAccessGroup(in: bundle) else { return nil }
    self.init(accessGroup: group)
  }

  init(accessGroup: String, calls: any KeychainCalls) {
    self.accessGroup = accessGroup
    self.calls = calls
  }

  /// The shared access group `bundle`'s Info.plist names, or nil when it names none.
  public static func sharedAccessGroup(in bundle: Bundle) -> String? {
    guard let group = bundle.object(forInfoDictionaryKey: accessGroupInfoKey) as? String else {
      return nil
    }
    return isSharedAccessGroup(group) ? group : nil
  }

  /// Whether `group` is the shared access group behind a team prefix the build expanded.
  static func isSharedAccessGroup(_ group: String) -> Bool {
    let units = Array(group.utf8)
    let suffix = Array(("." + sharedGroupSuffix).utf8)
    guard units.count > suffix.count, Array(units.suffix(suffix.count)) == suffix else {
      return false
    }
    // The team prefix is letters and digits only: `$(…)` is a setting the build left as it was.
    return units.dropLast(suffix.count).allSatisfy { unit in
      (UInt8(ascii: "A")...UInt8(ascii: "Z")).contains(unit)
        || (UInt8(ascii: "a")...UInt8(ascii: "z")).contains(unit)
        || (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(unit)
    }
  }

  public func importKey(_ key: SymmetricKey, at slot: DevicePushKeySlot) throws {
    guard key.bitCount == DevicePushKeys.keyLength * 8 else {
      throw PushKeyKeychainError.wrongKeySize
    }
    try deleteKey(at: slot)
    // The key bytes go to Security from a buffer of this call's own, zeroed once the call has
    // returned; the copies Security and the bridge to it make are theirs.
    let buffer = UnsafeMutableRawBufferPointer.allocate(
      byteCount: DevicePushKeys.keyLength, alignment: 1)
    defer {
      if let base = buffer.baseAddress {
        _ = memset_s(base, buffer.count, 0, buffer.count)
      }
      buffer.deallocate()
    }
    key.withUnsafeBytes { buffer.copyMemory(from: $0) }
    guard let base = buffer.baseAddress else { throw PushKeyKeychainError.wrongKeySize }
    let status = add(
      slot, value: Data(bytesNoCopy: base, count: buffer.count, deallocator: .none))
    guard status == errSecSuccess else { throw PushKeyKeychainError.status(status) }
  }

  public func key(at slot: DevicePushKeySlot) throws -> SymmetricKey? {
    var request = query(slot)
    request[kSecReturnData as String] = true
    request[kSecMatchLimit as String] = kSecMatchLimitOne
    let (status, value) = calls.copyMatching(request)
    switch status {
    case errSecSuccess:
      // The bytes are in a buffer Security allocated; it is released, not zeroed, once the key
      // is built.
      guard let value else { throw PushKeyKeychainError.unexpectedValue }
      return SymmetricKey(data: value)
    case errSecItemNotFound:
      return nil
    default:
      throw PushKeyKeychainError.status(status)
    }
  }

  public func deleteKey(at slot: DevicePushKeySlot) throws {
    let status = calls.delete(query(slot))
    guard status == errSecSuccess || status == errSecItemNotFound else {
      throw PushKeyKeychainError.status(status)
    }
  }

  /// What names the item of `slot`, and only that item: the class, the service, the alias, the
  /// access group, and never a synchronizable item.
  private func query(_ slot: DevicePushKeySlot) -> [String: Any] {
    [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: Self.service,
      kSecAttrAccount as String: slot.alias,
      kSecAttrAccessGroup as String: accessGroup,
      kSecAttrSynchronizable as String: false,
    ]
  }

  /// Adds the item of `slot` holding `value`, readable after the first unlock, on this device
  /// only.
  private func add(_ slot: DevicePushKeySlot, value: Data) -> OSStatus {
    var attributes = query(slot)
    attributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
    attributes[kSecValueData as String] = value
    return calls.add(attributes)
  }
}

/// Why `PushKeyKeychain` failed. Its text names the case and the status only.
public enum PushKeyKeychainError: Error, Sendable, Hashable, CustomStringConvertible {
  /// A Security call answered `status`.
  case status(OSStatus)
  /// The Keychain answered with no data where it had found the item.
  case unexpectedValue
  /// A key to store was not 32 bytes.
  case wrongKeySize

  public var description: String {
    switch self {
    case .status(let status): "Keychain status \(status)"
    case .unexpectedValue: "Keychain returned no data"
    case .wrongKeySize: "Device push key is not 32 bytes"
    }
  }
}

/// The Security calls `PushKeyKeychain` makes, so a test can see every query it builds.
protocol KeychainCalls: Sendable {
  func add(_ attributes: [String: Any]) -> OSStatus
  func copyMatching(_ query: [String: Any]) -> (OSStatus, Data?)
  func delete(_ query: [String: Any]) -> OSStatus
}

/// `KeychainCalls` over Security's `SecItem` functions.
struct SecurityKeychainCalls: KeychainCalls {
  func add(_ attributes: [String: Any]) -> OSStatus {
    SecItemAdd(attributes as CFDictionary, nil)
  }

  func copyMatching(_ query: [String: Any]) -> (OSStatus, Data?) {
    var result: CFTypeRef?
    let status = SecItemCopyMatching(query as CFDictionary, &result)
    return (status, result as? Data)
  }

  func delete(_ query: [String: Any]) -> OSStatus {
    SecItemDelete(query as CFDictionary)
  }
}
