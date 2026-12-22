import Foundation
import LocalAuthentication
import NyxDomain
import NyxFoundation

/// What the biometric prompt of `BiometricPrompting` found.
enum BiometricPromptResult: Sendable {
  /// A biometric was accepted: `context` has passed `evaluatePolicy`.
  case authenticated(KeychainBiometricGrant)

  /// The user cancelled, or the prompt did not recognise a biometric.
  case cancelled

  /// The prompt cannot run: no biometrics enrolled, locked out, not available.
  case unavailable
}

/// The grant of the Keychain biometric store: the `LAContext` that passed the prompt, which the
/// read of the key block is made with.
///
/// `@unchecked Sendable`: an `LAContext` is not `Sendable`, and this one is made by the prompt,
/// handed to `BiometricVault.unlock(_:)` once, and not used by anything else.
final class KeychainBiometricGrant: BiometricUnlockGrant, @unchecked Sendable {
  let context: LAContext

  init(context: LAContext) {
    self.context = context
  }
}

/// The explicit biometric prompt: `LAContext.evaluatePolicy` on `deviceOwnerAuthenticationWithBiometrics`
/// with the app's own reason and cancel title, behind a protocol so the tests describe any outcome.
protocol BiometricPrompting: Sendable {
  func prompt(reason: String, cancelTitle: String) async -> BiometricPromptResult
}

/// `BiometricPrompting` over a new `LAContext` per prompt.
struct LocalAuthenticationPrompt: BiometricPrompting {
  func prompt(reason: String, cancelTitle: String) async -> BiometricPromptResult {
    let context = LAContext()
    context.localizedCancelTitle = cancelTitle
    // No fallback button: the app's own PIN pad is under the prompt
    context.localizedFallbackTitle = ""
    var userLeft = false
    OwnSystemUIPresence.shared.begin()
    defer { OwnSystemUIPresence.shared.end(userLeft: userLeft) }
    do {
      _ = try await context.evaluatePolicy(
        .deviceOwnerAuthenticationWithBiometrics, localizedReason: reason)
      return .authenticated(KeychainBiometricGrant(context: context))
    } catch let error as LAError {
      userLeft = error.code == .systemCancel || error.code == .appCancel
      switch error.code {
      case .userCancel, .userFallback, .appCancel, .systemCancel, .authenticationFailed:
        return .cancelled
      default:
        return .unavailable
      }
    } catch {
      return .unavailable
    }
  }
}

/// `BiometricVault` over the key vault's biometric flag, the Keychain item of
/// `KeychainBiometricKeyStore` and the biometric prompt.
///
/// The key block never touches the vault file: `enrol()` writes the keys the gate holds into the
/// Keychain item and then sets the flag; `unlock(_:)` reads the item with the context that passed
/// the prompt and loads the keys into the gate. The Keychain item and the flag are two things that
/// can disagree (the system drops the item when the biometric set changes, and a restored device
/// has the flag and no item): `hasBlock()` answers by the flag alone, as Android's does, and
/// `prepareUnlock(reason:cancelTitle:)` looks at the item, so a flag with no item reads as an
/// invalidation and not as a block that was never made.
///
/// The Keychain and the prompt run off the main actor.
public final class BiometricVaultImpl: BiometricVault {
  private let keyVault: KeyVault
  private let keyGate: KeyGate
  private let store: KeychainBiometricKeyStore
  private let prompting: any BiometricPrompting
  private let presence: (any PresenceConfirming)?
  private let log: NyxLog

  /// The biometric half of `keyVault`, in the Keychain's access group `accessGroup`.
  public convenience init(
    keyVault: KeyVault, keyGate: KeyGate, accessGroup: String,
    presence: (any PresenceConfirming)? = nil
  ) {
    self.init(
      keyVault: keyVault, keyGate: keyGate,
      store: KeychainBiometricKeyStore(accessGroup: accessGroup),
      prompting: LocalAuthenticationPrompt(), presence: presence, log: NyxLog(.keys))
  }

  init(
    keyVault: KeyVault, keyGate: KeyGate, store: KeychainBiometricKeyStore,
    prompting: any BiometricPrompting, presence: (any PresenceConfirming)? = nil, log: NyxLog
  ) {
    self.keyVault = keyVault
    self.keyGate = keyGate
    self.store = store
    self.prompting = prompting
    self.presence = presence
    self.log = log
  }

  @concurrent
  public func hasBlock() async -> Bool {
    await keyVault.hasBiometricFlag()
  }

  @concurrent
  public func prepareUnlock(reason: String, cancelTitle: String) async -> BiometricUnlockPreparation
  {
    guard await keyVault.hasBiometricFlag() else { return .unavailable }
    switch store.presence() {
    case .absent: return .invalidated
    case .failed:
      log.security("Biometric unlock could not be prepared: the item could not be asked for")
      return .unavailable
    case .present: break
    }
    switch await prompting.prompt(reason: reason, cancelTitle: cancelTitle) {
    case .authenticated(let grant): return .ready(grant)
    case .cancelled: return .cancelled
    case .unavailable: return .unavailable
    }
  }

  @concurrent
  public func unlock(_ grant: any BiometricUnlockGrant) async -> BiometricUnlockResult {
    guard let grant = grant as? KeychainBiometricGrant else {
      log.security("Biometric unlock refused a grant of another kind")
      return .error
    }
    switch store.read(context: grant.context) {
    case .invalidated:
      return .invalidated
    case .failed(let status):
      log.security("Biometric block could not be read: status \(status)")
      return .error
    case .keys(let block):
      defer { block.wipe() }
      do {
        keyGate.load(try UnwrappedKeys.fromBlock(block))
        // Past the presence deadline the erase wins, and the unlock counts as failed: the keys
        // that were just loaded go with it
        if let presence, await presence.confirm() {
          keyGate.close()
          return .error
        }
        return .success
      } catch {
        log.security("Biometric block holds the wrong keys: \(errorTypeName(error))")
        return .error
      }
    }
  }

  @concurrent
  public func enrol() async throws {
    let keys = try keyGate.snapshot()
    defer { keys.zero() }
    let block = keys.toBlock()
    defer { block.wipe() }
    try await block.withUnsafeData { try store.write($0) }
    do {
      try await keyVault.setBiometricFlag(true)
    } catch {
      try? store.delete()
      throw error
    }
  }

  @concurrent
  public func removeBlock() async throws {
    try await keyVault.setBiometricFlag(false)
    try store.delete()
  }
}
