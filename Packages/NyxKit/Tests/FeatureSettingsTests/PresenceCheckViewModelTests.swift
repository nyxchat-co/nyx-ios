import NyxDesignSystem
import NyxFoundation
import NyxTestSupport
import Testing
import os

@testable import FeatureSettings
@testable import NyxDomain

/// Settings, Security, Presence check: nyx-android's `PresenceCheckViewModelTest`. Turning the check
/// on and off each need the PIN; a PIN that is wrong, or a duress
/// PIN (which the PIN check answers as wrong), changes nothing; a state that cannot be written is
/// told to the user.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct PresenceCheckViewModelTests {
  private final class Store: PresenceStateStore {
    let box = OSAllocatedUnfairLock<PresenceState?>(initialState: nil)
    let failSaves = OSAllocatedUnfairLock(initialState: false)
    func current() -> PresenceState? { box.withLock { $0 } }
    func save(_ state: PresenceState) -> Bool {
      if failSaves.withLock({ $0 }) { return false }
      box.withLock { $0 = state }
      return true
    }
    func delete() -> Bool {
      box.withLock { $0 = nil }
      return true
    }
  }

  private struct Clock: PresenceClock {
    func now() -> PresenceNow { PresenceNow(elapsedMs: 5_000, boot: "1", wallMs: 5_000_000) }
  }

  private struct Scheduler: PresenceScheduler {
    func apply(_ plan: PresencePlan) {}
    func cancel() {}
  }

  private struct Vault: VaultDestroyer {
    func destroy() async {}
  }

  private struct Duress: DuressResponse {
    func run() async -> Bool { true }
  }

  private struct Session: SessionLocking {
    func onLocked() -> Bool { false }
    func awaitLockClose() async {}
  }

  private let store = Store()
  private let validatePin = StubUseCase<ValidatePinUseCase.Params, ValidatePinUseCase.Result>(
    .success)

  private func makeViewModel() -> PresenceCheckViewModel {
    let check = PresenceCheck(
      store: store, clock: Clock(), scheduler: Scheduler(), vault: { Vault() },
      duress: { Duress() }, sessionLock: { Session() })
    return PresenceCheckViewModel(
      presenceCheck: check, pinStepUp: PinStepUpTesting.stepUp(validate: validatePin),
      notificationsEnabled: { true })
  }

  private func turnedOn(_ interval: PresenceInterval = .days3) async -> PresenceCheckViewModel {
    let viewModel = makeViewModel()
    viewModel.onIntervalPicked(interval)
    viewModel.onEnableConfirmed()
    _ = await PinStepUpTesting.pass(viewModel.stepUp)
    return viewModel
  }

  @Test("turning on opens the picker and does not enable yet")
  func toggleOnOpensThePicker() {
    let viewModel = makeViewModel()

    viewModel.onToggle(true)

    #expect(viewModel.state.showEnableDialog)
    #expect(viewModel.stepUp.state == nil)
    #expect(store.current() == nil)
  }

  @Test("confirming a picked interval enables it after the PIN")
  func confirmEnablesAfterThePin() async {
    let viewModel = makeViewModel()

    viewModel.onToggle(true)
    viewModel.onIntervalPicked(.days30)
    viewModel.onEnableConfirmed()
    #expect(!viewModel.state.showEnableDialog)
    #expect(await PinStepUpTesting.wait(until: { viewModel.stepUp.state != nil }))
    #expect(store.current() == nil, "nothing is written while the PIN is asked")

    _ = await PinStepUpTesting.pass(viewModel.stepUp)

    #expect(store.current()?.intervalMs == PresenceInterval.days30.millis)
    #expect(viewModel.state.enabled)
  }

  @Test("dismissing the picker leaves the check off")
  func dismissLeavesItOff() {
    let viewModel = makeViewModel()

    viewModel.onToggle(true)
    viewModel.onEnableDismissed()

    #expect(!viewModel.state.showEnableDialog)
    #expect(!viewModel.state.enabled)
    #expect(viewModel.stepUp.state == nil)
    #expect(store.current() == nil)
  }

  @Test("turning off needs the PIN")
  func disableNeedsThePin() async {
    let viewModel = await turnedOn()

    viewModel.onToggle(false)
    #expect(await PinStepUpTesting.wait(until: { viewModel.stepUp.state != nil }))
    #expect(store.current() != nil)

    _ = await PinStepUpTesting.pass(viewModel.stepUp)

    #expect(store.current() == nil)
    #expect(!viewModel.state.enabled)
  }

  @Test("a wrong PIN, which is also what a duress PIN is answered as, changes nothing")
  func wrongPinChangesNothing() async {
    let viewModel = await turnedOn()
    validatePin.stub(.invalidPin)

    viewModel.onToggle(false)
    #expect(await PinStepUpTesting.wait(until: { viewModel.stepUp.state != nil }))
    for digit in PinStepUpTesting.pin { viewModel.stepUp.onDigitPressed(String(digit)) }
    _ = await PinStepUpTesting.wait(until: { viewModel.stepUp.state?.error != nil })

    #expect(store.current()?.enabled == true)
    #expect(viewModel.state.enabled)
  }

  @Test("a check that cannot be written is told to the user and changes nothing")
  func failedWriteIsTold() async {
    let viewModel = makeViewModel()
    store.failSaves.withLock { $0 = true }
    viewModel.onEnableConfirmed()

    _ = await PinStepUpTesting.pass(viewModel.stepUp)

    #expect(viewModel.state.saveFailures == 1)
    #expect(!viewModel.state.enabled)
    #expect(store.current() == nil)
  }
}
