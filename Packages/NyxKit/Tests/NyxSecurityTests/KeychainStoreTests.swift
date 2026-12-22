import Foundation
import Security
import Testing

@testable import NyxSecurity

/// `KeychainStore`: what it asks the Security framework for, seen through a recording stand-in
/// for `SecItemAdd`, `SecItemUpdate`, `SecItemCopyMatching` and `SecItemDelete`, and a round trip
/// through the real Keychain where the test process may use one.
///
/// The package's tests run in the simulator's `xctest` tool, which has no Keychain entitlement:
/// every Keychain call there fails with `errSecMissingEntitlement`. `KeychainRoundTripTests` runs
/// only in a process with Keychain access and is skipped otherwise.
struct KeychainStoreTests {
  private static let service = "com.nyx.nyxchat.tests"
  private static let group = "ABCDE12345.com.nyx.nyxchat"

  private let calls = RecordingItemCalls()

  private var store: KeychainStore {
    KeychainStore(service: Self.service, accessGroup: Self.group, items: calls)
  }

  @Test("adds a generic password of its service and group, unlocked and this device only, unsynced")
  func addAttributes() throws {
    #expect(try store.add(Data([1, 2]), account: "item"))

    let attributes = try #require(calls.adds.first)
    #expect(attributes[kSecClass as String] as? String == kSecClassGenericPassword as String)
    #expect(attributes[kSecAttrService as String] as? String == Self.service)
    #expect(attributes[kSecAttrAccount as String] as? String == "item")
    #expect(attributes[kSecAttrAccessGroup as String] as? String == Self.group)
    #expect(attributes[kSecAttrSynchronizable as String] as? Bool == false)
    #expect(
      attributes[kSecAttrAccessible as String] as? String
        == kSecAttrAccessibleWhenUnlockedThisDeviceOnly as String)
    #expect(attributes[kSecValueData as String] as? Data == Data([1, 2]))
  }

  @Test("names the class, service, account, group and no synchronization in every query")
  func everyQueryNamesTheItem() throws {
    _ = try store.read(account: "item")
    try store.write(Data([1]), account: "item")
    try store.write(Data([2]), account: "item")
    try store.delete(account: "item")

    let queries = calls.reads + calls.adds + calls.updates.map(\.query) + calls.deletes
    #expect(queries.count == 5)
    for query in queries {
      #expect(query[kSecClass as String] as? String == kSecClassGenericPassword as String)
      #expect(query[kSecAttrService as String] as? String == Self.service)
      #expect(query[kSecAttrAccount as String] as? String == "item")
      #expect(query[kSecAttrAccessGroup as String] as? String == Self.group)
      #expect(query[kSecAttrSynchronizable as String] as? Bool == false)
    }
  }

  @Test("reads one item's data, and nil when there is none")
  func read() throws {
    #expect(try store.read(account: "item") == nil)
    _ = try store.add(Data([3, 4]), account: "item")

    #expect(try store.read(account: "item") == Data([3, 4]))
    let query = try #require(calls.reads.last)
    #expect(query[kSecReturnData as String] as? Bool == true)
    #expect(query[kSecMatchLimit as String] as? String == kSecMatchLimitOne as String)
  }

  @Test("add leaves an existing item as it is and answers false")
  func addKeepsExisting() throws {
    _ = try store.add(Data([1]), account: "item")

    #expect(try !store.add(Data([2]), account: "item"))
    #expect(try store.read(account: "item") == Data([1]))
  }

  @Test("write replaces an existing item, keeping it unlocked only and on this device only")
  func writeReplaces() throws {
    try store.write(Data([1]), account: "item")
    try store.write(Data([2]), account: "item")

    #expect(try store.read(account: "item") == Data([2]))
    let changes = try #require(calls.updates.first?.changes)
    #expect(changes[kSecValueData as String] as? Data == Data([2]))
    #expect(
      changes[kSecAttrAccessible as String] as? String
        == kSecAttrAccessibleWhenUnlockedThisDeviceOnly as String)
  }

  @Test("deleting an item that is not there is no error")
  func deleteMissing() throws {
    try store.delete(account: "item")
    _ = try store.add(Data([1]), account: "item")
    try store.delete(account: "item")

    #expect(try store.read(account: "item") == nil)
  }

  @Test("deleting all removes every item of the service and group, naming no account")
  func deleteAll() throws {
    _ = try store.add(Data([1]), account: "one")
    _ = try store.add(Data([2]), account: "two")

    try store.deleteAll()
    try store.deleteAll()

    #expect(try store.read(account: "one") == nil)
    #expect(try store.read(account: "two") == nil)
    #expect(calls.deletes.count == 2)
    let query = try #require(calls.deletes.first)
    #expect(query[kSecClass as String] as? String == kSecClassGenericPassword as String)
    #expect(query[kSecAttrService as String] as? String == Self.service)
    #expect(query[kSecAttrAccessGroup as String] as? String == Self.group)
    #expect(query[kSecAttrSynchronizable as String] as? Bool == false)
    #expect(query[kSecAttrAccount as String] == nil)
  }

  @Test(
    "throws the Keychain's status when it refuses",
    arguments: [errSecInteractionNotAllowed, errSecMissingEntitlement, errSecNotAvailable])
  func refusals(status: OSStatus) {
    calls.refuseAll(with: status)

    #expect(throws: KeychainError(status: status)) { try store.read(account: "item") }
    #expect(throws: KeychainError(status: status)) { try store.add(Data(), account: "item") }
    #expect(throws: KeychainError(status: status)) { try store.write(Data(), account: "item") }
    #expect(throws: KeychainError(status: status)) { try store.delete(account: "item") }
    #expect(throws: KeychainError(status: status)) { try store.deleteAll() }
  }

  @Test("a result that is not data is an error, not an empty item")
  func nonDataResult() {
    calls.answerReadsWith("not data" as CFString)

    #expect(throws: KeychainError(status: errSecDecode)) { try store.read(account: "item") }
  }

  @Test("describes an error by its status only")
  func errorDescription() {
    #expect(
      KeychainError(status: errSecInteractionNotAllowed).description
        == "Keychain operation failed with status -25308")
  }
}

/// The access group the test process adds Keychain items to, or nil when it has no Keychain
/// access.
enum TestProcessKeychain {
  static let defaultAccessGroup: String? = {
    let probe: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: "com.nyx.nyxchat.tests.probe",
      kSecAttrAccount as String: "probe",
    ]
    SecItemDelete(probe as CFDictionary)
    var add = probe
    add[kSecValueData as String] = Data([0])
    add[kSecReturnAttributes as String] = true
    var result: CFTypeRef?
    guard SecItemAdd(add as CFDictionary, &result) == errSecSuccess else { return nil }
    SecItemDelete(probe as CFDictionary)
    return (result as? [String: Any])?[kSecAttrAccessGroup as String] as? String
  }()
}

/// A round trip through the real Keychain, in the default access group of the test process, with
/// the store's own attributes read back. Every item is removed again.
@Suite(.enabled(if: TestProcessKeychain.defaultAccessGroup != nil))
struct KeychainRoundTripTests {
  private let service = "com.nyx.nyxchat.tests.\(UUID().uuidString)"

  @Test("writes, reads, replaces and deletes an item, unlocked and this device only, unsynced")
  func roundTrip() throws {
    let group = try #require(TestProcessKeychain.defaultAccessGroup)
    let store = KeychainStore(service: service, accessGroup: group)
    defer { try? store.delete(account: "item") }

    #expect(try store.add(Data([1, 2, 3]), account: "item"))
    #expect(try store.read(account: "item") == Data([1, 2, 3]))
    try store.write(Data([4]), account: "item")
    #expect(try store.read(account: "item") == Data([4]))

    let attributes = try #require(storedAttributes(group: group))
    #expect(
      attributes[kSecAttrAccessible as String] as? String
        == kSecAttrAccessibleWhenUnlockedThisDeviceOnly as String)
    #expect(attributes[kSecAttrAccessGroup as String] as? String == group)
    #expect((attributes[kSecAttrSynchronizable as String] as? Bool ?? false) == false)

    try store.delete(account: "item")
    #expect(try store.read(account: "item") == nil)
  }

  @Test("deleting all removes every item of the service, and none of another service")
  func deleteAllRoundTrip() throws {
    let group = try #require(TestProcessKeychain.defaultAccessGroup)
    let store = KeychainStore(service: service, accessGroup: group)
    let other = KeychainStore(service: service + ".other", accessGroup: group)
    defer {
      try? store.deleteAll()
      try? other.deleteAll()
    }
    try store.write(Data([1]), account: "one")
    try store.write(Data([2]), account: "two")
    try other.write(Data([3]), account: "one")

    try store.deleteAll()

    #expect(try store.read(account: "one") == nil)
    #expect(try store.read(account: "two") == nil)
    #expect(try other.read(account: "one") == Data([3]))
  }

  @Test("a store of another access group does not see the item")
  func otherGroup() throws {
    let group = try #require(TestProcessKeychain.defaultAccessGroup)
    let store = KeychainStore(service: service, accessGroup: group)
    defer { try? store.delete(account: "item") }
    try store.write(Data([1]), account: "item")

    let other = KeychainStore(service: service, accessGroup: group + ".other")

    // A group the process does not list is refused or holds nothing; either way no item.
    let seen = (try? other.read(account: "item")) ?? nil
    #expect(seen == nil)
  }

  private func storedAttributes(group: String) -> [String: Any]? {
    let query: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: service,
      kSecAttrAccount as String: "item",
      kSecAttrAccessGroup as String: group,
      kSecReturnAttributes as String: true,
    ]
    var result: CFTypeRef?
    guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess else { return nil }
    return result as? [String: Any]
  }
}

/// `KeychainItemCalls` over a dictionary of items by account, which records every query.
final class RecordingItemCalls: KeychainItemCalls, @unchecked Sendable {
  private let lock = NSLock()
  // Guarded by `lock`.
  private var items: [String: Data] = [:]
  private var refusal: OSStatus?
  private var readAnswer: CFTypeRef?
  private var recordedAdds: [[String: Any]] = []
  private var recordedUpdates: [(query: [String: Any], changes: [String: Any])] = []
  private var recordedReads: [[String: Any]] = []
  private var recordedDeletes: [[String: Any]] = []

  var adds: [[String: Any]] { lock.withLock { recordedAdds } }
  var updates: [(query: [String: Any], changes: [String: Any])] {
    lock.withLock { recordedUpdates }
  }
  var reads: [[String: Any]] { lock.withLock { recordedReads } }
  var deletes: [[String: Any]] { lock.withLock { recordedDeletes } }

  /// Makes every later call answer `status`.
  func refuseAll(with status: OSStatus) {
    lock.withLock { refusal = status }
  }

  /// Makes every later read succeed with `value`.
  func answerReadsWith(_ value: CFTypeRef) {
    lock.withLock { readAnswer = value }
  }

  /// The Keychain copies the data it is handed; `SecretBytes.withUnsafeData` hands out a `Data`
  /// over the secret's own buffer, which a later wipe zeroes under whoever kept it.
  private static func copied(_ attributes: [String: Any]) -> [String: Any] {
    var attributes = attributes
    if let data = attributes[kSecValueData as String] as? Data {
      attributes[kSecValueData as String] = Data([UInt8](data))
    }
    return attributes
  }

  func add(_ attributes: [String: Any]) -> OSStatus {
    let attributes = Self.copied(attributes)
    return lock.withLock {
      recordedAdds.append(attributes)
      if let refusal { return refusal }
      let account = Self.account(attributes)
      guard items[account] == nil else { return errSecDuplicateItem }
      items[account] = attributes[kSecValueData as String] as? Data
      return errSecSuccess
    }
  }

  func update(_ query: [String: Any], _ changes: [String: Any]) -> OSStatus {
    let changes = Self.copied(changes)
    return lock.withLock {
      recordedUpdates.append((query, changes))
      if let refusal { return refusal }
      let account = Self.account(query)
      guard items[account] != nil else { return errSecItemNotFound }
      items[account] = changes[kSecValueData as String] as? Data
      return errSecSuccess
    }
  }

  func copyMatching(_ query: [String: Any]) -> (OSStatus, CFTypeRef?) {
    lock.withLock {
      recordedReads.append(query)
      if let refusal { return (refusal, nil) }
      if let readAnswer { return (errSecSuccess, readAnswer) }
      guard let data = items[Self.account(query)] else { return (errSecItemNotFound, nil) }
      // As the Keychain: a copy for this read alone, so a reader that zeroes it leaves the item
      return (errSecSuccess, CFDataCreate(nil, [UInt8](data), data.count))
    }
  }

  /// Removes the item the query names, or every item when it names no account.
  func delete(_ query: [String: Any]) -> OSStatus {
    lock.withLock {
      recordedDeletes.append(query)
      if let refusal { return refusal }
      guard query[kSecAttrAccount as String] != nil else {
        defer { items.removeAll() }
        return items.isEmpty ? errSecItemNotFound : errSecSuccess
      }
      return items.removeValue(forKey: Self.account(query)) == nil
        ? errSecItemNotFound : errSecSuccess
    }
  }

  private static func account(_ query: [String: Any]) -> String {
    query[kSecAttrAccount as String] as? String ?? ""
  }
}
