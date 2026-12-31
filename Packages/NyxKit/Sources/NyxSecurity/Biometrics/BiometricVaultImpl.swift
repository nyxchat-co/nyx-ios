import Foundation
import LocalAuthentication
import NyxDomain
import NyxFoundation
import os

/// What the biometric prompt of `BiometricPrompting` found.
enum BiometricPromptResult: Sendable {
  /// A biometric was accepted: `context` has passed `evaluatePolicy`.
  case authenticated(KeychainBiometricGrant)

  /// The user cancelled, or the prompt did not recognise a biometric.
  case cancelled

  /// The prompt cannot run: no biometrics enrolled, locked out, not available. Carries what the
  /// system refused with.
  case unavailable(any Error)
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
    let grant = KeychainBiometricGrant(context: context)
    var userLeft = false
    OwnSystemUIPresence.shared.begin()
    defer { OwnSystemUIPresence.shared.end(userLeft: userLeft) }
    do {
      _ = try await withTaskCancellationHandler {
        try await grant.context.evaluatePolicy(
          .deviceOwnerAuthenticationWithBiometrics, localizedReason: reason)
      } onCancel: {
        grant.context.invalidate()
      }
      return .authenticated(grant)
    } catch let error as LAError {
      // Taken down by the app, which is no departure of the person
      if Task.isCancelled { return .cancelled }
      userLeft = error.code == .systemCancel || error.code == .appCancel
      switch error.code {
      case .userCancel, .userFallback, .appCancel, .systemCancel, .authenticationFailed:
        return .cancelled
      default:
        return .unavailable(error)
      }
    } catch {
      return .unavailable(error)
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
  /// The prompt asked for last.
  private let raised = OSAllocatedUnfairLock<Task<BiometricPromptResult, Never>?>(
    initialState: nil)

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
    guard await keyVault.hasBiometricFlag() else { return .unavailable(mayPass: false) }
    switch store.presence() {
    case .absent: return .invalidated
    case .failed:
      // The Keychain's refusal is a status, not an error: `presence()` logs its number
      log.security("Biometric unlock could not be prepared: OSStatus")
      return .unavailable(mayPass: true)
    case .present: break
    }
    // A caller that has given up raises nothing, and takes down no one else's prompt
    if Task.isCancelled { return .cancelled }
    switch await raise(reason: reason, cancelTitle: cancelTitle) {
    case .authenticated(let grant): return .ready(grant)
    case .cancelled: return .cancelled
    case .unavailable(let refusal):
      // The type alone says which layer refused; the code is for a debug build
      log.security("Biometric unlock could not be prepared: \(Self.typeName(refusal))")
      log.debug("Biometric prompt refused with code \((refusal as NSError).code)")
      return .unavailable(mayPass: Self.mayPass(refusal))
    }
  }

  public func isPrompting() async -> Bool {
    raised.withLock { $0 != nil }
  }

  /// The type of the system's error. An `LAError` kept as `any Error` is its `NSError` underneath,
  /// which `errorTypeName(_:)` would name.
  private static func typeName(_ refusal: any Error) -> String {
    refusal is LAError ? "LAError" : errorTypeName(refusal)
  }

  /// Whether a prompt the system refused with `refusal` can be shown a moment later. Without
  /// enrolled biometrics, a passcode or the app's permission, or with the sensor locked out, only
  /// the person can change that.
  static func mayPass(_ refusal: any Error) -> Bool {
    switch (refusal as? LAError)?.code {
    case .passcodeNotSet, .biometryNotAvailable, .biometryNotEnrolled, .biometryLockout: false
    default: true
    }
  }

  /// Shows the prompt once the one before it is down, so the login screen and the call's PIN step
  /// over it never have two up: the last to ask keeps its own. A caller that is cancelled takes
  /// its prompt down.
  private func raise(reason: String, cancelTitle: String) async -> BiometricPromptResult {
    let prompting = prompting
    let asked = raised.withLock { raised in
      let previous = raised
      previous?.cancel()
      let next = Task<BiometricPromptResult, Never> {
        _ = await previous?.value
        if Task.isCancelled { return .cancelled }
        return await prompting.prompt(reason: reason, cancelTitle: cancelTitle)
      }
      raised = next
      return next
    }
    let result = await withTaskCancellationHandler {
      await asked.value
    } onCancel: {
      asked.cancel()
    }
    // The task holds the grant of a prompt that passed, which is the caller's alone
    raised.withLock { if $0 == asked { $0 = nil } }
    return asked.isCancelled ? .cancelled : result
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
