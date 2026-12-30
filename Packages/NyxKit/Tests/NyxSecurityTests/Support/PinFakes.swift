import CryptoKit
import Foundation
import LocalAuthentication
import NyxFoundation
import Testing
import os

@testable import NyxSecurity

/// `PinMacKey` over a key held in memory, for the tests: the port of nyx-android's test
/// `JcaPinMacKey`. It keeps the Keychain key's shape: the key is made on the first
/// `macCreatingKey(_:)` and never leaves this object.
///
/// `loseKey()` drops the key, as a Keychain that lost the item would; `keychainFails` makes every
/// call throw, as a Keychain that refuses does. `inputs` holds every buffer a call was handed, by
/// reference, so a test can check the caller zeroed it afterwards.
final class InMemoryPinMacKey: PinMacKey, @unchecked Sendable {
  private struct State {
    var key: [UInt8]?
    var keysGenerated = 0
    var destroyed = 0
    var keychainFails = false
    var destroyFails = false
    var inputs: [SecretBytes] = []
  }

  // Guarded by its own lock; `SecretBytes` are only read after the calls that made them.
  private let state = OSAllocatedUnfairLock(uncheckedState: State())

  /// Every buffer handed to either call, in order, by reference.
  var inputs: [SecretBytes] { state.withLockUnchecked { $0.inputs } }

  /// Forgets the recorded inputs.
  func clearInputs() {
    state.withLockUnchecked { $0.inputs.removeAll() }
  }

  /// How many times `destroyKey()` ran.
  var destroyed: Int { state.withLockUnchecked { $0.destroyed } }

  /// When true, `destroyKey()` throws a `KeychainError` after it dropped the key.
  var destroyFails: Bool {
    get { state.withLockUnchecked { $0.destroyFails } }
    set { state.withLockUnchecked { $0.destroyFails = newValue } }
  }

  /// How many times a key was generated.
  var keysGenerated: Int { state.withLockUnchecked { $0.keysGenerated } }

  /// When true, every call throws a `KeychainError`.
  var keychainFails: Bool {
    get { state.withLockUnchecked { $0.keychainFails } }
    set { state.withLockUnchecked { $0.keychainFails = newValue } }
  }

  /// Drops the key, as after the Keychain lost it.
  func loseKey() {
    state.withLockUnchecked { $0.key = nil }
  }

  var hasKey: Bool { state.withLockUnchecked { $0.key != nil } }

  func macCreatingKey(_ data: SecretBytes) throws -> SecretBytes {
    let key: [UInt8] = try state.withLockUnchecked { state in
      state.inputs.append(data)
      if state.keychainFails { throw KeychainError(status: errSecInteractionNotAllowed) }
      if let key = state.key { return key }
      let key = (0..<32).map { _ in UInt8.random(in: .min ... .max) }
      state.key = key
      state.keysGenerated += 1
      return key
    }
    return Self.mac(key, data)
  }

  func destroyKey() throws {
    let fails = state.withLockUnchecked { state in
      state.key = nil
      state.destroyed += 1
      return state.destroyFails
    }
    if fails { throw KeychainError(status: errSecInteractionNotAllowed) }
  }

  func macWithExistingKey(_ data: SecretBytes) throws -> SecretBytes? {
    let key: [UInt8]? = try state.withLockUnchecked { state in
      state.inputs.append(data)
      if state.keychainFails { throw KeychainError(status: errSecInteractionNotAllowed) }
      return state.key
    }
    return key.map { Self.mac($0, data) }
  }

  /// HMAC-SHA256 of `data` under the current key, computed with CryptoKit, apart from the
  /// CommonCrypto HMAC `KeychainPinMacKey` runs; nil when there is no key.
  func expectedMac(_ data: [UInt8]) -> [UInt8]? {
    guard let key = state.withLockUnchecked({ $0.key }) else { return nil }
    return Array(HMAC<SHA256>.authenticationCode(for: data, using: SymmetricKey(data: key)))
  }

  private static func mac(_ key: [UInt8], _ data: SecretBytes) -> SecretBytes {
    data.withUnsafeBytes { bytes in
      SecretBytes(
        copying: HMAC<SHA256>.authenticationCode(for: bytes, using: SymmetricKey(data: key)))
    }
  }
}

/// A `KeyWrapping` in `TransparentKeyWrapper`'s format that keeps, by reference, every secret it
/// was handed to wrap and every secret it unwrapped, so a test can check the caller zeroed each
/// one afterwards. Holding the reference keeps the buffer from being freed, and so from the
/// zeroing `SecretBytes` does when it is released. `wrapFails` makes `wrap(_:)` throw, after it
/// recorded the secret.
final class RecordingKeyWrapper: KeyWrapping, @unchecked Sendable {
  private struct State {
    var wrapped: [SecretBytes] = []
    var unwrapped: [SecretBytes] = []
    var wrapFails = false
  }

  /// The wrapper of the format, for a test to wrap and unwrap with, unrecorded.
  let format = TransparentKeyWrapper()

  // Guarded by its own lock; `SecretBytes` are only read after the calls that made them.
  private let state = OSAllocatedUnfairLock(uncheckedState: State())

  /// Every secret handed to `wrap(_:)`, in order, by reference.
  var wrapped: [SecretBytes] { state.withLockUnchecked { $0.wrapped } }

  /// Every secret `unwrap(_:)` returned, in order, by reference.
  var unwrapped: [SecretBytes] { state.withLockUnchecked { $0.unwrapped } }

  /// When true, `wrap(_:)` throws `KeyWrapError.secureEnclaveUnavailable`.
  var wrapFails: Bool {
    get { state.withLockUnchecked { $0.wrapFails } }
    set { state.withLockUnchecked { $0.wrapFails = newValue } }
  }

  func prepareKey() throws {
    try format.prepareKey()
  }

  func hasKey() throws -> Bool {
    try format.hasKey()
  }

  func wrap(_ secret: SecretBytes) throws -> Data {
    let fails = state.withLockUnchecked { state in
      state.wrapped.append(secret)
      return state.wrapFails
    }
    if fails { throw KeyWrapError.secureEnclaveUnavailable }
    return try format.wrap(secret)
  }

  func unwrap(_ wrapped: Data) throws -> SecretBytes {
    let secret = try format.unwrap(wrapped)
    state.withLockUnchecked { $0.unwrapped.append(secret) }
    return secret
  }

  func deleteKey() throws {
    try format.deleteKey()
  }
}

/// A `JailbreakProbing` that describes a device by its answers, and records the threads it was
/// asked on.
final class FakeJailbreakProbe: JailbreakProbing {
  private struct State {
    var files: Set<String> = []
    var writableDirectories: Set<String> = []
    var images: [String] = ["/usr/lib/libSystem.B.dylib"]
    var schemes: Set<String> = []
    var calls = 0
    var askedOnMainThread = false
  }

  private let state = OSAllocatedUnfairLock(initialState: State())

  init(
    files: Set<String> = [],
    writableDirectories: Set<String> = [],
    images: [String]? = nil,
    schemes: Set<String> = []
  ) {
    state.withLock { state in
      state.files = files
      state.writableDirectories = writableDirectories
      if let images { state.images = images }
      state.schemes = schemes
    }
  }

  /// What is on the file system from now on.
  func setFiles(_ files: Set<String>) {
    state.withLock { $0.files = files }
  }

  /// How many file checks ran, a count of the detection runs times the paths each checks.
  var calls: Int { state.withLock { $0.calls } }

  /// Whether any synchronous probe ran on the main thread.
  var askedOnMainThread: Bool { state.withLock { $0.askedOnMainThread } }

  func fileExists(atPath path: String) -> Bool {
    let onMain = Thread.isMainThread
    return state.withLock { state in
      state.calls += 1
      state.askedOnMainThread = state.askedOnMainThread || onMain
      return state.files.contains(path)
    }
  }

  func canCreateFile(inDirectory path: String) -> Bool {
    state.withLock { $0.writableDirectories.contains(path) }
  }

  func loadedImagePaths() -> [String] {
    state.withLock { $0.images }
  }

  func canOpenURL(_ url: URL) async -> Bool {
    state.withLock { $0.schemes.contains(url.scheme ?? "") }
  }
}

/// An `AppIntegrityProbing` that describes a build by its answers: by default a release build of
/// the App Store app on a device, which passes every check.
struct FakeAppIntegrityProbe: AppIntegrityProbing {
  var bundleIdentifier: String? = "com.nyx.nyxchat"
  var profile: Data?
  var receiptName: String? = "receipt"
  var images: [String] = ["/usr/lib/libSystem.B.dylib"]
  var isSimulator = false
  var debuggerAttached = false

  func provisioningProfile() -> Data? { profile }

  func storeReceiptName() -> String? { receiptName }

  func loadedImagePaths() -> [String] { images }

  func isDebuggerAttached() -> Bool { debuggerAttached }

  /// A provisioning profile as Apple signs it: a property list inside a signed message, here
  /// between bytes that stand for the message's DER header and its signature.
  static func profile(getTaskAllow: Bool?) -> Data {
    let entitlement = getTaskAllow.map { "<key>get-task-allow</key><\($0)/>" } ?? ""
    let plist = """
      <?xml version="1.0" encoding="UTF-8"?>
      <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" \
      "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
      <plist version="1.0"><dict>
      <key>Name</key><string>Nyx Development</string>
      <key>Entitlements</key><dict>
      <key>application-identifier</key><string>TEAM123456.com.nyx.nyxchat</string>\(entitlement)
      </dict>
      </dict></plist>
      """
    return Data([0x30, 0x82, 0x0F, 0x3C, 0x06, 0x09]) + Data(plist.utf8)
      + Data([0xA0, 0x82, 0x0B, 0x00])
  }
}

/// A `BiometricPolicyEvaluating` that answers what it is told and counts the calls.
final class FakeBiometricPolicy: BiometricPolicyEvaluating {
  private struct State {
    var error: LAError.Code?
    var biometryType: LABiometryType = .faceID
    var calls = 0
  }

  private let state = OSAllocatedUnfairLock(uncheckedState: State())

  init(error: LAError.Code? = nil, biometryType: LABiometryType = .faceID) {
    state.withLockUnchecked { state in
      state.error = error
      state.biometryType = biometryType
    }
  }

  /// How many times the policy was evaluated.
  var calls: Int { state.withLockUnchecked { $0.calls } }

  func evaluateBiometricPolicy() -> (error: LAError.Code?, biometryType: LABiometryType) {
    state.withLockUnchecked { state in
      state.calls += 1
      return (state.error, state.biometryType)
    }
  }
}

/// A `PinMacKey` that passes every call to `delegate`, except the next call of the kind given to
/// `holdNext(_:)`, which it blocks, once, until `release()`: the port of the `GatedPinMacKey` of
/// nyx-android's `SecurityRepositoryImplTest`, for the race tests.
final class GatedPinMacKey: PinMacKey {
  enum Call: Sendable { case creating, existing }

  private struct State {
    var armed: Call?
    var isHeld = false
  }

  private let delegate: any PinMacKey
  private let state = OSAllocatedUnfairLock(initialState: State())
  private let released = DispatchSemaphore(value: 0)

  init(_ delegate: any PinMacKey) {
    self.delegate = delegate
  }

  func holdNext(_ call: Call) {
    state.withLock { $0.armed = call }
  }

  /// Waits, without blocking a thread, until a call is held.
  func awaitHeld() async throws {
    let deadline = ContinuousClock.now + .seconds(10)
    while !state.withLock({ $0.isHeld }) {
      guard ContinuousClock.now < deadline else {
        Issue.record("no PIN key call was held")
        return
      }
      try await Task.sleep(for: .milliseconds(5))
    }
  }

  func release() {
    released.signal()
  }

  func macCreatingKey(_ data: SecretBytes) throws -> SecretBytes {
    holdIf(.creating)
    return try delegate.macCreatingKey(data)
  }

  func macWithExistingKey(_ data: SecretBytes) throws -> SecretBytes? {
    holdIf(.existing)
    return try delegate.macWithExistingKey(data)
  }

  func destroyKey() throws {
    try delegate.destroyKey()
  }

  private func holdIf(_ call: Call) {
    let hold = state.withLock { state in
      guard state.armed == call else { return false }
      state.armed = nil
      state.isHeld = true
      return true
    }
    if hold { released.wait() }
  }
}

/// A `MonotonicClock` that moves only when a test moves it, with a boot identifier a test changes
/// as a reboot does: the elapsed time starts over and the identifier differs.
final class ManualMonotonicClock: MonotonicClock {
  private struct State {
    var elapsedMillis: Int64
    var bootId: String?
  }

  private let state: OSAllocatedUnfairLock<State>

  init(elapsedMillis: Int64 = 1_000_000, bootId: String? = "boot-1") {
    state = OSAllocatedUnfairLock(initialState: State(elapsedMillis: elapsedMillis, bootId: bootId))
  }

  func elapsedMillis() -> Int64 { state.withLock { $0.elapsedMillis } }

  func bootId() -> String? { state.withLock { $0.bootId } }

  var now: Int64 { elapsedMillis() }

  func advance(by duration: Duration) {
    state.withLock { $0.elapsedMillis += duration.components.seconds * 1_000 }
  }

  func advance(millis: Int64) {
    state.withLock { $0.elapsedMillis += millis }
  }

  /// A reboot: the elapsed time restarts at `elapsedMillis` and the boot is `bootId`.
  func reboot(bootId: String? = "boot-2", elapsedMillis: Int64 = 5_000) {
    state.withLock { state in
      state.bootId = bootId
      state.elapsedMillis = elapsedMillis
    }
  }
}
