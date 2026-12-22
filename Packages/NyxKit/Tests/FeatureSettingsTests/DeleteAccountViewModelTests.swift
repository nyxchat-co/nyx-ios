import NyxDesignSystem
import NyxFoundation
import NyxTestSupport
import Testing
import os

@testable import FeatureSettings
@testable import NyxDomain

/// Settings, Delete account: nyx-android's `DeleteAccountViewModelTest`. Nothing is deleted before
/// the confirmation and a right PIN; a failure offers a retry and an erase of this phone only.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct DeleteAccountViewModelTests {
  private final class Channel: AccountCloseChannel {
    let timeline: Timeline
    let answers: OSAllocatedUnfairLock<Bool>

    init(_ timeline: Timeline, answers: Bool = true) {
      self.timeline = timeline
      self.answers = OSAllocatedUnfairLock(initialState: answers)
    }

    func connect() async -> Bool { true }

    func sendPage(_ dids: [String], last: Bool) async -> Bool {
      timeline.record("frame")
      return answers.withLock { $0 }
    }

    func expectClose(_ expected: Bool) {}

    func stopAdvertising(_ stopped: Bool) {}
  }

  private let timeline = Timeline()
  private let channel: Channel
  private let validatePin = StubUseCase<ValidatePinUseCase.Params, ValidatePinUseCase.Result>(
    .success)

  init() { channel = Channel(timeline) }

  private func makeViewModel(wipeThrows: Bool = false) -> DeleteAccountViewModel {
    let timeline = timeline
    let channel = channel
    return DeleteAccountViewModel(
      deleteAccount: {
        DeleteAccountUseCase(
          inviteRepository: FakeInviteRepository(),
          mediatorRoutingRepository: FakeMediatorRoutingRepository(),
          mailboxRegistry: FakeMailboxRegistry(), channel: channel,
          retire: {
            timeline.record("wipe")
            if wipeThrows { throw TestFailure("db") }
          })
      },
      pinStepUp: PinStepUpTesting.stepUp(validate: validatePin))
  }

  @Test("the button asks first and runs nothing")
  func buttonAsksFirst() {
    let viewModel = makeViewModel()

    viewModel.onDeleteClicked()

    #expect(viewModel.state.confirming)
    #expect(viewModel.stepUp.state == nil)
    #expect(timeline.events.isEmpty)
  }

  @Test("a confirmed delete runs only after the right PIN")
  func runsAfterTheRightPin() async {
    let viewModel = makeViewModel()

    viewModel.onDeleteClicked()
    viewModel.onConfirmed()
    #expect(!viewModel.state.confirming)
    #expect(viewModel.stepUp.state != nil)
    #expect(timeline.events.isEmpty)

    _ = await PinStepUpTesting.pass(viewModel.stepUp)
    _ = await PinStepUpTesting.wait { timeline.events.contains("wipe") }

    #expect(timeline.events == ["frame", "wipe"])
  }

  @Test("dismissing the confirmation or the PIN prompt deletes nothing")
  func dismissingDeletesNothing() async {
    let viewModel = makeViewModel()

    viewModel.onDeleteClicked()
    viewModel.onConfirmDismissed()
    viewModel.onDeleteClicked()
    viewModel.onConfirmed()
    viewModel.stepUp.dismiss()

    #expect(timeline.events.isEmpty)
    #expect(viewModel.state == DeleteAccountUiState(confirming: false))
  }

  @Test("a failed delete shows the failure and Try again runs it again")
  func failedDeleteCanBeRetried() async {
    channel.answers.withLock { $0 = false }
    let viewModel = makeViewModel()
    viewModel.onConfirmed()
    _ = await PinStepUpTesting.pass(viewModel.stepUp)
    _ = await PinStepUpTesting.wait { viewModel.state.failed }
    #expect(viewModel.state.failed)
    #expect(!viewModel.state.working)
    #expect(!timeline.events.contains("wipe"))

    channel.answers.withLock { $0 = true }
    viewModel.onRetry()
    _ = await PinStepUpTesting.wait { timeline.events.contains("wipe") }

    #expect(timeline.events.last == "wipe")
  }

  @Test("Erase this phone only wipes without the server call")
  func eraseOnlyWipesWithoutAFrame() async {
    let viewModel = makeViewModel()

    viewModel.onEraseOnly()
    _ = await PinStepUpTesting.wait { timeline.events.contains("wipe") }

    #expect(timeline.events == ["wipe"])
  }

  @Test("a wipe that failed after the server delete offers only Erase this phone only")
  func wipeFailureOffersOnlyEraseOnly() async {
    let viewModel = makeViewModel(wipeThrows: true)
    viewModel.onConfirmed()
    _ = await PinStepUpTesting.pass(viewModel.stepUp)
    _ = await PinStepUpTesting.wait { viewModel.state.wipeFailed }

    #expect(viewModel.state.wipeFailed)
    #expect(!viewModel.state.failed)
    #expect(!viewModel.state.working)
  }
}
