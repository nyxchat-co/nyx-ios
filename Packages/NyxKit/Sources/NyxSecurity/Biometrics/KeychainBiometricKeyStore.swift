import Foundation
import LocalAuthentication
import NyxFoundation
import Security

/// The biometric half of the vault's storage: one Keychain item that holds the 64-byte key block
/// the vault's PIN block holds, behind the device's biometrics. Android's `BiometricKeyWrap` is the
/// Keystore key of the same job.
///
/// The item is a generic password of the service `service` and the account `account`, in the
/// access group `accessGroup`, that this device keeps only while it has a passcode
/// (`kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly`) and releases only to the biometric set that
/// was enrolled when it was made (`SecAccessControlCreateFlags.biometryCurrentSet`): a changed set
/// of fingerprints or faces makes the system drop the item, which reads as `errSecItemNotFound`.
/// It is never synchronized and never in a backup.
///
/// A read is made with an `LAContext` that has passed `evaluatePolicy` and is set to refuse any
/// prompt of its own (`interactionNotAllowed`), so one biometric prompt, the app's own, serves one
/// read, and a context that has not passed gets `errSecInteractionNotAllowed` and never a second
/// prompt.
///
/// Simulator only: a simulator holds no biometric set and does not enforce a Keychain access
/// control, so a simulator build keeps the block in a plain item of the account
/// `simulatorAccount`, readable while the device is unlocked, and logs it as a security event. The
/// variant is compiled into simulator builds only, so a device build has no path to a plain item.
struct KeychainBiometricKeyStore: Sendable {
  /// The Keychain service of the item.
  static let service = "com.nyx.nyxchat.biometric"

  static let account = "nyx_bio_keys"

  /// The account of the plain item a simulator keeps in its place.
  static let simulatorAccount = "nyx_bio_keys.simulator"

  /// Where the key block is kept.
  enum Backend: Sendable, Equatable {
    /// In an item behind the biometric access control.
    case accessControl
    #if targetEnvironment(simulator)
      /// In a plain item, on a simulator.
      case simulatorSoftware
    #endif
  }

  /// Whether the item is there, as the Keychain says without a prompt.
  enum Presence: Sendable, Equatable {
    case present
    case absent
    /// The Keychain refused for another reason.
    case failed
  }

  /// What a read of the item found.
  enum ReadResult {
    /// The key block, which the caller wipes.
    case keys(SecretBytes)
    /// The item is gone, or the system refuses the biometric: the enrolled set changed.
    case invalidated
    /// Another failure, `status` the Security framework's.
    case failed(status: OSStatus)
  }

  /// When the item is available: only on this device, and only while it has a passcode.
  static var accessibility: CFString { kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly }

  /// What the item's access control asks for: the biometric set that was enrolled when the item
  /// was made, so a changed set drops it.
  static let accessFlags = SecAccessControlCreateFlags.biometryCurrentSet

  /// The access control of the item: this device only, with a passcode, with the current
  /// biometric set.
  static func makeAccessControl() throws -> SecAccessControl {
    var error: Unmanaged<CFError>?
    guard
      let control = SecAccessControlCreateWithFlags(nil, accessibility, accessFlags, &error)
    else {
      let status = OSStatus((error?.takeRetainedValue()).map { CFErrorGetCode($0) } ?? -1)
      throw KeychainError(status: status)
    }
    return control
  }

  /// Where this store keeps the block: behind the access control on a device, in a plain item on a
  /// simulator.
  static var automaticBackend: Backend {
    #if targetEnvironment(simulator)
      .simulatorSoftware
    #else
      .accessControl
    #endif
  }

  let accessGroup: String
  let backend: Backend
  private let items: any KeychainItemCalls
  private let log: NyxLog

  /// The store of the app's access group `accessGroup`.
  init(accessGroup: String) {
    self.init(
      accessGroup: accessGroup, backend: Self.automaticBackend,
      items: SecurityFrameworkItemCalls(), log: NyxLog(.keys))
  }

  /// A store over `items`, keeping the block in `backend`, for tests.
  init(
    accessGroup: String, backend: Backend, items: any KeychainItemCalls, log: NyxLog = NyxLog(.keys)
  ) {
    self.accessGroup = accessGroup
    self.backend = backend
    self.items = items
    self.log = log
  }

  private var itemAccount: String {
    switch backend {
    case .accessControl: Self.account
    #if targetEnvironment(simulator)
      case .simulatorSoftware: Self.simulatorAccount
    #endif
    }
  }

  /// Whether the item is in the Keychain, asked with a context that refuses every prompt.
  func presence() -> Presence {
    var query = itemQuery()
    query[kSecReturnAttributes as String] = true
    query[kSecMatchLimit as String] = kSecMatchLimitOne
    query[kSecUseAuthenticationContext as String] = Self.silentContext()
    let (status, _) = items.copyMatching(query)
    switch status {
    case errSecSuccess, errSecInteractionNotAllowed: return .present
    case errSecItemNotFound: return .absent
    default:
      log.debug("Biometric item could not be asked for: status \(status)")
      return .failed
    }
  }

  /// The key block, read with `context`, which has passed the biometric prompt.
  func read(context: LAContext) -> ReadResult {
    var query = itemQuery()
    query[kSecReturnData as String] = true
    query[kSecMatchLimit as String] = kSecMatchLimitOne
    context.interactionNotAllowed = true
    query[kSecUseAuthenticationContext as String] = context
    let (status, result) = items.copyMatching(query)
    switch status {
    case errSecSuccess:
      guard let result, CFGetTypeID(result) == CFDataGetTypeID() else {
        return .failed(status: errSecDecode)
      }
      return .keys(Self.takeBlock(from: unsafeDowncast(result, to: CFData.self)))
    case errSecItemNotFound, errSecAuthFailed:
      return .invalidated
    default:
      return .failed(status: status)
    }
  }

  /// The block `data` holds, in a buffer of its own that wipes at its end, and `data` zeroed: the
  /// Keychain returns a copy for this read alone, and nothing else holds it.
  private static func takeBlock(from data: CFData) -> SecretBytes {
    let length = CFDataGetLength(data)
    guard length > 0, let bytes = CFDataGetBytePtr(data) else {
      return SecretBytes(copying: [UInt8]())
    }
    let block = SecretBytes(copying: UnsafeRawBufferPointer(start: bytes, count: length))
    memset_s(UnsafeMutableRawPointer(mutating: bytes), length, 0, length)
    return block
  }

  /// Stores `block` in place of what is there: the old item goes first, since an item behind an
  /// access control cannot be updated without a prompt.
  ///
  /// - Throws: `KeychainError` when the Keychain refuses.
  func write(_ block: Data) throws {
    try delete()
    var attributes = itemQuery()
    attributes[kSecValueData as String] = block
    switch backend {
    case .accessControl:
      attributes[kSecAttrAccessControl as String] = try Self.makeAccessControl()
    #if targetEnvironment(simulator)
      case .simulatorSoftware:
        log.security("Biometric key block kept in a plain Keychain item: simulator")
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
    #endif
    }
    let status = items.add(attributes)
    guard status == errSecSuccess else { throw KeychainError(status: status) }
  }

  /// Removes the item; nothing happens when there is none.
  ///
  /// - Throws: `KeychainError` when the Keychain refuses the removal.
  func delete() throws {
    let status = items.delete(itemQuery())
    guard status == errSecSuccess || status == errSecItemNotFound else {
      throw KeychainError(status: status)
    }
  }

  /// What names the item: its class, service, account and access group, and that it is not
  /// synchronized.
  func itemQuery() -> [String: Any] {
    [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: Self.service,
      kSecAttrAccount as String: itemAccount,
      kSecAttrAccessGroup as String: accessGroup,
      kSecAttrSynchronizable as String: false,
    ]
  }

  /// A context that raises no prompt.
  private static func silentContext() -> LAContext {
    let context = LAContext()
    context.interactionNotAllowed = true
    return context
  }
}
