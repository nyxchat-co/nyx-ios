import NyxDomain
import NyxTestSupport
import Testing

@testable import NyxAppCore

/// nyx-android's `MainViewModelTest`. Android's `WhileSubscribed` runs the unread stream while a
/// collector runs; here `collectUnreadCount()` is that collector, which the main screen's task
/// runs.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct MainViewModelTests {
  let clearer = RecordingIncomingNotificationsClearer()

  @Test("should start at zero before the unread stream emits")
  func startsAtZero() async {
    // A stream that never produces a value.
    let (stream, _) = AsyncThrowingStream.makeStream(of: Int.self)
    let viewModel = viewModel(stream)

    let collector = Task { await viewModel.collectUnreadCount() }
    await settle()

    #expect(viewModel.unreadCount == 0)
    collector.cancel()
  }

  @Test("should expose the latest unread count while collected")
  func latestWhileCollected() async {
    let (stream, source) = AsyncThrowingStream.makeStream(of: Int.self)
    let viewModel = viewModel(stream)
    let collector = Task { await viewModel.collectUnreadCount() }
    source.yield(0)

    source.yield(7)

    #expect(await waitUntil { viewModel.unreadCount == 7 })
    collector.cancel()
  }

  @Test("should fall back to zero when the unread stream fails")
  func zeroOnFailure() async {
    // The database read blows up rather than emitting.
    let (stream, source) = AsyncThrowingStream.makeStream(of: Int.self)
    let viewModel = viewModel(stream)
    let collector = Task { await viewModel.collectUnreadCount() }
    source.yield(3)
    #expect(await waitUntil { viewModel.unreadCount == 3 })

    source.finish(throwing: TestFailure("database unavailable"))
    await collector.value

    // A wrong badge, not a crash.
    #expect(viewModel.unreadCount == 0)
  }

  @Test("should surface the unread count once the stream emits")
  func surfacesCount() async {
    let viewModel = viewModel(TestStreams.of(42))

    await viewModel.collectUnreadCount()

    #expect(viewModel.unreadCount == 42)
  }

  private static let chatKinds: Set<NotificationKind> = [
    .chat, .connection, .message, .reaction, .missedGroupCall,
  ]

  @Test(
    "should clear the chat, connection and reaction notifications each time the chat list is shown")
  func clearsChatKinds() {
    let viewModel = viewModel(TestStreams.of(0))
    #expect(clearer.cleared.isEmpty)

    // The Chats tab is shown, then shown again after a conversation.
    viewModel.onTabShown(.chats)
    viewModel.onTabShown(.chats)

    // The whistle and the call notifications stay: the chat list shows neither.
    #expect(clearer.cleared == [Self.chatKinds, Self.chatKinds])
  }

  @Test("should clear the whistle notification when the Whistles tab is shown")
  func clearsWhistle() {
    let viewModel = viewModel(TestStreams.of(0))

    viewModel.onTabShown(.whistles)

    #expect(clearer.cleared == [[.whistle]])
  }

  @Test("should clear the call notifications when the Calls tab is shown")
  func clearsCalls() {
    let viewModel = viewModel(TestStreams.of(0))

    viewModel.onTabShown(.calls)

    #expect(clearer.cleared == [[.missedCall, .callEnded]])
  }

  @Test("should clear nothing on the Settings tab")
  func clearsNothingInSettings() {
    let viewModel = viewModel(TestStreams.of(0))

    viewModel.onTabShown(.settings)

    #expect(clearer.cleared.isEmpty)
  }

  private func viewModel(_ unread: AsyncThrowingStream<Int, any Error>) -> MainViewModel {
    return MainViewModel(
      observeUnreadCount: StubNoParamsSyncUseCase(unread),
      clearIncomingNotifications: ClearIncomingNotificationsUseCase(clearer: clearer))
  }
}

/// nyx-android's `NavigationViewModelTest`.
@MainActor
struct NavigationViewModelTests {
  let getStartDestination = StubNoParamsUseCase(
    GetStartDestinationUseCase.Result(destination: .welcome))
  let setupStates = SetupStates()
  let protectedData = FakeProtectedData()

  @Test("a launch on a locked phone decides nothing, and the unlock opens at login")
  func lockedLaunchThenUnlock() async {
    protectedData.change(available: false)
    getStartDestination.stub(GetStartDestinationUseCase.Result(destination: .login))
    let viewModel = viewModel()

    viewModel.start()
    viewModel.sceneBecameActive()
    await advanceUntilIdle(viewModel)
    #expect(viewModel.startDestination == nil)
    #expect(getStartDestination.callCount == 0)

    protectedData.change(available: true)
    await advanceUntilIdle(viewModel)
    #expect(viewModel.startDestination == Destinations.login)
    #expect(setupStates.values == [true])
  }

  @Test(
    "an undecided check settles on nothing, and the unlock or the foreground runs it again",
    arguments: [true, false])
  func undecidedCheckRunsAgain(byUnlock: Bool) async {
    // The phone is locking: the protected data still reads available
    getStartDestination.stub(
      GetStartDestinationUseCase.Result(destination: .undecided, checkFailed: true))
    let viewModel = viewModel()
    viewModel.start()
    await advanceUntilIdle(viewModel)
    #expect(viewModel.startDestination == nil)
    #expect(setupStates.values.isEmpty)

    getStartDestination.stub(GetStartDestinationUseCase.Result(destination: .login))
    if byUnlock {
      protectedData.change(available: true)
    } else {
      viewModel.sceneBecameActive()
    }
    await advanceUntilIdle(viewModel)

    #expect(viewModel.startDestination == Destinations.login)
  }

  @Test("a check that stays undecided on an open phone fails after its retry, until one decides")
  func undecidedTwiceFails() async {
    let clock = TestClock()
    getStartDestination.stub(
      GetStartDestinationUseCase.Result(destination: .undecided, checkFailed: true))
    let viewModel = viewModel(clock: clock)
    viewModel.start()
    await runCurrent(viewModel, clock: clock)
    #expect(clock.sleeperCount == 0, "in the background nothing is retried or shown")

    for _ in 0..<2 {
      viewModel.sceneBecameActive()
      await runCurrent(viewModel, clock: clock)
      #expect(!viewModel.startFailed, "the retry has not run")
    }

    clock.advance(by: NavigationViewModel.retryDelay)
    await advanceUntilIdle(viewModel)
    #expect(viewModel.startFailed)
    #expect(viewModel.startDestination == nil)

    getStartDestination.stub(GetStartDestinationUseCase.Result(destination: .login))
    viewModel.sceneBecameActive()
    await advanceUntilIdle(viewModel)
    #expect(!viewModel.startFailed)
    #expect(viewModel.startDestination == Destinations.login)
  }

  @Test("a phone that locks takes the failure back, and the unlock starts over")
  func lockTakesTheFailureBack() async {
    let clock = TestClock()
    getStartDestination.stub(
      GetStartDestinationUseCase.Result(destination: .undecided, checkFailed: true))
    let viewModel = viewModel(clock: clock)
    viewModel.start()
    viewModel.sceneBecameActive()
    await advanceUntilIdle(viewModel, clock: clock)
    #expect(viewModel.startFailed)

    protectedData.change(available: false)
    #expect(!viewModel.startFailed)

    protectedData.change(available: true)
    await runCurrent(viewModel, clock: clock)
    #expect(!viewModel.startFailed)
    await advanceUntilIdle(viewModel, clock: clock)
    #expect(viewModel.startFailed)
  }

  @Test("finished setup opens at login and marks setup complete")
  func finishedSetup() async {
    getStartDestination.stub(GetStartDestinationUseCase.Result(destination: .login))
    let viewModel = viewModel()

    viewModel.start()
    await advanceUntilIdle(viewModel)

    #expect(viewModel.startDestination == Destinations.login)
    #expect(setupStates.values == [true])
  }

  @Test("unfinished setup opens at welcome and marks setup incomplete")
  func unfinishedSetup() async {
    getStartDestination.stub(GetStartDestinationUseCase.Result(destination: .welcome))
    let viewModel = viewModel()

    viewModel.start()
    await advanceUntilIdle(viewModel)

    #expect(viewModel.startDestination == Destinations.welcome)
    #expect(viewModel.hasNoAccount)
    #expect(setupStates.values == [false])
  }

  @Test("failed start check opens at welcome and leaves the setup flag alone")
  func failedCheck() async {
    // An error without a message: only checkFailed marks it.
    getStartDestination.stub(
      GetStartDestinationUseCase.Result(destination: .welcome, error: nil, checkFailed: true))
    let viewModel = viewModel()

    viewModel.start()
    await advanceUntilIdle(viewModel)

    #expect(viewModel.startDestination == Destinations.welcome)
    #expect(!viewModel.hasNoAccount)
    #expect(setupStates.values.isEmpty)
  }

  @Test("a lost setup flag over a committed vault opens at login and marks setup complete")
  func lostFlagCommittedVault() async {
    // The check failed to read the flag, and the committed vault says the setup finished
    getStartDestination.stub(
      GetStartDestinationUseCase.Result(destination: .login, error: nil, checkFailed: true))
    let viewModel = viewModel()

    viewModel.start()
    await advanceUntilIdle(viewModel)

    #expect(viewModel.startDestination == Destinations.login)
    #expect(setupStates.values == [true])
  }

  @Test("start destination stays unset until the check answers")
  func unsetUntilAnswered() {
    getStartDestination.stub(GetStartDestinationUseCase.Result(destination: .login))

    // Started, but the launched check has not run yet.
    let viewModel = viewModel()
    viewModel.start()

    // The root keeps waiting rather than flashing a default route.
    #expect(viewModel.startDestination == nil)
    #expect(setupStates.values.isEmpty)
  }

  private func viewModel(clock: TestClock = TestClock()) -> NavigationViewModel {
    let setupStates = setupStates
    return NavigationViewModel(
      getStartDestination: getStartDestination, protectedData: protectedData,
      setSetupCompletedState: { setupStates.values.append($0) }, clock: clock)
  }

  /// The values handed to `setSetupCompletedState`.
  @MainActor
  final class SetupStates {
    var values: [Bool] = []
  }
}
