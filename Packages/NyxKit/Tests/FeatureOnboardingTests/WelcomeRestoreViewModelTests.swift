import NyxDomain
import NyxTestSupport
import Testing

@testable import FeatureOnboarding

/// The restore part of Welcome: nyx-android's `WelcomeRestoreViewModelTest`. The note a wiped phone
/// leaves is read when the screen appears, not when the view model is built, so each test that
/// needs it calls `onAppear()`.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct WelcomeRestoreViewModelTests {
  private let startDestination = StubNoParamsUseCase<GetStartDestinationUseCase.Result>(
    GetStartDestinationUseCase.Result(destination: .welcome))
  private let flow = RestoreFlowStore()
  private let erasedNotice = MemoryNotice()
  private let viewModel: WelcomeRestoreViewModel

  init() {
    viewModel = WelcomeRestoreViewModel(
      getStartDestinationUseCase: startDestination, flow: flow, erasedNotice: erasedNotice)
  }

  /// The view model's jobs, less the observer of the notice, which never ends.
  private func finish(_ model: WelcomeRestoreViewModel? = nil) async {
    #expect(await NyxTestSupport.advanceUntilIdle(model ?? viewModel, parkedJobs: 1))
  }

  @Test("the button opens the choice and dismissing closes it")
  func choiceOpensAndCloses() {
    viewModel.onRestoreOrTransferClicked()
    #expect(viewModel.state.showChoice)

    viewModel.onChoiceDismissed()
    #expect(!viewModel.state.showChoice)
  }

  @Test("a chosen mode is remembered and the user goes to the PIN setup first")
  func chosenModeGoesToThePinSetup() async {
    var destinations = viewModel.destinations.stream.makeAsyncIterator()

    viewModel.onModeChosen(.fromTransfer)
    await finish()

    #expect(await destinations.next() == .pinCodeSetUp)
    #expect(flow.mode == .fromTransfer)
    #expect(!viewModel.state.showChoice)
  }

  @Test("on an install that is set up already nothing is remembered and login opens")
  func setUpInstallOpensLogin() async {
    startDestination.stub(GetStartDestinationUseCase.Result(destination: .login))
    var destinations = viewModel.destinations.stream.makeAsyncIterator()

    viewModel.onModeChosen(.fromFile)
    await finish()

    #expect(await destinations.next() == .login)
    #expect(flow.mode == nil)
  }

  @Test("a start destination that cannot be read still goes to the PIN setup")
  func failedCheckGoesToThePinSetup() async {
    startDestination.stub(throwing: TestFailure("store unreadable"))
    var destinations = viewModel.destinations.stream.makeAsyncIterator()

    viewModel.onModeChosen(.fromFile)
    await finish()

    #expect(await destinations.next() == .pinCodeSetUp)
    #expect(flow.mode == .fromFile)
  }

  @Test("over a key vault that cannot be checked no restore starts and nothing is remembered")
  func undecidedCheckStartsNoRestore() async {
    startDestination.stub(
      GetStartDestinationUseCase.Result(destination: .undecided, checkFailed: true))

    viewModel.onModeChosen(.fromFile)
    #expect(await NyxTestSupport.advanceUntilIdle(viewModel))

    #expect(flow.mode == nil)
    #expect(viewModel.error != nil)
    // The next choice checks again, and its destination is the first one sent
    startDestination.stub(GetStartDestinationUseCase.Result(destination: .login))
    var destinations = viewModel.destinations.stream.makeAsyncIterator()
    viewModel.onModeChosen(.fromFile)
    #expect(await destinations.next() == .login)
  }

  @Test("a failed restore leaves its notice until it is dismissed")
  func noticeStaysUntilDismissed() async {
    viewModel.onAppear()
    await finish()

    flow.fail(.backup(.corrupt))
    #expect(await waitUntil { viewModel.notice == .backup(.corrupt) })

    viewModel.onNoticeDismissed()
    #expect(await waitUntil { viewModel.notice == nil })
  }

  @Test("a restart after the phone was erased says so once")
  func erasedPhoneSaysSoOnce() async {
    erasedNotice.mark(.moved)
    viewModel.onAppear()
    await finish()

    #expect(await waitUntil { viewModel.notice == .phoneErased })

    viewModel.onNoticeDismissed()
    #expect(await waitUntil { viewModel.notice == nil })
    let next = WelcomeRestoreViewModel(
      getStartDestinationUseCase: startDestination, flow: flow, erasedNotice: erasedNotice)
    next.onAppear()
    await finish(next)
    #expect(flow.notice == nil, "the note is one-shot")
  }

  @Test("building the view model reads nothing and shows nothing")
  func initializerDoesNothing() async {
    erasedNotice.mark(.moved)
    let model = WelcomeRestoreViewModel(
      getStartDestinationUseCase: startDestination, flow: flow, erasedNotice: erasedNotice)
    await finish(model)

    #expect(flow.notice == nil)
    #expect(erasedNotice.consume() == .moved, "the note is still there")
  }

  @Test("the note is read once however often the screen appears")
  func appearingTwiceReadsOnce() async {
    erasedNotice.mark(.moved)
    viewModel.onAppear()
    await finish()
    #expect(await waitUntil { viewModel.notice == .phoneErased })
    viewModel.onNoticeDismissed()
    #expect(await waitUntil { viewModel.notice == nil })

    erasedNotice.mark(.moved)
    viewModel.onAppear()
    await finish()

    #expect(viewModel.notice == nil)
    #expect(erasedNotice.consume() == .moved)
  }
}
