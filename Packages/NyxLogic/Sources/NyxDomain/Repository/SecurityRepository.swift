/// What a PIN change did.
public enum PinChange: Sendable, Hashable {
  case changed

  /// The PIN changed, and a duress PIN that was set is gone: a PIN change always turns it off.
  case changedDuressPinCleared

  /// The current PIN is wrong, or the PIN is locked out.
  case incorrectCurrent
}

/// What setting or turning off the duress PIN did.
public enum DuressPinChange: Sendable, Hashable {
  case done

  /// The current PIN is wrong, or the PIN is locked out.
  case incorrectCurrent

  /// The duress PIN is the PIN itself.
  case sameAsPin

  /// The duress PIN is not a valid PIN.
  case invalid
}

/// The app's security settings: the PIN, biometrics, lockout and the app lock timeout.
public protocol SecurityRepository: Sendable {
  /// Verifies `pin`: success resets the attempts, a wrong PIN counts one and may start a lockout,
  /// and a PIN during a lockout is not checked. A vault that cannot be checked (the MAC key is
  /// gone or the Keychain fails) is `FailureReason.systemError`, not counted. A good PIN loads the
  /// data keys into the key gate, which stays closed.
  func verifyPin(_ pin: String) async throws -> AuthenticationResult

  /// Replaces the PIN, `currentPin`, with `newPin` by wrapping the vault's keys again. A change
  /// always turns the duress PIN off (`PinChange.changedDuressPinCleared` says so when one was
  /// set). `PinChange.incorrectCurrent` when `currentPin` is wrong or the PIN is locked out. A
  /// wrong `currentPin` counts as a failed attempt, with the lockout of the login, and a right one
  /// resets the attempts. A duress PIN typed as `currentPin` erases the app and answers
  /// `PinChange.incorrectCurrent`.
  ///
  /// - Throws: when the vault cannot be checked, the attempt cannot be written or the new vault
  ///   cannot be written; the vault is left as it is then.
  func updatePin(currentPin: String, newPin: String) async throws -> PinChange

  /// True when a duress PIN is set. Readable only while the session holds the data keys, so the
  /// answer is "no" at the login screen; ask it after a PIN step-up.
  func isDuressPinSet() async throws -> Bool

  /// Sets the duress PIN: a second PIN that, typed where a PIN is checked, erases the app on this
  /// phone for good. `currentPin` is checked again and counts toward the same lockout as any PIN.
  ///
  /// - Throws: when the vault cannot be checked, the attempt cannot be written or the vault cannot
  ///   be written; the vault is left as it is then.
  func setDuressPin(currentPin: String, duressPin: String) async throws -> DuressPinChange

  /// Turns the duress PIN off. `currentPin` is checked again, as in `setDuressPin(currentPin:duressPin:)`.
  func clearDuressPin(currentPin: String) async throws -> DuressPinChange

  func setBiometricsEnabled(_ enabled: Bool) async throws

  /// True when jailbreak detection finds nothing: nyx-android's `checkDeviceIntegrity`, which
  /// returns `!isRooted`.
  func isDeviceIntegrityIntact() async throws -> Bool

  /// True when every app integrity check passes: nyx-android's `checkAppIntegrity`, which returns
  /// `!isCompromised`.
  func isAppIntegrityIntact() async throws -> Bool

  /// The PIN attempt information and every change to it.
  ///
  /// Hot: each stream starts with the current information and then yields every change, until
  /// the caller stops iterating. A failed read of the stored attempts ends the stream with its
  /// error, never with information that reads as "not locked out".
  func getPinAttemptInfo() -> AsyncThrowingStream<PinAttemptInfo, any Error>

  /// Ends the running PIN lockout in its last second, keeping the count of wrong PINs that picks
  /// the next lockout's length: the login screen calls it when the countdown is down to its last
  /// second, as nyx-android's does, so the PIN typed next is checked. A lockout with more than its
  /// last second left, or none, is left as it is.
  func clearExpiredLockout() async throws

  /// How long the app may stay in the background before it locks again, in milliseconds.
  ///
  /// Not async by design: the app lock has to answer "lock or not" inside a lifecycle callback,
  /// before the frame that would show authenticated content.
  ///
  /// - Returns: the persisted choice, or the app's default app lock timeout when the user has
  ///   never picked one.
  /// - Throws: when the stored choice cannot be read, before any value is in memory; the caller
  ///   locks then rather than guess a timeout.
  func getAppLockTimeoutMs() throws -> Int64

  /// Persists how long the app may stay in the background before it locks again.
  func setAppLockTimeoutMs(_ timeoutMs: Int64) async throws
}
