import NyxDesignSystem
import NyxFoundation
import NyxTestSupport
import Testing

@testable import FeatureSettings
@testable import NyxDomain

/// Settings, Security, Secret code: nyx-android's `HiddenCodeViewModelTest`. The screen opens on
/// the PIN step-up, takes the code twice and saves it; the code is never part of the state.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct HiddenCodeViewModelTests {
  private let isSet = StubNoParamsUseCase(false)
  private let setCode = StubUseCase<SetHiddenCodeUseCase.Params, Void>(())
  private let removeCode = StubNoParamsUseCase<Void>(())
  private let validatePin = StubUseCase<ValidatePinUseCase.Params, ValidatePinUseCase.Result>(
    .success)

  private func makeViewModel() -> HiddenCodeViewModel {
    HiddenCodeViewModel(
      pinStepUp: PinStepUpTesting.stepUp(validate: validatePin), isHiddenCodeSet: isSet,
      setHiddenCode: setCode, removeHiddenCode: removeCode)
  }

  /// A view model whose PIN passed.
  private func unlockedViewModel() async -> HiddenCodeViewModel {
    let viewModel = makeViewModel()
    viewModel.onScreenAppeared()
    _ = await PinStepUpTesting.pass(viewModel.stepUp)
    _ = await waitUntil { viewModel.state.unlocked }
    return viewModel
  }

  @Test("should show nothing and read nothing until the PIN passes")
  func lockedUntilPin() async {
    let viewModel = makeViewModel()

    viewModel.onScreenAppeared()
    #expect(await PinStepUpTesting.wait(until: { viewModel.stepUp.state != nil }))

    #expect(!viewModel.state.unlocked)
    #expect(isSet.callCount == 0)
  }

  @Test("should unlock once the PIN passes, saying whether a code is set")
  func unlocksAfterPin() async {
    isSet.stub(true)
    let viewModel = await unlockedViewModel()

    #expect(viewModel.state.unlocked)
    #expect(viewModel.state.isSet)
  }

  @Test("should unlock as not set when the read of the code fails")
  func unlocksWhenReadFails() async {
    isSet.stub(throwing: AppError.generalError())
    let viewModel = await unlockedViewModel()

    #expect(viewModel.state.unlocked)
    #expect(!viewModel.state.isSet)
  }

  @Test("should ask the PIN once, however often the screen appears")
  func asksOnce() async {
    let viewModel = makeViewModel()

    viewModel.onScreenAppeared()
    viewModel.onScreenAppeared()
    _ = await PinStepUpTesting.pass(viewModel.stepUp)
    _ = await waitUntil { viewModel.state.unlocked }

    #expect(isSet.callCount == 1)
  }

  @Test("should close the screen when the PIN prompt is closed")
  func pinDismissedCloses() async {
    let viewModel = makeViewModel()
    let log = HiddenCodeEventLog(viewModel)
    viewModel.onScreenAppeared()
    #expect(await PinStepUpTesting.wait(until: { viewModel.stepUp.state != nil }))

    viewModel.stepUp.dismiss()

    #expect(await log.waitFor(count: 1))
    #expect(log.events == [.close])
    #expect(!viewModel.state.unlocked)
  }

  @Test("should save a valid, repeated code and close the screen")
  func savesTheCode() async {
    let viewModel = await unlockedViewModel()
    let log = HiddenCodeEventLog(viewModel)

    viewModel.onSubmit("4829", repeat: "4829")

    #expect(await log.waitFor(count: 1))
    #expect(setCode.calls == [.init(code: "4829")])
    #expect(log.events == [.close])
  }

  @Test("should remove a code that is set and close the screen, and fail visibly when it cannot")
  func removesTheCode() async {
    isSet.stub(true)
    removeCode.stub(throwing: AppError.generalError())
    let viewModel = await unlockedViewModel()

    viewModel.onRemoveConfirmed()
    #expect(await waitUntil { viewModel.state.error == .removeFailed })
    #expect(!viewModel.state.isSaving)

    removeCode.stub(())
    let log = HiddenCodeEventLog(viewModel)
    viewModel.onRemoveConfirmed()
    #expect(await log.waitFor(count: 1))
    #expect(log.events == [.close])
  }

  @Test("should refuse a code that is not four to eight digits, and save nothing")
  func invalidCode() async {
    let viewModel = await unlockedViewModel()

    for code in ["", "123", "123456789", "12a4", "12 34"] {
      viewModel.onSubmit(code, repeat: code)
      #expect(viewModel.state.error == .invalid)
    }

    #expect(setCode.calls.isEmpty)
    #expect(!viewModel.state.isSaving)
  }

  @Test("should refuse a second entry that differs, and then accept the right pair")
  func mismatch() async {
    let viewModel = await unlockedViewModel()
    let log = HiddenCodeEventLog(viewModel)

    viewModel.onSubmit("4829", repeat: "4830")
    #expect(viewModel.state.error == .mismatch)
    #expect(setCode.calls.isEmpty)

    viewModel.onSubmit("4829", repeat: "4829")
    #expect(await log.waitFor(count: 1))
    #expect(setCode.calls.count == 1)
    #expect(viewModel.state.error == nil)
  }

  @Test("should say the save failed, and let the user try again")
  func saveFails() async {
    setCode.stub(throwing: AppError.generalError())
    let viewModel = await unlockedViewModel()

    viewModel.onSubmit("4829", repeat: "4829")
    #expect(await waitUntil { viewModel.state.error == .failed })

    #expect(!viewModel.state.isSaving)
    setCode.stub(())
    let log = HiddenCodeEventLog(viewModel)
    viewModel.onSubmit("4829", repeat: "4829")
    #expect(await log.waitFor(count: 1))
  }

  @Test("should take no code before the PIN passed")
  func lockedTakesNoCode() async {
    let viewModel = makeViewModel()

    viewModel.onSubmit("4829", repeat: "4829")
    await advanceUntilIdle(viewModel)

    #expect(setCode.calls.isEmpty)
    #expect(viewModel.state.error == nil)
  }

  @Test("should keep the code out of the state and the log text of the params")
  func codeStaysOutOfDescriptions() {
    let params = SetHiddenCodeUseCase.Params(code: "4829", hide: ["secret-id"])

    #expect(!"\(params)".contains("4829"))
    #expect(!"\(params)".contains("secret-id"))
    #expect(!"\(HiddenCodeUiState(unlocked: true, isSet: true))".contains("4829"))
  }
}

/// Every event the secret code screen sends, in order.
@MainActor
final class HiddenCodeEventLog {
  private(set) var events: [HiddenCodeEvent] = []

  init(_ viewModel: HiddenCodeViewModel) {
    let stream = viewModel.events
    Task { @MainActor in
      for await event in stream { self.events.append(event) }
    }
  }

  func waitFor(count: Int) async -> Bool {
    await waitUntil { events.count >= count }
  }
}
