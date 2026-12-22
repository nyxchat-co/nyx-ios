import NyxDomain
import NyxTestSupport
import Testing

@testable import FeatureLock

/// The login screen over a parked session (`docs/parity.md`, IA2): the spinner alone until the
/// return to the foreground resumes the session or gives the ticket up. Not on Android, whose
/// alarm closes the session at the deadline and parks nothing.
extension LogInViewModelTests {
  @Test("should show the spinner, no PIN pad and no biometric prompt while the session is parked")
  func parkedShowsTheSpinnerOnly() async throws {
    getLockScreenProfileUseCase.stub(.success(profile(biometricsEnabled: true)))
    try await park()

    let viewModel = makeViewModel()
    viewModel.onScreenAppeared()
    await letQueuedWorkRun()

    #expect(viewModel.state.isLoading)
    #expect(!viewModel.state.showPinInput)
    #expect(getLockScreenProfileUseCase.callCount == 0)
    #expect(prepareCount == 0)
  }

  @Test(
    "should ask for the PIN once the ticket is given up, and leave the screens to the app once it resumes",
    arguments: [false, true])
  func afterThePark(resumes: Bool) async throws {
    getLockScreenProfileUseCase.stub(.success(profile(biometricsEnabled: false)))
    try await park()
    let viewModel = makeViewModel()
    viewModel.onScreenAppeared()
    await letQueuedWorkRun()

    if resumes {
      #expect(try await session.manager.resumeParked())
    } else {
      session.manager.onLocked()
    }
    await advanceUntilIdle(viewModel)

    #expect(viewModel.state.showPinInput == !resumes)
    #expect(viewModel.state.isLoading == resumes)
    #expect(getLockScreenProfileUseCase.callCount == (resumes ? 0 : 1))
    #expect(!viewModel.state.loginSuccess)
    expectNoErrors(viewModel)
  }

  @Test(
    "should ask for the PIN when the ticket is given up while a call or a backup holds the close")
  func lockUnderAHeldClose() async throws {
    getLockScreenProfileUseCase.stub(.success(profile(biometricsEnabled: false)))
    try await session.signIn()
    let hold = BackupWorkHold()
    hold.acquire()
    #expect(session.manager.park(closeAfter: hold))
    let viewModel = makeViewModel()
    viewModel.onScreenAppeared()
    await letQueuedWorkRun()

    // The deadline passes while the close is still held: the session is locked, not yet closed
    session.manager.onLocked()
    #expect(await NyxTestSupport.advanceUntilIdle(viewModel, clock: clock))

    #expect(session.manager.isAuthenticated)
    #expect(viewModel.state.showPinInput)
    #expect(!viewModel.state.isLoading)
    hold.release()
    naviaClosing.open()
    await session.settle()
  }

  /// Signs in, then parks the session and lets its close run to the end.
  private func park() async throws {
    try await session.signIn()
    naviaClosing.open()
    #expect(session.manager.park(closeAfter: nil))
    await session.settle()
    #expect(session.manager.isParked)
  }
}
