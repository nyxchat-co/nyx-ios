import Foundation
import NyxDomain
import NyxFoundation
import NyxTestSupport
import Security
import Testing
import os

@testable import NyxSecurity

/// The PIN paths of `SecurityRepositoryImpl` over a real `KeyVault` (a fake Argon2, an in-memory
/// PIN key) and the real `PinAttemptManager`: unlock by opening the vault, change-PIN re-wrapping
/// the vault, attempt counting and lockout, a lost PIN key or a missing vault that denies without
/// counting, and the record lock, which keeps a concurrent guess from slipping past a lockout.
/// Ported from nyx-android's `SecurityRepositoryImplTest`, with the attempt counted before the vault
/// is asked and the duress PIN.
///
/// `SecurePreferences` is real, over an in-memory Keychain; the PIN key is an `InMemoryPinMacKey`
/// behind a `GatedPinMacKey` that the race test uses to hold one call mid-way.
@Suite(.timeLimit(.minutes(1)), .serialized)
struct SecurityRepositoryImplTests {
  private let keychain = InMemoryKeychainStore()
  private let monotonic = ManualMonotonicClock()
  private let duress = RecordingDuressResponse()
  private let fixture = KeyVaultFixture()
  private let gate: GatedPinMacKey
  private let vault: KeyVault
  private let preferences: SecurePreferences
  private let pinAttemptManager: PinAttemptManager
  private let jailbreakProbe = FakeJailbreakProbe()
  private let logSink = RecordingLogSink()
  private let repository: SecurityRepositoryImpl

  init() {
    gate = GatedPinMacKey(fixture.macKey)
    vault = fixture.makeVault(macKey: gate)
    preferences = SecurePreferences(keychain: keychain)
    pinAttemptManager = PinAttemptManager(preferences: preferences, clock: monotonic)
    repository = Self.repository(
      preferences: preferences, pinAttemptManager: pinAttemptManager, keyVault: vault,
      jailbreakProbe: jailbreakProbe, integrityProbe: FakeAppIntegrityProbe(),
      logSink: logSink, duress: duress)
  }

  private var macKey: InMemoryPinMacKey { fixture.macKey }
  private var keyGate: KeyGate { fixture.keyGate }

  // MARK: Ported from SecurityRepositoryImplTest

  @Test("should unlock with the right PIN, load the keys and reset the attempts")
  func unlocksAndResets() async throws {
    // Given
    try await setUpVault()
    _ = try await repository.verifyPin(wrongPin)
    #expect(try await failedAttempts() == 1)

    // When
    let result = try await repository.verifyPin(pin)

    // Then - the vault is the check, the keys wait in the gate
    #expect(result == .success)
    #expect(try await failedAttempts() == 0)
    #expect(!keyGate.isCleared)
    #expect(!keyGate.isOpen, "the repository loads the keys and does not open the gate")
  }

  @Test("should log each PIN check by whether it opened the vault")
  func logsTheUnlock() async throws {
    let recorder = DiagRecorder()
    try await setUpVault()

    _ = try await repository.verifyPin(wrongPin)
    _ = try await repository.verifyPin(pin)

    #expect(recorder.values(of: .lockUnlock) == [[0], [1]])
  }

  @Test("should count a failed attempt for a wrong PIN")
  func countsWrongPin() async throws {
    // Given
    try await setUpVault()

    // When
    let result = try await repository.verifyPin(wrongPin)

    // Then
    #expect(result == .failure(reason: .invalidCredentials))
    #expect(try await failedAttempts() == 1)
    #expect(keyGate.isCleared)
  }

  @Test("should lock out after five wrong PINs as before, and never reach the vault while locked")
  func locksOutAfterFive() async throws {
    // Given
    try await setUpVault()

    // When
    var results: [AuthenticationResult] = []
    for _ in 1...5 {
      results.append(try await repository.verifyPin(wrongPin))
    }
    let derivationsAtLockout = fixture.argon2.calls.count
    let whileLocked = try await repository.verifyPin(pin)

    // Then - the lockout check runs before any Argon2
    for result in results.prefix(4) {
      #expect(result == .failure(reason: .invalidCredentials))
    }
    #expect(results.last == .lockedOut(remainingSeconds: 60))
    #expect(whileLocked == .lockedOut(remainingSeconds: 60))
    #expect(fixture.argon2.calls.count == derivationsAtLockout)
    #expect(keyGate.isCleared)
  }

  @Test("should lock out for 5 minutes after the first lockout ended in its last second")
  func secondLockoutIsFiveMinutes() async throws {
    // Given - the first lockout, run down to its last second and ended there
    try await setUpVault()
    for _ in 1...5 { _ = try await repository.verifyPin(wrongPin) }
    monotonic.advance(by: .seconds(59))
    try await repository.clearExpiredLockout()
    #expect(try await !pinAttemptManager.isLockedOut())

    // When
    var results: [AuthenticationResult] = []
    for _ in 1...5 { results.append(try await repository.verifyPin(wrongPin)) }

    // Then - the second lockout is the next step of the ladder
    #expect(results.last == .lockedOut(remainingSeconds: 300))
    #expect(try await pinAttemptManager.getAttemptStatus().totalFailedAttempts == 10)
  }

  @Test("should deny without counting when there is no vault")
  func deniesWithoutVault() async throws {
    // Given - no vault, as on a device that holds nothing of a finished setup

    // When
    let result = try await repository.verifyPin(pin)

    // Then - nothing can be checked, so nothing is counted and nothing is written
    #expect(result == .failure(reason: .systemError))
    #expect(try await failedAttempts() == 0)
    #expect(!FileManager.default.fileExists(atPath: fixture.vaultFile.path))
    #expect(fixture.argon2.calls.isEmpty)
  }

  @Test("should deny without counting when the PIN key is gone")
  func deniesWithoutKey() async throws {
    // Given
    try await setUpVault()
    macKey.loseKey()

    // When
    let result = try await repository.verifyPin(pin)

    // Then - no unlock, no attempt counted, the vault kept for a key that may come back
    #expect(result == .failure(reason: .systemError))
    #expect(try await failedAttempts() == 0)
    #expect(FileManager.default.fileExists(atPath: fixture.vaultFile.path))
  }

  @Test("should deny without counting when the Keychain fails")
  func deniesWhenKeychainFails() async throws {
    // Given
    try await setUpVault()
    macKey.keychainFails = true

    // When
    let result = try await repository.verifyPin(pin)

    // Then
    #expect(result == .failure(reason: .systemError))
    #expect(try await failedAttempts() == 0)
  }

  @Test("should change the PIN by re-wrapping the vault")
  func changesPin() async throws {
    // Given
    try await setUpVault()

    // When
    let changed = try await repository.updatePin(currentPin: pin, newPin: newPin)

    // Then
    #expect(changed == .changed)
    #expect(try await repository.verifyPin(newPin) == .success)
    #expect(try await repository.verifyPin(pin) == .failure(reason: .invalidCredentials))
  }

  @Test("should not change the PIN when the current PIN is wrong")
  func noChangeWithWrongPin() async throws {
    // Given
    try await setUpVault()
    let before = try fixture.bytes()

    // When
    let changed = try await repository.updatePin(currentPin: wrongPin, newPin: newPin)

    // Then
    #expect(changed == .incorrectCurrent)
    #expect(try fixture.bytes() == before)
    #expect(try await failedAttempts() == 1)
  }

  @Test("should count wrong current PINs toward the same lockout and refuse once locked out")
  func wrongCurrentPinsLockOut() async throws {
    // Given
    try await setUpVault()
    let before = try fixture.bytes()

    // When - wrong PINs up to the lockout
    for _ in 1...5 { _ = try await repository.updatePin(currentPin: wrongPin, newPin: newPin) }

    // Then - locked out: even the right current PIN is refused, and the login shows the lockout
    #expect(try await pinAttemptManager.isLockedOut())
    #expect(
      try await repository.updatePin(currentPin: pin, newPin: newPin) == .incorrectCurrent)
    #expect(try fixture.bytes() == before)
    #expect(try await repository.verifyPin(pin) == .lockedOut(remainingSeconds: 60))
  }

  @Test("should reset the attempts when the PIN is changed with the right current PIN")
  func changeResetsAttempts() async throws {
    try await setUpVault()
    _ = try await repository.updatePin(currentPin: wrongPin, newPin: newPin)
    #expect(try await failedAttempts() == 1)

    #expect(try await repository.updatePin(currentPin: pin, newPin: newPin) == .changed)

    #expect(try await failedAttempts() == 0)
  }

  @Test("should refuse to change the PIN when the PIN key is gone")
  func noChangeWithoutKey() async throws {
    // Given
    try await setUpVault()
    let before = try fixture.bytes()
    macKey.loseKey()

    // When / Then
    await #expect(throws: VaultError.unverifiable) {
      try await repository.updatePin(currentPin: pin, newPin: newPin)
    }
    #expect(try fixture.bytes() == before)
  }

  @Test("should count nothing toward the lockout when the vault cannot be checked")
  func unverifiableVaultCountsNothing() async throws {
    // Given - a vault whose PIN key is gone: the PIN cannot be judged right or wrong
    try await setUpVault()
    macKey.loseKey()

    // When - the change is tried more often than the lockout allows
    for _ in 1...6 {
      await #expect(throws: VaultError.unverifiable) {
        try await repository.updatePin(currentPin: wrongPin, newPin: newPin)
      }
    }

    // Then - no attempt was counted and no lockout began
    #expect(try await failedAttempts() == 0)
    #expect(try await pinAttemptManager.getAttemptStatus().totalFailedAttempts == 0)
    #expect(try await !pinAttemptManager.isLockedOut())
  }

  @Test("should not check a guess while an earlier wrong one can still lock the PIN out")
  func lockoutRace() async throws {
    // Given - one wrong PIN short of the lockout
    try await setUpVault()
    for _ in 1...4 {
      _ = try await repository.verifyPin(wrongPin)
    }
    #expect(try await failedAttempts() == 4)

    // When - the right PIN comes in while the fifth wrong one is being checked
    let (fifth, next) = try await race(
      hold: .existing,
      held: { [repository, wrongPin] in try await repository.verifyPin(wrongPin) },
      concurrent: { [repository, pin] in try await repository.verifyPin(pin) }
    )

    // Then - the fifth locked the PIN out, and the next guess met the lockout, unchecked and
    // uncounted (the lockout starts the attempt count again, and keeps the total)
    #expect(fifth == .lockedOut(remainingSeconds: 60))
    #expect(next == .lockedOut(remainingSeconds: 60))
    #expect(try await pinAttemptManager.getAttemptStatus().totalFailedAttempts == 5)
  }

  // MARK: Counted before the check

  @Test("should count the attempt and write it before the vault is asked")
  func countsBeforeTheCheck() async throws {
    try await setUpVault()
    gate.holdNext(.existing)

    let check = Task { [repository, pin] in try await repository.verifyPin(pin) }
    try await gate.awaitHeld()

    // The vault is mid-check: the attempt is already on disk, for a reader in a new process
    let reloaded = PinAttemptManager(
      preferences: SecurePreferences(keychain: keychain), clock: monotonic)
    #expect(try await reloaded.getAttemptStatus().failedAttempts == 1)
    gate.release()
    #expect(try await check.value == .success)
    #expect(try await failedAttempts() == 0)
  }

  @Test("should not check the PIN when the attempt cannot be written")
  func attemptNotWritten() async throws {
    try await setUpVault()
    let derivations = fixture.argon2.calls.count
    keychain.failWrites(with: errSecInteractionNotAllowed)

    let result = try await repository.verifyPin(pin)

    #expect(result == .failure(reason: .systemError))
    #expect(fixture.argon2.calls.count == derivations)
    #expect(keyGate.isCleared)
    keychain.failWrites(with: nil)
    #expect(try await failedAttempts() == 0)
  }

  @Test("should throw on a PIN change when its attempt cannot be written, and not touch the vault")
  func changeAttemptNotWritten() async throws {
    try await setUpVault()
    let before = try fixture.bytes()
    keychain.failWrites(with: errSecInteractionNotAllowed)

    await #expect(throws: VaultError.attemptNotRecorded) {
      try await repository.updatePin(currentPin: pin, newPin: newPin)
    }
    #expect(try fixture.bytes() == before)
  }

  @Test("should give the attempt back when the vault cannot be checked")
  func refundsWhenUnverifiable() async throws {
    try await setUpVault()
    _ = try await repository.verifyPin(wrongPin)
    macKey.keychainFails = true

    _ = try await repository.verifyPin(pin)
    macKey.keychainFails = false

    #expect(try await failedAttempts() == 1)
  }

  // MARK: Duress PIN

  @Test("should set the duress PIN after the current PIN, and say it is set")
  func setsDuress() async throws {
    try await vault.create(pin: pin)
    #expect(try await !repository.isDuressPinSet())

    let result = try await repository.setDuressPin(currentPin: pin, duressPin: duressPin)

    #expect(result == .done)
    #expect(try await repository.isDuressPinSet())
    #expect(try await failedAttempts() == 0)
  }

  @Test("should count a wrong current PIN when setting the duress PIN, and refuse it")
  func setDuressWrongCurrent() async throws {
    try await vault.create(pin: pin)

    let result = try await repository.setDuressPin(currentPin: wrongPin, duressPin: duressPin)

    #expect(result == .incorrectCurrent)
    #expect(try await failedAttempts() == 1)
    #expect(try await !repository.isDuressPinSet())
  }

  @Test(
    "should refuse the duress PIN that is the PIN, or typed another way, and reset the attempts")
  func setDuressRefusals() async throws {
    try await vault.create(pin: pin)
    _ = try await repository.setDuressPin(currentPin: wrongPin, duressPin: duressPin)

    #expect(try await repository.setDuressPin(currentPin: pin, duressPin: pin) == .sameAsPin)
    #expect(try await failedAttempts() == 0)
    #expect(try await repository.setDuressPin(currentPin: pin, duressPin: "abcdef") == .invalid)
    #expect(try await !repository.isDuressPinSet())
  }

  @Test("should refuse a duress change while locked out, before the vault is asked")
  func setDuressLockedOut() async throws {
    try await vault.create(pin: pin)
    for _ in 1...5 {
      _ = try await repository.setDuressPin(currentPin: wrongPin, duressPin: duressPin)
    }
    let derivations = fixture.argon2.calls.count

    #expect(
      try await repository.setDuressPin(currentPin: pin, duressPin: duressPin)
        == .incorrectCurrent)
    #expect(fixture.argon2.calls.count == derivations)
  }

  @Test("should turn the duress PIN off after the current PIN")
  func clearsDuress() async throws {
    try await vault.create(pin: pin)
    _ = try await repository.setDuressPin(currentPin: pin, duressPin: duressPin)

    #expect(try await repository.clearDuressPin(currentPin: pin) == .done)
    #expect(try await !repository.isDuressPinSet())
    #expect(try await repository.clearDuressPin(currentPin: wrongPin) == .incorrectCurrent)
  }

  @Test(
    "should run the duress response for the duress PIN, keep the attempt counted and answer as a wrong PIN"
  )
  func duressUnlock() async throws {
    try await vault.create(pin: pin)
    _ = try await repository.setDuressPin(currentPin: pin, duressPin: duressPin)
    keyGate.close()

    let result = try await repository.verifyPin(duressPin)

    #expect(result == .failure(reason: .invalidCredentials))
    #expect(duress.runs == 1)
    #expect(!FileManager.default.fileExists(atPath: fixture.vaultFile.path))
    #expect(keyGate.isCleared)
    // Counted, neither refunded nor reset, so it looks like a wrong PIN to the end
    #expect(try await failedAttempts() == 1)
  }

  @Test("should log nothing of the duress PIN when it is typed")
  func duressLogsNothing() async throws {
    try await vault.create(pin: pin)
    _ = try await repository.setDuressPin(currentPin: pin, duressPin: duressPin)
    keyGate.close()
    let before = logSink.entries.count + fixture.sink.entries.count

    _ = try await repository.verifyPin(duressPin)

    // Only the lines of any check: the start of it, and none that says what the PIN was
    let written = (logSink.entries + fixture.sink.entries).suffix(
      logSink.entries.count + fixture.sink.entries.count - before)
    #expect(written.allSatisfy { $0.level == .debug })
    for entry in logSink.entries + fixture.sink.entries {
      #expect(!entry.message.contains(duressPin))
      #expect(!entry.message.lowercased().contains("duress"))
    }
  }

  @Test("should finish the duress erase when the caller is cancelled while the vault is checked")
  func duressSurvivesCancellation() async throws {
    try await vault.create(pin: pin)
    _ = try await repository.setDuressPin(currentPin: pin, duressPin: duressPin)
    keyGate.close()
    gate.holdNext(.existing)

    let check = Task { [repository, duressPin] in try await repository.verifyPin(duressPin) }
    try await gate.awaitHeld()
    check.cancel()
    gate.release()
    _ = try? await check.value

    #expect(duress.runs == 1)
    #expect(!FileManager.default.fileExists(atPath: fixture.vaultFile.path))
  }

  @Test(
    "should erase on the duress PIN typed as the current PIN of a change, and refuse the change")
  func duressAsCurrentOfChange() async throws {
    try await vault.create(pin: pin)
    _ = try await repository.setDuressPin(currentPin: pin, duressPin: duressPin)

    let result = try await repository.updatePin(currentPin: duressPin, newPin: newPin)

    #expect(result == .incorrectCurrent)
    #expect(duress.runs == 1)
    #expect(!FileManager.default.fileExists(atPath: fixture.vaultFile.path))
  }

  @Test("should erase on the duress PIN typed as the current PIN of a duress change")
  func duressAsCurrentOfDuressChange() async throws {
    try await vault.create(pin: pin)
    _ = try await repository.setDuressPin(currentPin: pin, duressPin: duressPin)

    #expect(try await repository.clearDuressPin(currentPin: duressPin) == .incorrectCurrent)
    #expect(duress.runs == 1)
  }

  @Test("should say a PIN change turned the duress PIN off")
  func changeClearsDuress() async throws {
    try await vault.create(pin: pin)
    _ = try await repository.setDuressPin(currentPin: pin, duressPin: duressPin)

    #expect(
      try await repository.updatePin(currentPin: pin, newPin: newPin)
        == .changedDuressPinCleared)
    #expect(try await !repository.isDuressPinSet())
  }

  // MARK: iOS

  @Test("reports the attempts with the lockout's state at the time")
  func pinAttemptInfo() async throws {
    // Given
    try await setUpVault()
    var infos = repository.getPinAttemptInfo().makeAsyncIterator()
    let initial = try await infos.next()
    #expect(
      initial
        == PinAttemptInfo(
          failedAttempts: 0, remainingAttempts: 5, isLockedOut: false, remainingLockoutSeconds: 0))

    // When
    _ = try await repository.verifyPin(wrongPin)

    // Then
    let afterOne = try await infos.next()
    #expect(
      afterOne
        == PinAttemptInfo(
          failedAttempts: 1, remainingAttempts: 4, isLockedOut: false, remainingLockoutSeconds: 0))
  }

  @Test("clears a lockout in its last second, keeping the count that lengthens the next one")
  func clearsRunningLockout() async throws {
    // Given - a minute's lockout
    try await setUpVault()
    for _ in 1...5 {
      _ = try await repository.verifyPin(wrongPin)
    }
    #expect(try await pinAttemptManager.isLockedOut())

    // When - cleared with more than its last second left
    try await repository.clearExpiredLockout()

    // Then - it runs on
    #expect(try await repository.verifyPin(pin) == .lockedOut(remainingSeconds: 60))

    // When - cleared in its last second, as the login screen does
    monotonic.advance(by: .seconds(59))
    try await repository.clearExpiredLockout()

    // Then - five more wrong PINs lock the PIN out for five minutes, not one
    for _ in 1...4 {
      #expect(try await repository.verifyPin(wrongPin) == .failure(reason: .invalidCredentials))
    }
    #expect(try await repository.verifyPin(wrongPin) == .lockedOut(remainingSeconds: 300))

    // And a PIN typed once that lockout is cleared in its last second is checked
    monotonic.advance(by: .seconds(299))
    try await repository.clearExpiredLockout()
    #expect(try await repository.verifyPin(pin) == .success)
    #expect(try await pinAttemptManager.getAttemptStatus().record == PinAttemptRecord())
  }

  @Test("answers the stored app lock timeout, or the shipped minute")
  func appLockTimeout() async throws {
    #expect(try repository.getAppLockTimeoutMs() == 60_000)

    try await repository.setAppLockTimeoutMs(300_000)

    #expect(try repository.getAppLockTimeoutMs() == 300_000)
  }

  @Test("reports the device intact unless jailbreak detection fires")
  func deviceIntegrity() async throws {
    #expect(try await repository.isDeviceIntegrityIntact())

    let jailbroken = Self.repository(
      preferences: preferences, pinAttemptManager: pinAttemptManager, keyVault: vault,
      jailbreakProbe: FakeJailbreakProbe(files: ["/Applications/Cydia.app"]),
      integrityProbe: FakeAppIntegrityProbe(), logSink: logSink)
    #expect(try await !jailbroken.isDeviceIntegrityIntact())
  }

  @Test("reports the app intact unless an integrity check fails")
  func appIntegrity() async throws {
    #expect(try await repository.isAppIntegrityIntact())

    let compromised = Self.repository(
      preferences: preferences, pinAttemptManager: pinAttemptManager, keyVault: vault,
      jailbreakProbe: jailbreakProbe,
      integrityProbe: FakeAppIntegrityProbe(images: ["/usr/lib/frida-agent.dylib"]),
      logSink: logSink)
    #expect(try await !compromised.isAppIntegrityIntact())
    #expect(logSink.entries.contains { $0.message == "Failed check: Hooking Frameworks" })
  }

  @Test("logs neither the PIN nor the vault's bytes")
  func logsNoSecrets() async throws {
    // Given
    try await setUpVault()

    // When - a wrong PIN, a right one, a change and a refused change
    _ = try await repository.verifyPin(wrongPin)
    _ = try await repository.verifyPin(pin)
    _ = try await repository.updatePin(currentPin: pin, newPin: newPin)
    _ = try await repository.updatePin(currentPin: pin, newPin: newPin)

    // Then
    let lines = logSink.entries + fixture.sink.entries
    #expect(!lines.isEmpty)
    for entry in lines {
      for secret in [pin, wrongPin, newPin, KeyVault.recordMarker] {
        #expect(!entry.message.contains(secret), "\(entry.message)")
      }
    }
  }

  // MARK: Helpers

  private let pin = "123456"
  private let wrongPin = "654321"
  private let newPin = "246810"
  private let duressPin = "135791"

  /// How long the concurrent call of `race` gets to run to its end.
  private static let settle: Duration = .milliseconds(300)

  private static func repository(
    preferences: SecurePreferences,
    pinAttemptManager: PinAttemptManager,
    keyVault: KeyVault,
    jailbreakProbe: FakeJailbreakProbe,
    integrityProbe: FakeAppIntegrityProbe,
    logSink: RecordingLogSink,
    duress: RecordingDuressResponse = RecordingDuressResponse(),
    presence: (any PresenceConfirming)? = nil
  ) -> SecurityRepositoryImpl {
    let log = NyxLog(.lock, sink: logSink, debugLevelsEnabled: true)
    return SecurityRepositoryImpl(
      preferences: preferences,
      pinAttemptManager: pinAttemptManager,
      jailbreakDetector: JailbreakDetector(probe: jailbreakProbe, log: log),
      appIntegrityChecker: AppIntegrityChecker(
        probe: integrityProbe,
        isDebugBuild: false),
      keyVault: keyVault,
      duressResponse: { duress },
      presence: presence,
      log: log
    )
  }

  /// The repository of this suite with `presence` told of the unlocks.
  private func repository(presence: RecordingPresence) -> SecurityRepositoryImpl {
    Self.repository(
      preferences: preferences, pinAttemptManager: pinAttemptManager, keyVault: vault,
      jailbreakProbe: jailbreakProbe, integrityProbe: FakeAppIntegrityProbe(),
      logSink: logSink, duress: duress, presence: presence)
  }

  // MARK: The presence check

  @Test("an unlock with the real PIN tells the presence check once")
  func pinUnlockConfirmsOnce() async throws {
    try await setUpVault()
    let presence = RecordingPresence()

    #expect(try await repository(presence: presence).verifyPin(pin) == .success)

    #expect(presence.confirms == 1)
  }

  @Test("a wrong PIN and an unverifiable vault tell the presence check nothing")
  func wrongAndUnverifiableConfirmNothing() async throws {
    try await setUpVault()
    let presence = RecordingPresence()
    let repository = repository(presence: presence)

    #expect(try await repository.verifyPin(wrongPin) == .failure(reason: .invalidCredentials))
    #expect(presence.confirms == 0)

    macKey.loseKey()
    #expect(try await repository.verifyPin(pin) == .failure(reason: .systemError))
    #expect(presence.confirms == 0)
  }

  @Test("a duress PIN tells the presence check nothing")
  func duressConfirmsNothing() async throws {
    try await setUpVault()
    let presence = RecordingPresence()
    let repository = repository(presence: presence)
    _ = try await repository.setDuressPin(currentPin: pin, duressPin: duressPin)
    keyGate.close()

    _ = try await repository.verifyPin(duressPin)

    #expect(presence.confirms == 0)
    #expect(duress.runs == 1)
  }

  @Test("a PIN typed after the presence deadline fails the unlock and holds no key")
  func pinAfterTheDeadlineFails() async throws {
    try await setUpVault()
    let presence = RecordingPresence(erases: true)

    let result = try await repository(presence: presence).verifyPin(pin)

    #expect(result == .failure(reason: .invalidCredentials))
    #expect(presence.confirms == 1)
    #expect(keyGate.isCleared)
  }

  /// A vault for `pin`, as PIN setup made it, with the session closed.
  private func setUpVault() async throws {
    try await vault.create(pin: pin)
    keyGate.close()
  }

  private func failedAttempts() async throws -> Int {
    try await pinAttemptManager.getAttemptStatus().failedAttempts
  }

  /// Starts `held` and holds its next `hold` call to the PIN key, then starts `concurrent` and
  /// gives it `settle` to run to its end, then lets `held` go and returns both results.
  ///
  /// With the record lock, `concurrent` waits for `held` the whole time; without it, it runs
  /// through inside the window, and the outcome shows the race. A slow machine can only make the
  /// test miss a missing lock, never fail with it in place.
  private func race<A: Sendable, B: Sendable>(
    hold: GatedPinMacKey.Call,
    held: @escaping @Sendable () async throws -> A,
    concurrent: @escaping @Sendable () async throws -> B
  ) async throws -> (A, B) {
    gate.holdNext(hold)
    let first = Task { try await held() }
    try await gate.awaitHeld()
    let second = Task { try await concurrent() }
    try await Task.sleep(for: Self.settle)
    gate.release()
    return (try await first.value, try await second.value)
  }
}

/// A `DuressResponse` that only counts its runs.
final class RecordingDuressResponse: DuressResponse {
  private let count = OSAllocatedUnfairLock(initialState: 0)

  /// How many times the response ran.
  var runs: Int { count.withLock { $0 } }

  func run() async -> Bool {
    count.withLock { $0 += 1 }
    return true
  }
}

/// A `PresenceConfirming` that counts the unlocks it is told of and answers whether the erase won.
final class RecordingPresence: PresenceConfirming {
  private let count = OSAllocatedUnfairLock(initialState: 0)
  private let erases: Bool

  init(erases: Bool = false) { self.erases = erases }

  var confirms: Int { count.withLock { $0 } }

  func confirm() async -> Bool {
    count.withLock { $0 += 1 }
    return erases
  }
}
