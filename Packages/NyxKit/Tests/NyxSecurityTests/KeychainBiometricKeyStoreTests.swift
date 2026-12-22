import Foundation
import LocalAuthentication
import NyxFoundation
import NyxTestSupport
import Security
import Testing

@testable import NyxSecurity

/// `KeychainBiometricKeyStore`: the Keychain item that holds the key block behind the device's
/// biometrics, the place of Android's `BiometricKeyWrap` Keystore key. The item's queries and
/// attributes are read from a `RecordingItemCalls`; whether the system enforces the access control
/// (a changed biometric set dropping the item, a read with no passed prompt refused) cannot be
/// tried off a device, and is on the real-device checklist in `docs/parity.md`.
@Suite
struct KeychainBiometricKeyStoreTests {
  private static let group = "ABCDE12345.com.nyx.nyxchat"

  private let calls = RecordingItemCalls()
  private let sink = RecordingLogSink()

  private var store: KeychainBiometricKeyStore {
    KeychainBiometricKeyStore(
      accessGroup: Self.group, backend: .accessControl, items: calls, log: sink.log(.keys))
  }

  // MARK: The item

  @Test("the item's service and account")
  func names() {
    #expect(KeychainBiometricKeyStore.service == "com.nyx.nyxchat.biometric")
    #expect(KeychainBiometricKeyStore.account == "nyx_bio_keys")
    #expect(KeychainBiometricKeyStore.simulatorAccount == "nyx_bio_keys.simulator")
  }

  @Test("every query names the class, service, account and group, and no synchronization")
  func everyQueryNamesTheItem() throws {
    try store.write(Data([1]))
    _ = store.presence()
    _ = store.read(context: LAContext())
    try store.delete()

    let queries = calls.reads + calls.adds + calls.deletes
    #expect(
      queries.count == 5, "the write's own delete, its add, the presence, the read, the delete")
    for query in queries {
      #expect(query[kSecClass as String] as? String == kSecClassGenericPassword as String)
      #expect(query[kSecAttrService as String] as? String == "com.nyx.nyxchat.biometric")
      #expect(query[kSecAttrAccount as String] as? String == "nyx_bio_keys")
      #expect(query[kSecAttrAccessGroup as String] as? String == Self.group)
      #expect(query[kSecAttrSynchronizable as String] as? Bool == false)
    }
  }

  @Test("the item is added behind an access control, with no accessibility of its own")
  func addsWithAnAccessControl() throws {
    let block = Data((0..<64).map { UInt8($0) })

    try store.write(block)

    let attributes = try #require(calls.adds.first)
    #expect(attributes[kSecValueData as String] as? Data == block)
    #expect(attributes[kSecAttrAccessControl as String] != nil)
    // An accessibility and an access control together are refused by the Security framework
    #expect(attributes[kSecAttrAccessible as String] == nil)
  }

  @Test("the access control is this device only, with a passcode and the current biometric set")
  func accessControlFlags() throws {
    // `SecAccessControl` is opaque, so what it is made of is read from the constants it is made
    // with; that the system enforces them is on the real-device checklist
    #expect(
      KeychainBiometricKeyStore.accessibility == kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly)
    #expect(KeychainBiometricKeyStore.accessFlags == .biometryCurrentSet)
    #expect(throws: Never.self) { _ = try KeychainBiometricKeyStore.makeAccessControl() }
  }

  @Test("a write removes the old item first, since an item behind an access control is not updated")
  func writeReplaces() throws {
    try store.write(Data([1]))
    try store.write(Data([2]))

    #expect(calls.deletes.count == 2)
    #expect(calls.adds.count == 2)
    #expect(calls.updates.isEmpty)
    #expect(store.read(context: LAContext()).keysData == Data([2]))
  }

  @Test("a write the Keychain refuses throws its status")
  func writeRefused() {
    calls.refuseAll(with: errSecInteractionNotAllowed)

    #expect(throws: KeychainError(status: errSecInteractionNotAllowed)) {
      try store.write(Data([1]))
    }
  }

  @Test("a delete of no item is quiet, and any other refusal throws")
  func deleteStatuses() {
    #expect(throws: Never.self) { try store.delete() }

    calls.refuseAll(with: errSecInteractionNotAllowed)
    #expect(throws: KeychainError(status: errSecInteractionNotAllowed)) { try store.delete() }
  }

  // MARK: Presence

  @Test("presence is asked with a context that raises no prompt, for the attributes only")
  func presenceQuery() throws {
    try store.write(Data([1]))

    #expect(store.presence() == .present)

    let query = try #require(calls.reads.last)
    #expect(query[kSecReturnAttributes as String] as? Bool == true)
    #expect(query[kSecReturnData as String] == nil)
    #expect(query[kSecMatchLimit as String] as? String == kSecMatchLimitOne as String)
    let context = try #require(query[kSecUseAuthenticationContext as String] as? LAContext)
    #expect(context.interactionNotAllowed)
  }

  @Test(
    "presence reads the Keychain's answer",
    arguments: [
      (errSecSuccess, KeychainBiometricKeyStore.Presence.present),
      (errSecInteractionNotAllowed, .present), (errSecItemNotFound, .absent),
      (errSecNotAvailable, .failed), (errSecAuthFailed, .failed),
    ] as [(OSStatus, KeychainBiometricKeyStore.Presence)])
  func presenceStatuses(status: OSStatus, expected: KeychainBiometricKeyStore.Presence) {
    calls.refuseAll(with: status)

    #expect(store.presence() == expected)
  }

  // MARK: Reading

  @Test(
    "a read is made with the context that passed the prompt, which may raise no prompt of its own")
  func readQuery() throws {
    try store.write(Data([7, 8]))
    let context = LAContext()
    #expect(!context.interactionNotAllowed)

    #expect(store.read(context: context).keysData == Data([7, 8]))

    let query = try #require(calls.reads.last)
    #expect(query[kSecReturnData as String] as? Bool == true)
    #expect(query[kSecMatchLimit as String] as? String == kSecMatchLimitOne as String)
    #expect(query[kSecUseAuthenticationContext as String] as? LAContext === context)
    #expect(context.interactionNotAllowed)
  }

  @Test("a read hands out a copy of its own, so the zeroing of it leaves the item as it was")
  func readLeavesTheItem() throws {
    let block = Data((0..<64).map { UInt8($0 + 1) })
    try store.write(block)

    let first = store.read(context: LAContext())
    let second = store.read(context: LAContext())

    #expect(first.keysData == block)
    #expect(second.keysData == block, "the first read zeroed the item the Keychain holds")
  }

  @Test("a read of a dropped item, or one the system refuses the biometric for, is an invalidation")
  func readInvalidated() {
    #expect(store.read(context: LAContext()).isInvalidated)

    calls.refuseAll(with: errSecAuthFailed)
    #expect(store.read(context: LAContext()).isInvalidated)
  }

  @Test("any other failure of a read is a failure with its status, never an invalidation")
  func readFailed() {
    calls.refuseAll(with: errSecInteractionNotAllowed)

    guard case .failed(let status) = store.read(context: LAContext()) else {
      Issue.record("expected a failure")
      return
    }
    #expect(status == errSecInteractionNotAllowed)
  }

  @Test("an answer that is no data is a decode failure")
  func readNotData() {
    calls.answerReadsWith("text" as CFString)

    guard case .failed(let status) = store.read(context: LAContext()) else {
      Issue.record("expected a failure")
      return
    }
    #expect(status == errSecDecode)
  }

  #if targetEnvironment(simulator)
    // MARK: Simulator

    @Test("a simulator keeps the block in a plain item of its own account, and logs it")
    func simulatorVariant() throws {
      let store = KeychainBiometricKeyStore(
        accessGroup: Self.group, backend: .simulatorSoftware, items: calls, log: sink.log(.keys))

      try store.write(Data([1, 2, 3]))

      let attributes = try #require(calls.adds.first)
      #expect(attributes[kSecAttrAccount as String] as? String == "nyx_bio_keys.simulator")
      #expect(attributes[kSecAttrAccessControl as String] == nil)
      #expect(
        attributes[kSecAttrAccessible as String] as? String
          == kSecAttrAccessibleWhenUnlockedThisDeviceOnly as String)
      #expect(
        sink.entries.map(\.message)
          == ["Biometric key block kept in a plain Keychain item: simulator"])
      #expect(store.read(context: LAContext()).keysData == Data([1, 2, 3]))
    }

    @Test("a simulator build picks the plain item by itself")
    func simulatorIsAutomatic() {
      #expect(KeychainBiometricKeyStore.automaticBackend == .simulatorSoftware)
    }
  #endif
}

extension KeychainBiometricKeyStore.ReadResult {
  /// The key block of a read that found it.
  fileprivate var keysData: Data? {
    if case .keys(let block) = self { block.withUnsafeBytes { Data($0) } } else { nil }
  }

  fileprivate var isInvalidated: Bool {
    if case .invalidated = self { true } else { false }
  }
}
