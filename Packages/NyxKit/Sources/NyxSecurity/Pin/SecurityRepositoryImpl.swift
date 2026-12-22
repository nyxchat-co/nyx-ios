import NyxDomain
import NyxFoundation
import NyxNavia

/// `SecurityRepository` over the encrypted preferences, the key vault, the attempts and the
/// integrity checks.
///
/// The PIN is checked by the key vault: it is right when its KEK opens the vault's PIN block. A
/// vault that cannot be checked (there is none, the MAC key is gone or the Keychain fails) denies
/// the unlock and gives the attempt back, since it says nothing about the PIN. The attempt is counted and in the Keychain
/// before the vault is asked (`PinAttemptManager.reserveAttempt()`), so a process killed in the
/// middle of the check has still used it; one that cannot be written is not made at all.
///
/// A PIN that turns out to be the duress PIN has destroyed the vault by the time the vault answers;
/// the repository then runs the `DuressResponse`, which erases the rest of the phone, and answers
/// as for a wrong PIN.
///
/// Every method that reads the Keychain runs off the caller's actor (each is a nonisolated
/// `async` function), as Android's run on `Dispatchers.IO`; `getAppLockTimeoutMs()` is
/// synchronous by design.
public final class SecurityRepositoryImpl: SecurityRepository {
  private let preferences: SecurePreferences
  private let pinAttemptManager: PinAttemptManager
  private let jailbreakDetector: JailbreakDetector
  private let appIntegrityChecker: AppIntegrityChecker
  private let keyVault: KeyVault
  /// Read by the wiring test, which checks that the container hands the repository the duress
  /// erase.
  let duressResponse: @Sendable () -> any DuressResponse
  /// Told of every unlock with the real PIN, so the presence check restarts its count.
  private let presence: (any PresenceConfirming)?
  private let log: NyxLog

  /// Serialises the PIN unlocks and changes: each one checks the lockout only after the one before
  /// it has counted its attempt, so no guess is checked while an earlier one could still lock the
  /// PIN out.
  private let pinRecordLock = AsyncLock()

  public init(
    preferences: SecurePreferences,
    pinAttemptManager: PinAttemptManager,
    jailbreakDetector: JailbreakDetector,
    appIntegrityChecker: AppIntegrityChecker,
    keyVault: KeyVault,
    duressResponse: @escaping @Sendable () -> any DuressResponse,
    presence: (any PresenceConfirming)? = nil,
    log: NyxLog = NyxLog(.lock)
  ) {
    self.preferences = preferences
    self.pinAttemptManager = pinAttemptManager
    self.jailbreakDetector = jailbreakDetector
    self.appIntegrityChecker = appIntegrityChecker
    self.keyVault = keyVault
    self.duressResponse = duressResponse
    self.presence = presence
    self.log = log
  }

  // MARK: PIN

  /// Checks the lockout, counts the attempt, then opens the key vault with `pin`: the AES-GCM tag
  /// of its PIN block is the check, and the data keys it holds are loaded into the key gate (not
  /// opened: whoever starts the session does). Resets the attempts at a good PIN; a wrong one
  /// stays counted, and may have started a lockout.
  ///
  /// The vault's answer and what follows it are one unit that the caller's cancellation does not
  /// cut: a caller cancelled once the vault is destroyed would have the answer discarded and the
  /// erase never run.
  ///
  /// - Throws: `KeychainError` when the attempts cannot be read; `CancellationError` when the task
  ///   is cancelled while it waits for another PIN operation.
  public func verifyPin(_ pin: String) async throws -> AuthenticationResult {
    try await log.measure("verifyPin") {
      try await pinRecordLock.withLock { try await verifyPinLocked(pin) }
    }
  }

  private func verifyPinLocked(_ pin: String) async throws -> AuthenticationResult {
    log.debug("Attempting PIN verification")

    let status = try await pinAttemptManager.getAttemptStatus()
    if status.isLockedOut {
      log.security(
        "PIN verification blocked - locked out for \(status.remainingLockoutSeconds) seconds")
      Diag.event(.lockFail, (.reason, 0))
      return .lockedOut(remainingSeconds: status.remainingLockoutSeconds)
    }

    // The attempt is counted and on disk before the vault is asked, so a process killed during
    // the check has still used it. One that cannot be written is not made at all.
    guard let before = try await pinAttemptManager.reserveAttempt() else {
      log.security("PIN verification could not run - the attempt could not be recorded")
      Diag.event(.lockFail, (.reason, 1))
      return .failure(reason: .systemError)
    }
    return try await Task { [self] in
      let unlock: KeyVault.Unlock
      do {
        unlock = try await keyVault.unlockWithPin(pin)
      } catch {
        try? await pinAttemptManager.refundAttempt(before)
        throw error
      }
      switch unlock {
      case .duress:
        // The attempt stays counted, neither refunded nor reset, and nothing is logged
        await respondToDuress()
        return .failure(reason: .invalidCredentials)

      case .opened:
        try await pinAttemptManager.resetFailedAttempts()
        // A PIN typed after the presence deadline does not rescue the data: the erase wins
        if let presence, await presence.confirm() {
          keyVault.closeGate()
          return .failure(reason: .invalidCredentials)
        }
        log.security("PIN verification successful")
        Diag.event(.lockUnlock, (.ok, 1))
        return .success

      case .mismatch:
        // The attempt is already counted
        let newStatus = try await pinAttemptManager.getAttemptStatus()
        log.security("PIN verification failed - attempt \(newStatus.failedAttempts)")
        Diag.event(.lockUnlock, (.ok, 0))
        if newStatus.isLockedOut {
          return .lockedOut(remainingSeconds: newStatus.remainingLockoutSeconds)
        }
        return .failure(reason: .invalidCredentials)

      case .unverifiable:
        // Says nothing about the PIN: the attempt is given back
        try? await pinAttemptManager.refundAttempt(before)
        log.security("PIN verification could not run")
        Diag.event(.lockFail, (.reason, 1))
        return .failure(reason: .systemError)
      }
    }.value
  }

  /// Erases the app: the vault is already destroyed when this runs. A failure is not logged, since
  /// nothing says a duress PIN was typed.
  private func respondToDuress() async {
    await duressResponse().run()
  }

  /// Updates the PIN after checking the current one. The current PIN is checked by opening the
  /// vault with it, and the same keys are wrapped again under the new PIN
  /// (`KeyVault.rewrapPin(currentPin:newPin:)`); the stored record stays the vault marker. A wrong
  /// current PIN counts as a failed attempt, with the same lockout as the login, and a
  /// locked-out attempt is refused before the vault is touched; a right one resets the attempts.
  /// The new vault has no duress PIN, whatever the old one had. A duress PIN typed as the current
  /// PIN erases the app and answers `PinChange.incorrectCurrent`.
  ///
  /// - Throws: `VaultError.unverifiable` when the vault cannot be checked, and the vault is left as
  ///   it is; what writing the vault or the attempt throws. `CancellationError` when the task is
  ///   cancelled while it waits for another PIN operation.
  public func updatePin(currentPin: String, newPin: String) async throws -> PinChange {
    let result = try await guardedChange("PIN change", incorrect: PinChange.incorrectCurrent) {
      [self] in
      let rewrap = try await keyVault.rewrapPin(currentPin: currentPin, newPin: newPin)
      switch rewrap {
      case .done(let duressCleared):
        Diag.event(.lockSet)
        return (.changedOrCleared(duressCleared), .reset)
      case .wrongPin:
        log.security("PIN change refused - wrong current PIN")
        return (.incorrectCurrent, .keep)
      case .duress:
        await respondToDuress()
        return (.incorrectCurrent, .keep)
      }
    }
    return result
  }

  public func isDuressPinSet() async throws -> Bool {
    await keyVault.duressPinSet()
  }

  public func setDuressPin(currentPin: String, duressPin: String) async throws
    -> DuressPinChange
  {
    try await changeDuressPin("set") { [keyVault] in
      try await keyVault.setDuressPin(currentPin: currentPin, duressPin: duressPin)
    }
  }

  public func clearDuressPin(currentPin: String) async throws -> DuressPinChange {
    try await changeDuressPin("clear") { [keyVault] in
      try await keyVault.clearDuressPin(currentPin: currentPin)
    }
  }

  /// Runs a change of the duress slot with the skeleton of `updatePin(currentPin:newPin:)`: the
  /// lockout is checked before the vault, the attempt is on disk before the vault is asked, a
  /// vault that cannot be checked gives it back, and a right current PIN resets the attempts. The
  /// log lines name no duress PIN: `what` is only "set" or "clear".
  private func changeDuressPin(
    _ what: String, _ change: @escaping @Sendable () async throws -> KeyVault.DuressChange
  ) async throws -> DuressPinChange {
    try await guardedChange("Duress PIN \(what)", incorrect: DuressPinChange.incorrectCurrent) {
      [self] in
      switch try await change() {
      case .done:
        return (.done, .reset)
      case .wrongPin:
        log.security("Duress PIN \(what) refused - wrong current PIN")
        return (.incorrectCurrent, .keep)
      case .duress:
        await respondToDuress()
        return (.incorrectCurrent, .keep)
      // The current PIN was right; only the duress PIN is refused
      case .sameAsPin:
        return (.sameAsPin, .reset)
      case .invalidPin:
        return (.invalid, .reset)
      }
    }
  }

  /// What a guarded change does with the attempt it counted.
  private enum AttemptOutcome { case reset, keep }

  /// The skeleton of a change of the PIN: the lockout is checked before the vault is touched, the
  /// attempt is counted and on disk before the vault is asked, a vault that cannot be checked
  /// gives the attempt back, and `run` says whether the attempts reset or stay counted. `run` and
  /// what follows the vault's answer are one unit that the caller's cancellation does not cut.
  ///
  /// - Throws: `VaultError.unverifiable` and the other errors of the vault; `KeychainError` when
  ///   the attempt cannot be read or written.
  private func guardedChange<Result: Sendable>(
    _ name: String, incorrect: Result,
    run: @escaping @Sendable () async throws -> (Result, AttemptOutcome)
  ) async throws -> Result {
    try await pinRecordLock.withLock {
      if try await pinAttemptManager.getAttemptStatus().isLockedOut {
        log.security("\(name) blocked - locked out")
        return incorrect
      }
      // Counted and on disk before the vault is asked, as in verifyPinLocked
      guard let before = try await pinAttemptManager.reserveAttempt() else {
        throw VaultError.attemptNotRecorded
      }
      return try await Task { [self] in
        let result: Result
        let outcome: AttemptOutcome
        do {
          (result, outcome) = try await run()
        } catch {
          try? await pinAttemptManager.refundAttempt(before)
          throw error
        }
        if outcome == .reset { try await pinAttemptManager.resetFailedAttempts() }
        return result
      }.value
    }
  }

  // MARK: Biometrics

  public func setBiometricsEnabled(_ enabled: Bool) async throws {
    try preferences.saveBiometricsEnabled(enabled)
  }

  // MARK: Integrity

  public func isDeviceIntegrityIntact() async throws -> Bool {
    let result = await log.measure("checkDeviceIntegrity") {
      await jailbreakDetector.isDeviceJailbroken()
    }
    if result.isJailbroken {
      log.security("Device integrity check failed - jailbroken device detected")
      log.warning("Jailbreak detection confidence: \(result.confidence)")
    } else {
      log.debug("Device integrity check passed")
    }
    return !result.isJailbroken
  }

  public func isAppIntegrityIntact() async throws -> Bool {
    let result = log.measure("checkAppIntegrity") { appIntegrityChecker.checkIntegrity() }
    if result.isCompromised {
      log.security("App integrity check failed - risk level: \(result.riskLevel.rawValue)")
      for check in result.checks where !check.passed {
        log.warning("Failed check: \(check.name)")
      }
    } else {
      log.debug("App integrity check passed")
    }
    return !result.isCompromised
  }

  // MARK: Attempts and app lock

  public func getPinAttemptInfo() -> AsyncThrowingStream<PinAttemptInfo, any Error> {
    let statuses = pinAttemptManager.attemptStatus
    return AsyncThrowingStream { continuation in
      let task = Task {
        do {
          for try await status in statuses {
            continuation.yield(
              PinAttemptInfo(
                failedAttempts: status.failedAttempts,
                remainingAttempts: status.remainingAttempts,
                isLockedOut: status.isLockedOut,
                remainingLockoutSeconds: status.remainingLockoutSeconds
              )
            )
          }
          continuation.finish()
        } catch {
          continuation.finish(throwing: error)
        }
      }
      continuation.onTermination = { _ in task.cancel() }
    }
  }

  public func clearExpiredLockout() async throws {
    try await pinAttemptManager.clearExpiredLockout()
  }

  /// The stored app lock timeout, or `AppConstants.Security.appLockTimeout` when the user never
  /// picked one. Once the preferences have been read, it answers from memory while the Keychain
  /// refuses, so it answers while the device is locked too.
  public func getAppLockTimeoutMs() throws -> Int64 {
    try preferences.getAppLockTimeoutMs(
      defaultValue: AppConstants.Security.appLockTimeout.components.seconds * 1_000)
  }

  public func setAppLockTimeoutMs(_ timeoutMs: Int64) async throws {
    try preferences.saveAppLockTimeoutMs(timeoutMs)
  }
}

extension PinChange {
  fileprivate static func changedOrCleared(_ duressCleared: Bool) -> PinChange {
    duressCleared ? .changedDuressPinCleared : .changed
  }
}
