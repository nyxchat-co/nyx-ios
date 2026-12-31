import Foundation
import LocalAuthentication
import NyxDomain
import NyxFoundation
import NyxTestSupport
import Security
import Testing

@testable import NyxSecurity

/// `BiometricVaultImpl`: the biometric flag of the vault file, the Keychain item of
/// `KeychainBiometricKeyStore` and the prompt, over a real `KeyVault` and `KeyGate`, the Keychain
/// of `RecordingItemCalls` and a prompt that answers what the test says. Ported from nyx-android's
/// `KeyVaultTest` and `KeyVaultCommitTest` cases about the biometric block, with the Keychain
/// item in place of the Keystore-wrapped block in the file.
///
/// The Android cases are `a biometric block opens the same keys with no PIN, and survives a PIN
/// change`, `adding the biometric block needs no PIN and leaves the PIN unlock working`, `a
/// biometric block cannot be added when the gate holds no keys` and `removing the biometric block
/// clears it and deletes its key, and the PIN still opens the vault` (its item here).
///
/// Not ported, as there is no biometric cipher and no block in the vault file:
/// - the two `Cipher` cases of `KeyVaultTest` (a cipher that fails the verification, and the
///   enrolment from a cipher the prompt unlocked);
/// - the block-bytes cases (the layout of the wrapped block), which `KeychainBiometricKeyStoreTests`
///   covers as the item's attributes.
@Suite(.timeLimit(.minutes(1)))
struct BiometricVaultImplTests {
  private let fixture = KeyVaultFixture()
  private let calls = RecordingItemCalls()
  private let sink = RecordingLogSink()
  private let prompt = StubPrompt()

  private var store: KeychainBiometricKeyStore {
    KeychainBiometricKeyStore(
      accessGroup: "ABCDE12345.com.nyx.nyxchat", backend: .accessControl, items: calls,
      log: sink.log(.keys))
  }

  private var biometrics: BiometricVaultImpl {
    BiometricVaultImpl(
      keyVault: fixture.vault, keyGate: fixture.keyGate, store: store, prompting: prompt,
      log: sink.log(.keys))
  }

  /// A vault with a PIN, the keys in the gate.
  private func setUpVault() async throws {
    try await fixture.vault.create(pin: KeyVaultFixture.pin)
  }

  // MARK: - Enrolling

  @Test("adding the biometric block needs no PIN and leaves the PIN unlock working")
  func enrolWritesTheBlockAndTheFlag() async throws {
    try await setUpVault()
    let keys = try fixture.gateKeys()

    // No PIN is given: the item is written from the keys the gate holds, and the flag is set
    try await biometrics.enrol()

    #expect(store.read(context: LAContext()).block == Data(keys))
    #expect(try fixture.decoded().header.hasBiometricBlock)
    #expect(await biometrics.hasBlock())
    fixture.keyGate.close()
    #expect(try await fixture.vault.unlockWithPin(KeyVaultFixture.pin) == .opened)
    #expect(try fixture.gateKeys() == keys)
  }

  @Test("a biometric block cannot be added when the gate holds no keys")
  func enrolNeedsKeys() async throws {
    await #expect(throws: KeyGateNoKeysError.self) { try await biometrics.enrol() }

    #expect(calls.adds.isEmpty)
    #expect(await !biometrics.hasBlock())
  }

  @Test("a Keychain that refuses the item leaves the flag off")
  func refusedItemLeavesNoFlag() async throws {
    try await setUpVault()
    calls.refuseAll(with: errSecInteractionNotAllowed)

    await #expect(throws: KeychainError.self) { try await biometrics.enrol() }

    #expect(try !fixture.decoded().header.hasBiometricBlock)
  }

  @Test("a flag that cannot be set removes the item again")
  func failedFlagRemovesTheItem() async throws {
    // Given - keys in the gate and no vault file, so the flag has nothing to be set on
    fixture.keyGate.load(.testKeys())

    // When
    await #expect(throws: VaultError.noVault) { try await biometrics.enrol() }

    // Then
    #expect(store.presence() == .absent)
    #expect(await !biometrics.hasBlock())
  }

  @Test("enrolling again replaces the item")
  func enrolTwice() async throws {
    try await setUpVault()

    try await biometrics.enrol()
    try await biometrics.enrol()

    #expect(calls.adds.count == 2)
    #expect(store.read(context: LAContext()).block == Data(try fixture.gateKeys()))
  }

  // MARK: - One prompt at a time

  @Test("a new prompt takes the one before it down, so two are never up")
  func oneRaisedPrompt() async throws {
    try await setUpVault()
    try await biometrics.enrol()
    prompt.stayUp()
    let biometrics = biometrics
    let prompt = prompt

    let first = Task { await biometrics.prepareUnlock(reason: "r", cancelTitle: "c") }
    #expect(await waitUntil { prompt.calls.count == 1 })
    let second = Task { await biometrics.prepareUnlock(reason: "r", cancelTitle: "c") }
    #expect(await waitUntil { prompt.calls.count == 2 })

    guard case .cancelled = await first.value else {
      Issue.record("the first prompt was not taken down")
      return
    }
    #expect(prompt.mostUp == 1)
    second.cancel()
    _ = await second.value
  }

  @Test("a caller that gives up takes its prompt down")
  func abandonedPrompt() async throws {
    try await setUpVault()
    try await biometrics.enrol()
    prompt.stayUp()
    let biometrics = biometrics
    let prompt = prompt

    let asked = Task { await biometrics.prepareUnlock(reason: "r", cancelTitle: "c") }
    #expect(await waitUntil { prompt.calls.count == 1 })
    asked.cancel()

    guard case .cancelled = await asked.value else {
      Issue.record("the prompt was not taken down")
      return
    }
    #expect(prompt.up == 0)
  }

  // MARK: - hasBlock and prepareUnlock

  @Test("hasBlock is the flag alone, whatever the Keychain holds")
  func hasBlockIsTheFlag() async throws {
    try await setUpVault()
    #expect(await !biometrics.hasBlock())

    // The item without the flag, as a vault restored without it
    try store.write(Data(try fixture.gateKeys()))
    #expect(await !biometrics.hasBlock())

    // Both
    try await fixture.vault.setBiometricFlag(true)
    #expect(await biometrics.hasBlock())

    // The flag without the item, as a restored device or a changed biometric set: still a block,
    // so the login reaches prepareUnlock and sees the invalidation
    try store.delete()
    #expect(await biometrics.hasBlock())
    guard case .invalidated = await biometrics.prepareUnlock(reason: "r", cancelTitle: "c") else {
      Issue.record("expected invalidated")
      return
    }
    #expect(prompt.calls.isEmpty)
  }

  @Test("prepareUnlock with no flag is unavailable and raises no prompt")
  func noFlagNoPrompt() async throws {
    try await setUpVault()

    guard case .unavailable = await biometrics.prepareUnlock(reason: "r", cancelTitle: "c") else {
      Issue.record("expected unavailable")
      return
    }
    #expect(prompt.calls.isEmpty)
  }

  @Test("prepareUnlock with the flag and no item is an invalidation, with no prompt")
  func droppedItemIsInvalidated() async throws {
    try await setUpVault()
    try await biometrics.enrol()
    try store.delete()

    guard case .invalidated = await biometrics.prepareUnlock(reason: "r", cancelTitle: "c") else {
      Issue.record("expected invalidated")
      return
    }
    #expect(prompt.calls.isEmpty)
  }

  @Test("prepareUnlock that cannot ask the Keychain is unavailable, not an invalidation")
  func failedPresenceIsUnavailable() async throws {
    try await setUpVault()
    try await biometrics.enrol()
    calls.refuseAll(with: errSecNotAvailable)

    guard case .unavailable = await biometrics.prepareUnlock(reason: "r", cancelTitle: "c") else {
      Issue.record("expected unavailable")
      return
    }
    #expect(prompt.calls.isEmpty)
    #expect(try fixture.decoded().header.hasBiometricBlock, "the flag stays on")
  }

  @Test("prepareUnlock passes the reason and the cancel title to the prompt")
  func promptTexts() async throws {
    try await setUpVault()
    try await biometrics.enrol()
    prompt.answer(.cancelled)

    _ = await biometrics.prepareUnlock(reason: "Unlock Nyx", cancelTitle: "Use PIN")

    #expect(prompt.calls == [StubPrompt.Call(reason: "Unlock Nyx", cancelTitle: "Use PIN")])
  }

  @Test("prepareUnlock gives what the prompt gave")
  func promptOutcomes() async throws {
    try await setUpVault()
    try await biometrics.enrol()

    prompt.answer(.cancelled)
    guard case .cancelled = await biometrics.prepareUnlock(reason: "r", cancelTitle: "c") else {
      Issue.record("expected cancelled")
      return
    }

    prompt.answer(.unavailable(LAError(.biometryLockout)))
    guard case .unavailable = await biometrics.prepareUnlock(reason: "r", cancelTitle: "c") else {
      Issue.record("expected unavailable")
      return
    }

    prompt.answer(.authenticated(KeychainBiometricGrant(context: LAContext())))
    guard case .ready = await biometrics.prepareUnlock(reason: "r", cancelTitle: "c") else {
      Issue.record("expected ready")
      return
    }
  }

  @Test(
    "a refusal may pass unless only the person can lift it",
    arguments: [
      (LAError.Code.notInteractive, true), (.invalidContext, true),
      (.biometryLockout, false), (.biometryNotAvailable, false),
      (.biometryNotEnrolled, false), (.passcodeNotSet, false),
    ])
  func refusalsThatPass(code: LAError.Code, mayPass: Bool) async throws {
    try await setUpVault()
    try await biometrics.enrol()
    prompt.answer(.unavailable(LAError(code)))

    guard
      case .unavailable(let passes) = await biometrics.prepareUnlock(reason: "r", cancelTitle: "c")
    else {
      Issue.record("expected unavailable")
      return
    }
    #expect(passes == mayPass)
  }

  @Test(
    "a release build logs a refusal by the type of the system's error alone",
    arguments: [false, true])
  func refusalLine(isDebug: Bool) async throws {
    try await setUpVault()
    try await biometrics.enrol()
    prompt.answer(.unavailable(LAError(.biometryLockout)))
    let lines = RecordingLogSink()
    let vault = BiometricVaultImpl(
      keyVault: fixture.vault, keyGate: fixture.keyGate, store: store, prompting: prompt,
      log: NyxLog(.keys, sink: lines, debugLevelsEnabled: isDebug))

    _ = await vault.prepareUnlock(reason: "r", cancelTitle: "c")

    let code = "Biometric prompt refused with code \(LAError.Code.biometryLockout.rawValue)"
    #expect(
      lines.messages
        == ["Biometric unlock could not be prepared: LAError"] + (isDebug ? [code] : []))
  }

  @Test("a caller that has given up raises no prompt and takes down none")
  func givenUpCaller() async throws {
    try await setUpVault()
    try await biometrics.enrol()
    prompt.stayUp()
    let biometrics = biometrics
    let prompt = prompt
    #expect(await !biometrics.isPrompting())
    let first = Task { await biometrics.prepareUnlock(reason: "r", cancelTitle: "c") }
    #expect(await waitUntil { prompt.calls.count == 1 })

    let given = Task {
      withUnsafeCurrentTask { $0?.cancel() }
      return await biometrics.prepareUnlock(reason: "r", cancelTitle: "c")
    }
    guard case .cancelled = await given.value else {
      Issue.record("expected cancelled")
      return
    }

    #expect(prompt.calls.count == 1)
    #expect(prompt.up == 1)
    first.cancel()
    _ = await first.value
  }

  // MARK: - Unlocking

  @Test("unlock loads the keys into the gate without opening it")
  func unlockLoadsTheKeys() async throws {
    try await setUpVault()
    let keys = try fixture.gateKeys()
    try await biometrics.enrol()
    fixture.keyGate.close()
    #expect(!fixture.keyGate.holdsKeys)

    let result = await biometrics.unlock(KeychainBiometricGrant(context: LAContext()))

    #expect(result == .success)
    #expect(fixture.keyGate.holdsKeys)
    #expect(!fixture.keyGate.isOpen, "the session's start opens the gate, not the unlock")
    #expect(try fixture.gateKeys() == keys)
  }

  @Test("unlock zeroes the key block the Keychain returned")
  func unlockWipesTheBlockItRead() async throws {
    try await setUpVault()
    let keys = try fixture.gateKeys()
    // The block of the Keychain's answer, which the test keeps by reference
    let answer = CFDataCreateMutable(nil, keys.count)!
    keys.withUnsafeBufferPointer { CFDataAppendBytes(answer, $0.baseAddress, keys.count) }
    calls.answerReadsWith(answer)
    #expect(CFDataGetLength(answer) == keys.count)

    let result = await biometrics.unlock(KeychainBiometricGrant(context: LAContext()))

    #expect(result == .success)
    #expect(try fixture.gateKeys() == keys, "the gate got a copy that was not wiped")
    let remaining = Data(bytes: CFDataGetBytePtr(answer), count: CFDataGetLength(answer))
    #expect(remaining == Data(repeating: 0, count: keys.count))
  }

  @Test("a biometric unlock tells the presence check once; one that fails tells it nothing")
  func unlockConfirmsPresenceOnce() async throws {
    try await setUpVault()
    try await biometrics.enrol()
    fixture.keyGate.close()
    let presence = RecordingPresence()
    let vault = BiometricVaultImpl(
      keyVault: fixture.vault, keyGate: fixture.keyGate, store: store, prompting: prompt,
      presence: presence, log: sink.log(.keys))

    #expect(await vault.unlock(KeychainBiometricGrant(context: LAContext())) == .success)
    #expect(presence.confirms == 1)

    fixture.keyGate.close()
    try store.delete()
    #expect(await vault.unlock(KeychainBiometricGrant(context: LAContext())) == .invalidated)
    #expect(presence.confirms == 1)
  }

  @Test("a biometric unlock after the presence deadline fails and closes the key gate")
  func unlockAfterTheDeadlineFailsAndHoldsNoKey() async throws {
    try await setUpVault()
    try await biometrics.enrol()
    fixture.keyGate.close()
    let vault = BiometricVaultImpl(
      keyVault: fixture.vault, keyGate: fixture.keyGate, store: store, prompting: prompt,
      presence: RecordingPresence(erases: true), log: sink.log(.keys))

    let result = await vault.unlock(KeychainBiometricGrant(context: LAContext()))

    #expect(result == .error)
    #expect(!fixture.keyGate.holdsKeys)
  }

  @Test("unlock of a dropped item is an invalidation, and loads nothing")
  func unlockOfADroppedItem() async throws {
    try await setUpVault()
    try await biometrics.enrol()
    fixture.keyGate.close()
    try store.delete()

    let result = await biometrics.unlock(KeychainBiometricGrant(context: LAContext()))

    #expect(result == .invalidated)
    #expect(!fixture.keyGate.holdsKeys)
  }

  @Test("unlock that the Keychain fails is an error, not an invalidation")
  func unlockKeychainError() async throws {
    try await setUpVault()
    try await biometrics.enrol()
    fixture.keyGate.close()
    calls.refuseAll(with: errSecInteractionNotAllowed)

    let result = await biometrics.unlock(KeychainBiometricGrant(context: LAContext()))

    #expect(result == .error)
    #expect(!fixture.keyGate.holdsKeys)
  }

  @Test("unlock of a block of the wrong size is an error")
  func unlockWrongSize() async throws {
    try await setUpVault()
    try await biometrics.enrol()
    fixture.keyGate.close()
    try store.write(Data(repeating: 1, count: 10))

    let result = await biometrics.unlock(KeychainBiometricGrant(context: LAContext()))

    #expect(result == .error)
    #expect(!fixture.keyGate.holdsKeys)
  }

  @Test("unlock with a grant of another kind is an error, and reads nothing")
  func unlockForeignGrant() async throws {
    try await setUpVault()
    try await biometrics.enrol()
    fixture.keyGate.close()
    let readsBefore = calls.reads.count

    let result = await biometrics.unlock(ForeignGrant())

    #expect(result == .error)
    #expect(calls.reads.count == readsBefore)
  }

  // MARK: - Removing and changing the PIN

  @Test(
    "removing the biometric block clears it and deletes its item, and the PIN still opens the vault"
  )
  func removeBlock() async throws {
    try await setUpVault()
    try await biometrics.enrol()

    try await biometrics.removeBlock()
    fixture.keyGate.close()
    #expect(try await fixture.vault.unlockWithPin(KeyVaultFixture.pin) == .opened)

    #expect(try !fixture.decoded().header.hasBiometricBlock)
    #expect(store.presence() == .absent)
    #expect(await !biometrics.hasBlock())
  }

  @Test("removeBlock when the Keychain refuses throws, with the flag already off")
  func removeBlockRefused() async throws {
    try await setUpVault()
    try await biometrics.enrol()
    calls.refuseAll(with: errSecInteractionNotAllowed)

    await #expect(throws: KeychainError.self) { try await biometrics.removeBlock() }

    #expect(
      try !fixture.decoded().header.hasBiometricBlock,
      "no unlock offers an item that is on its way out")
  }

  @Test("a biometric block opens the same keys with no PIN, and survives a PIN change")
  func pinChangeKeepsTheBlock() async throws {
    try await setUpVault()
    let keys = try fixture.gateKeys()
    try await biometrics.enrol()

    #expect(
      try await fixture.vault.rewrapPin(currentPin: KeyVaultFixture.pin, newPin: "246810")
        == .done(duressCleared: false))
    fixture.keyGate.close()

    #expect(await biometrics.hasBlock())
    #expect(await biometrics.unlock(KeychainBiometricGrant(context: LAContext())) == .success)
    #expect(try fixture.gateKeys() == keys)
  }

  // MARK: - Logs

  @Test("no line of any outcome carries the keys")
  func logsNoSecrets() async throws {
    try await setUpVault()
    let keys = try fixture.gateKeys()
    try await biometrics.enrol()
    fixture.keyGate.close()
    _ = await biometrics.unlock(ForeignGrant())
    calls.refuseAll(with: errSecInteractionNotAllowed)
    _ = await biometrics.unlock(KeychainBiometricGrant(context: LAContext()))
    _ = await biometrics.prepareUnlock(reason: "r", cancelTitle: "c")

    let lines = sink.entries
    #expect(!lines.isEmpty)
    let hex = keys.map { String(format: "%02x", $0) }.joined()
    for line in lines {
      #expect(!line.message.contains(hex))
      #expect(!line.message.contains(KeyVaultFixture.pin))
    }
  }
}

/// A prompt that answers what the test says, and records what it was asked.
final class StubPrompt: BiometricPrompting, @unchecked Sendable {
  struct Call: Equatable, Sendable {
    let reason: String
    let cancelTitle: String
  }

  private let lock = NSLock()
  // Guarded by `lock`.
  private var next = BiometricPromptResult.unavailable(LAError(.notInteractive))
  private var recorded: [Call] = []
  private var staysUp = false
  private var upNow = 0
  private var upAtMost = 0
  private var takenDownCount = 0

  var calls: [Call] { lock.withLock { recorded } }
  var up: Int { lock.withLock { upNow } }
  var mostUp: Int { lock.withLock { upAtMost } }
  /// The prompts that were taken down while up.
  var takenDown: Int { lock.withLock { takenDownCount } }

  /// Every prompt from now on stays up until its task is cancelled, as the system's does until
  /// the person answers.
  func stayUp() { lock.withLock { staysUp = true } }

  func answer(_ result: BiometricPromptResult) {
    lock.withLock { next = result }
  }

  func prompt(reason: String, cancelTitle: String) async -> BiometricPromptResult {
    let stays = lock.withLock {
      recorded.append(Call(reason: reason, cancelTitle: cancelTitle))
      upNow += 1
      upAtMost = max(upAtMost, upNow)
      return staysUp
    }
    defer { lock.withLock { upNow -= 1 } }
    if stays {
      // The test's own end of a prompt that nobody takes down
      do {
        try await Task.sleep(for: .seconds(20))
      } catch {
        lock.withLock { takenDownCount += 1 }
      }
    }
    return lock.withLock { next }
  }
}

private struct ForeignGrant: BiometricUnlockGrant {}

extension KeychainBiometricKeyStore.ReadResult {
  /// The key block of a read that found it.
  fileprivate var block: Data? {
    if case .keys(let block) = self { block.withUnsafeBytes { Data($0) } } else { nil }
  }
}
