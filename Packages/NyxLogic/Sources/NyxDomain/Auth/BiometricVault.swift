/// The proof that the biometric prompt of `BiometricVault.prepareUnlock(reason:cancelTitle:)`
/// accepted a biometric: what `BiometricVault.unlock(_:)` reads the keys with. A grant serves one
/// unlock.
public protocol BiometricUnlockGrant: Sendable {}

/// What `BiometricVault.prepareUnlock(reason:cancelTitle:)` found.
public enum BiometricUnlockPreparation: Sendable {
  /// The prompt accepted a biometric: `BiometricVault.unlock(_:)` opens the vault with `grant`.
  case ready(any BiometricUnlockGrant)

  /// The keys' Keychain item is gone, as a change of the enrolled biometrics leaves it: the PIN is
  /// the only way in.
  case invalidated

  /// Biometrics are off, or there is no block, or the Keychain or the prompt refused: the PIN pad
  /// is shown and nothing else changes. `mayPass` is true for a refusal that can be gone a moment
  /// later, as one of an app that is not yet active, and false for one that only the person can
  /// lift, as a lockout of the sensor.
  case unavailable(mayPass: Bool)

  /// The user cancelled the prompt, or it did not recognise a biometric.
  case cancelled
}

/// What `BiometricVault.unlock(_:)` found.
public enum BiometricUnlockResult: Sendable, Hashable {
  case success
  case invalidated
  case error
}

/// The fingerprint or face half of the key vault, as the login, onboarding and settings screens
/// use it. The port of nyx-android's `domain/auth/BiometricVault.kt`, with the Keychain in the
/// place of its Keystore cipher.
///
/// The keys sit in a Keychain item whose access control needs the current biometric set. The
/// prompt is an explicit evaluation, and the item is read with the context that passed it, so the
/// read raises no prompt of its own. The data layer's `BiometricVaultImpl` is the one
/// implementation.
public protocol BiometricVault: Sendable {
  /// Whether the vault's biometric flag is set. The Keychain item is not asked for here: a flag
  /// with no item is an invalidation, which `prepareUnlock(reason:cancelTitle:)` reports.
  func hasBlock() async -> Bool

  /// Shows the biometric prompt with `reason` and `cancelTitle`, and prepares the read of the
  /// keys with what it accepted. A grant serves one unlock; the next prompt asks again.
  func prepareUnlock(reason: String, cancelTitle: String) async -> BiometricUnlockPreparation

  /// Whether a prompt of `prepareUnlock(reason:cancelTitle:)` is on its way or up, whoever asked.
  func isPrompting() async -> Bool

  /// Reads the keys with `grant` and loads them into the key gate.
  func unlock(_ grant: any BiometricUnlockGrant) async -> BiometricUnlockResult

  /// Wraps the keys the key gate holds in the biometric Keychain item and sets the vault's
  /// biometric flag.
  ///
  /// - Throws: when the gate holds no keys, or the Keychain or the vault file refuses; the flag is
  ///   not set then.
  func enrol() async throws

  /// Clears the vault's biometric flag and deletes the Keychain item. Needs no PIN.
  ///
  /// - Throws: when the vault file or the Keychain refuses.
  func removeBlock() async throws
}
