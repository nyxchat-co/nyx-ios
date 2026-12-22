import Foundation
import Security

/// The items of one Keychain service, each under its account name: where the iOS app keeps what
/// nyx-android keeps in its Keystore and its EncryptedSharedPreferences files.
///
/// Every store of this module takes one, so a test hands it an in-memory one.
public protocol KeychainStoring: Sendable {
  /// The bytes stored under `account`, or nil when there is no such item. The Security framework
  /// hands them over in a buffer of its own, which no wipe of the returned value reaches.
  ///
  /// - Throws: `KeychainError` when the Keychain refuses the read, for instance while the device
  ///   is locked; never nil in place of an item that is there.
  func read(account: String) throws -> Data?

  /// Stores `value` under `account` when nothing is stored there yet: true when it did, false
  /// when an item was already there, which is left as it is. Two writers that race to create the
  /// same item therefore end up with one value, the first.
  ///
  /// - Throws: `KeychainError` when the Keychain refuses the write.
  func add(_ value: Data, account: String) throws -> Bool

  /// Stores `value` under `account`, in place of what was there.
  ///
  /// - Throws: `KeychainError` when the Keychain refuses the write.
  func write(_ value: Data, account: String) throws

  /// Removes the item under `account`; nothing happens when there is none.
  ///
  /// - Throws: `KeychainError` when the Keychain refuses the removal.
  func delete(account: String) throws

  /// Removes every item of the store, whatever its account; nothing happens when there is none.
  ///
  /// - Throws: `KeychainError` when the Keychain refuses the removal.
  func deleteAll() throws
}

/// A Keychain status other than success, or a result of the wrong type. The status is a Security
/// framework code (`errSecInteractionNotAllowed` while the device is locked,
/// `errSecMissingEntitlement` in a process without the access group) and says nothing about the
/// item's contents.
public struct KeychainError: Error, Sendable, Hashable, CustomStringConvertible {
  /// The Security framework status.
  public let status: OSStatus

  public init(status: OSStatus) {
    self.status = status
  }

  public var description: String { "Keychain operation failed with status \(status)" }
}

/// The Keychain access groups of `App/Nyx.entitlements`, by their suffix after the team's
/// `AppIdentifierPrefix`, which is known only at run time.
public enum KeychainAccessGroup {
  /// The app's private group, which the notification service extension does not list: every item
  /// of this module goes here.
  public static let appPrivateSuffix = "com.nyx.nyxchat"

  /// The group shared with the notification service extension, for the push key only.
  public static let sharedSuffix = "com.nyx.nyxchat.shared"

  /// The app's private group for the team prefix `identifierPrefix` (`AppIdentifierPrefix`, which
  /// ends in a dot: `ABCDE12345.`).
  public static func appPrivate(identifierPrefix: String) -> String {
    identifierPrefix + appPrivateSuffix
  }
}

/// `KeychainStoring` over the Keychain: generic password items of the service `service` in the
/// access group `accessGroup`, readable only while the device is unlocked, on this device only
/// (`kSecAttrAccessibleWhenUnlockedThisDeviceOnly`), and never synchronized to iCloud Keychain.
///
/// Every query names the access group, so an item never lands in whichever group the
/// entitlements list first. Items of `ThisDeviceOnly` stay out of backups and off other devices.
public struct KeychainStore: KeychainStoring {
  /// The `kSecAttrService` of every item.
  public let service: String

  /// The `kSecAttrAccessGroup` of every item: the full group, team prefix included.
  public let accessGroup: String

  private let items: any KeychainItemCalls

  /// The items of `service` in `accessGroup`.
  public init(service: String, accessGroup: String) {
    self.init(service: service, accessGroup: accessGroup, items: SecurityFrameworkItemCalls())
  }

  /// The items of `service` in `accessGroup`, through `items`, for tests.
  init(service: String, accessGroup: String, items: any KeychainItemCalls) {
    self.service = service
    self.accessGroup = accessGroup
    self.items = items
  }

  public func read(account: String) throws -> Data? {
    var query = itemQuery(account: account)
    query[kSecReturnData as String] = true
    query[kSecMatchLimit as String] = kSecMatchLimitOne
    let (status, result) = items.copyMatching(query)
    switch status {
    case errSecSuccess:
      guard let data = result as? Data else { throw KeychainError(status: errSecDecode) }
      return data
    case errSecItemNotFound:
      return nil
    default:
      throw KeychainError(status: status)
    }
  }

  public func add(_ value: Data, account: String) throws -> Bool {
    var attributes = itemQuery(account: account)
    attributes[kSecValueData as String] = value
    attributes[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
    let status = items.add(attributes)
    switch status {
    case errSecSuccess:
      return true
    case errSecDuplicateItem:
      return false
    default:
      throw KeychainError(status: status)
    }
  }

  public func write(_ value: Data, account: String) throws {
    if try add(value, account: account) { return }
    let changes: [String: Any] = [
      kSecValueData as String: value,
      kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
    ]
    let status = items.update(itemQuery(account: account), changes)
    switch status {
    case errSecSuccess:
      return
    case errSecItemNotFound:
      // Removed between the add and the update: add it again.
      guard try add(value, account: account) else { throw KeychainError(status: status) }
    default:
      throw KeychainError(status: status)
    }
  }

  public func delete(account: String) throws {
    try remove(matching: itemQuery(account: account))
  }

  public func deleteAll() throws {
    try remove(matching: serviceQuery())
  }

  /// Removes every item `query` matches, which `SecItemDelete` does when the query names no
  /// single item; a query that matches none is no error.
  private func remove(matching query: [String: Any]) throws {
    let status = items.delete(query)
    guard status == errSecSuccess || status == errSecItemNotFound else {
      throw KeychainError(status: status)
    }
  }

  /// What names the item of `account`: its class, service, account and access group, and that it
  /// is not synchronized.
  private func itemQuery(account: String) -> [String: Any] {
    var query = serviceQuery()
    query[kSecAttrAccount as String] = account
    return query
  }

  /// What names every item of the store: its class, service and access group, and that it is not
  /// synchronized.
  private func serviceQuery() -> [String: Any] {
    [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: service,
      kSecAttrAccessGroup as String: accessGroup,
      kSecAttrSynchronizable as String: false,
    ]
  }
}

/// The four Security framework calls `KeychainStore` makes, so a test can see the queries.
protocol KeychainItemCalls: Sendable {
  func add(_ attributes: [String: Any]) -> OSStatus
  func update(_ query: [String: Any], _ changes: [String: Any]) -> OSStatus
  func copyMatching(_ query: [String: Any]) -> (OSStatus, CFTypeRef?)
  func delete(_ query: [String: Any]) -> OSStatus
}

/// `KeychainItemCalls` through `SecItemAdd`, `SecItemUpdate`, `SecItemCopyMatching` and
/// `SecItemDelete`.
struct SecurityFrameworkItemCalls: KeychainItemCalls {
  func add(_ attributes: [String: Any]) -> OSStatus {
    SecItemAdd(attributes as CFDictionary, nil)
  }

  func update(_ query: [String: Any], _ changes: [String: Any]) -> OSStatus {
    SecItemUpdate(query as CFDictionary, changes as CFDictionary)
  }

  func copyMatching(_ query: [String: Any]) -> (OSStatus, CFTypeRef?) {
    var result: CFTypeRef?
    let status = SecItemCopyMatching(query as CFDictionary, &result)
    return (status, result)
  }

  func delete(_ query: [String: Any]) -> OSStatus {
    SecItemDelete(query as CFDictionary)
  }
}
