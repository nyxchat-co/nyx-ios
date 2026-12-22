import CryptoKit
import Foundation
import NyxLogicTestSupport
import Security
import Testing
import os

@testable import NyxPushCore

/// Pins `PushKeyKeychain`, the iOS side of nyx-android's `AndroidPushKeystore`: a Keychain that
/// cannot be read opens nothing rather than throwing (the port of `AndroidPushKeystoreTest`), and
/// every item it writes is a device push key of the shared access group, readable after the first
/// unlock, on this device only, never synchronized (plan R6).
///
/// The package tests run on the simulator in a process with no Keychain entitlement, so the
/// Security calls answer `errSecMissingEntitlement` there, as a Keychain the extension cannot read
/// would; the first test needs that answer and runs on iOS only. The queries themselves are pinned
/// through `RecordingKeychainCalls`, on the host too.
struct PushKeyKeychainTests {
  private static let group = "ABCDE12345.com.nyx.nyxchat.shared"

  // MARK: - The port of AndroidPushKeystoreTest

  @Test(
    "should open nothing when the Keychain cannot be read",
    .enabled(if: runsOnIOS, "only iOS answers a missing entitlement for an access group"))
  func unreadableKeychain() throws {
    // Given - the precondition: without it this test proves nothing
    let probe: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: PushKeyKeychain.service,
      kSecAttrAccessGroup as String: Self.group,
      kSecReturnData as String: true,
    ]
    #expect(SecItemCopyMatching(probe as CFDictionary, nil) == errSecMissingEntitlement)
    let keychain = PushKeyKeychain(accessGroup: Self.group)
    let keys = DevicePushKeys(store: keychain)
    let sealed = WakePayload.Sealed(nonce: Data(count: 12), ciphertext: Data(count: 34))

    // When - both slots, twice
    let opened = [DevicePushKeySlot.a, .b, .a].map { keys.open(current: $0, sealed: sealed) }

    // Then
    #expect(opened.allSatisfy { $0 == nil })
    #expect(throws: PushKeyKeychainError.status(errSecMissingEntitlement)) {
      try keychain.key(at: .a)
    }
  }

  // MARK: - The items

  @Test("should name each item by class, service, alias and access group, never a synced one")
  func queries() throws {
    let calls = RecordingKeychainCalls()
    let keychain = PushKeyKeychain(accessGroup: Self.group, calls: calls)

    try keychain.importKey(SymmetricKey(size: .bits256), at: .a)
    _ = try keychain.key(at: .b)
    try keychain.deleteKey(at: .b)

    #expect(calls.records.map(\.call) == ["delete", "add", "copy", "delete"])
    for record in calls.records {
      #expect(record.attributes[kSecClass as String] == kSecClassGenericPassword as String)
      #expect(record.attributes[kSecAttrService as String] == "com.nyx.nyxchat.push")
      #expect(record.attributes[kSecAttrAccessGroup as String] == Self.group)
      #expect(record.attributes[kSecAttrSynchronizable as String] == "false")
    }
    #expect(
      calls.records.map { $0.attributes[kSecAttrAccount as String] } == [
        "nyx_device_push_key_a", "nyx_device_push_key_a", "nyx_device_push_key_b",
        "nyx_device_push_key_b",
      ])
  }

  @Test("should store a key readable after the first unlock, on this device only, replacing it")
  func importReplaces() throws {
    let calls = RecordingKeychainCalls()
    let keychain = PushKeyKeychain(accessGroup: Self.group, calls: calls)
    let first = SymmetricKey(size: .bits256)
    let second = SymmetricKey(size: .bits256)

    try keychain.importKey(first, at: .b)
    try keychain.importKey(second, at: .b)

    let add = try #require(calls.records.last { $0.call == "add" })
    #expect(
      add.attributes[kSecAttrAccessible as String]
        == kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String)
    #expect(calls.storedBytes(.b) == second.withUnsafeBytes { Array($0) })
    #expect(try keychain.key(at: .b)?.withUnsafeBytes { Array($0) } == calls.storedBytes(.b))
  }

  @Test("should read nil for an item that is not there, and throw on any other status")
  func reads() throws {
    let calls = RecordingKeychainCalls()
    let keychain = PushKeyKeychain(accessGroup: Self.group, calls: calls)

    #expect(try keychain.key(at: .a) == nil)

    calls.answerEveryCall(errSecInteractionNotAllowed)
    #expect(throws: PushKeyKeychainError.status(errSecInteractionNotAllowed)) {
      try keychain.key(at: .a)
    }
  }

  @Test("should delete an item that is not there without complaint, and throw on other statuses")
  func deletes() throws {
    let calls = RecordingKeychainCalls()
    let keychain = PushKeyKeychain(accessGroup: Self.group, calls: calls)

    try keychain.deleteKey(at: .a)

    calls.answerEveryCall(errSecInteractionNotAllowed)
    #expect(throws: PushKeyKeychainError.status(errSecInteractionNotAllowed)) {
      try keychain.deleteKey(at: .a)
    }
  }

  @Test("should refuse a key that is not 32 bytes")
  func refusesOtherSizes() {
    let calls = RecordingKeychainCalls()
    let keychain = PushKeyKeychain(accessGroup: Self.group, calls: calls)

    #expect(throws: PushKeyKeychainError.wrongKeySize) {
      try keychain.importKey(SymmetricKey(size: .bits128), at: .a)
    }
    #expect(calls.records.isEmpty)
  }

  @Test("should keep the status alone in its text")
  func errorText() {
    #expect(String(describing: PushKeyKeychainError.status(-34_018)) == "Keychain status -34018")
  }

  // MARK: - The access group

  @Test(
    "should take only the shared group behind an expanded team prefix",
    arguments: [
      ("ABCDE12345.com.nyx.nyxchat.shared", true),
      ("$(AppIdentifierPrefix)com.nyx.nyxchat.shared", false),
      ("com.nyx.nyxchat.shared", false),
      (".com.nyx.nyxchat.shared", false),
      ("ABCDE12345.com.nyx.nyxchat", false),
      ("group.com.nyx.nyxchat", false),
      ("ABCDE12345.com.nyx.nyxchat.shared.other", false),
    ]
  )
  func sharedGroup(group: String, shared: Bool) {
    #expect(PushKeyKeychain.isSharedAccessGroup(group) == shared)
  }

  @Test("should read the shared group from an Info.plist, and nothing from one without it")
  func infoPlist() throws {
    let folder = TemporaryFolder()
    let named = try bundle(
      in: folder, named: "Named",
      info: [
        "CFBundleIdentifier": "com.nyx.test.named",
        PushKeyKeychain.accessGroupInfoKey: Self.group,
      ])
    let unexpanded = try bundle(
      in: folder, named: "Unexpanded",
      info: [
        "CFBundleIdentifier": "com.nyx.test.unexpanded",
        PushKeyKeychain.accessGroupInfoKey: "$(AppIdentifierPrefix)com.nyx.nyxchat.shared",
      ])
    let missing = try bundle(
      in: folder, named: "Missing",
      info: [
        "CFBundleIdentifier": "com.nyx.test.missing"
      ])

    #expect(PushKeyKeychain(bundle: named)?.accessGroup == Self.group)
    #expect(PushKeyKeychain(bundle: unexpanded) == nil)
    #expect(PushKeyKeychain(bundle: missing) == nil)
  }

  @Test("should name in the extension's Info.plist the one Keychain group its entitlements list")
  func extensionInfoPlist() throws {
    let info = try propertyList("NotificationService/Info.plist")
    let entitlements = try propertyList("NotificationService/NotificationService.entitlements")

    let named = try #require(info[PushKeyKeychain.accessGroupInfoKey] as? String)
    #expect(named == "$(AppIdentifierPrefix)" + PushKeyKeychain.sharedGroupSuffix)
    #expect(entitlements["keychain-access-groups"] as? [String] == [named])
  }

  /// A bundle under `folder` whose Info.plist is `info`.
  private func bundle(in folder: TemporaryFolder, named name: String, info: [String: String])
    throws -> Bundle
  {
    let url = folder.url.appending(path: "\(name).bundle", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    let data = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
    try data.write(to: url.appending(path: "Info.plist"))
    return try #require(Bundle(url: url))
  }
}

/// `KeychainCalls` over a Keychain held in memory, which records every query: the generic
/// password items of one access group, keyed by service and account, with the statuses Security
/// answers (`errSecDuplicateItem`, `errSecItemNotFound`).
final class RecordingKeychainCalls: KeychainCalls, Sendable {
  /// One call: which, and its attributes as text (`true`/`false` for a Boolean, the length of
  /// data).
  struct Record: Sendable {
    var call: String
    var attributes: [String: String]
  }

  private struct State: Sendable {
    var records: [Record] = []
    var items: [String: [UInt8]] = [:]
    var status: OSStatus?
  }

  private let state = OSAllocatedUnfairLock(initialState: State())

  var records: [Record] { state.withLock { $0.records } }

  /// The bytes stored for `slot`.
  func storedBytes(_ slot: DevicePushKeySlot) -> [UInt8]? {
    state.withLock { $0.items[slot.alias] }
  }

  /// Makes every later call answer `status`.
  func answerEveryCall(_ status: OSStatus) {
    state.withLock { $0.status = status }
  }

  func add(_ attributes: [String: Any]) -> OSStatus {
    let record = Record(call: "add", attributes: Self.text(attributes))
    // A copy: the caller zeroes its buffer once the call returns.
    let bytes = (attributes[kSecValueData as String] as? Data).map { Array($0) }
    return state.withLock {
      $0.records.append(record)
      if let status = $0.status { return status }
      let account = record.attributes[kSecAttrAccount as String] ?? ""
      guard $0.items[account] == nil else { return errSecDuplicateItem }
      $0.items[account] = bytes
      return errSecSuccess
    }
  }

  func copyMatching(_ query: [String: Any]) -> (OSStatus, Data?) {
    let record = Record(call: "copy", attributes: Self.text(query))
    return state.withLock {
      $0.records.append(record)
      if let status = $0.status { return (status, nil) }
      guard let bytes = $0.items[record.attributes[kSecAttrAccount as String] ?? ""] else {
        return (errSecItemNotFound, nil)
      }
      return (errSecSuccess, Data(bytes))
    }
  }

  func delete(_ query: [String: Any]) -> OSStatus {
    let record = Record(call: "delete", attributes: Self.text(query))
    return state.withLock {
      $0.records.append(record)
      if let status = $0.status { return status }
      let account = record.attributes[kSecAttrAccount as String] ?? ""
      return $0.items.removeValue(forKey: account) == nil ? errSecItemNotFound : errSecSuccess
    }
  }

  private static func text(_ attributes: [String: Any]) -> [String: String] {
    attributes.mapValues { value in
      switch value {
      case let data as Data: "\(data.count) bytes"
      case let flag as Bool: flag ? "true" : "false"
      case let text as String: text
      default: "\(type(of: value))"
      }
    }
  }
}
