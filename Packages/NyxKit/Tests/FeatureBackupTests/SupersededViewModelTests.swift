import NyxDomain
import NyxFoundation
import NyxTestSupport
import Testing

@testable import FeatureBackup

/// nyx-android's `SupersededViewModelTest`. The Hilt `Provider<RetireDeviceUseCase>` is a closure,
/// and the use case is the real one over fakes that count the wipes.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct SupersededViewModelTests {
  private final class Teardown: SessionTeardown {
    @MainActor func onLogout() async throws {}
  }

  private final class Wipe: DeviceWipe {
    private let timeline: Timeline
    private let failures: Replies<Bool>

    init(_ timeline: Timeline, failures: Replies<Bool>) {
      self.timeline = timeline
      self.failures = failures
    }

    func wipe() async throws {
      timeline.record("wipe")
      if failures.next() { throw TestFailure("disk") }
    }
  }

  private struct Notice: ErasedNoticeStore {
    func mark(_ notice: ErasedNotice) {}
    func consume() -> ErasedNotice? { nil }
  }

  private struct Routing: ErasedPhoneRouting {
    let timeline: Timeline
    func routeToWelcome() { timeline.record("route") }
  }

  private let timeline = Timeline()
  private let flag = FakeSuperseded()
  private let viewModel: SupersededViewModel

  init() {
    let timeline = timeline
    // The first wipe fails, any after it works: Android's "a failed erase can be tried again".
    let failures = Replies(true, false)
    flag.markSuperseded()
    viewModel = SupersededViewModel(
      observeSuperseded: ObserveAccountSupersededUseCase(repository: flag),
      retireDevice: {
        RetireDeviceUseCase(
          teardown: Teardown(), disconnectWebSocket: StubNoParamsUseCase(.success(())),
          wipe: Wipe(timeline, failures: failures), erasedNotice: Notice(),
          routing: Routing(timeline: timeline))
      })
  }

  private func finish() async {
    #expect(await NyxTestSupport.advanceUntilIdle(viewModel))
  }

  @Test("the screen follows the persistent flag")
  func followsThePersistentFlag() async {
    let observer = Task { await viewModel.observe() }
    #expect(await waitUntil { viewModel.isSuperseded })
    observer.cancel()
  }

  @Test("nothing starts before the screen asks")
  func nothingStartsInTheInitializer() {
    #expect(!viewModel.isSuperseded)
    #expect(timeline.events.isEmpty)
  }

  @Test("the button asks first and erases nothing")
  func buttonAsksFirst() async {
    viewModel.onEraseClicked()
    await finish()

    #expect(viewModel.state.confirming)
    #expect(timeline.events.isEmpty)
  }

  @Test("dismissing the question erases nothing and closes it")
  func dismissingErasesNothing() async {
    viewModel.onEraseClicked()
    viewModel.onEraseDismissed()
    await finish()

    #expect(!viewModel.state.confirming)
    #expect(timeline.events.isEmpty)
  }

  @Test("confirming erases the phone")
  func confirmingErases() async {
    viewModel.onEraseClicked()
    viewModel.onEraseConfirmed()
    #expect(viewModel.state.isErasing)
    await finish()

    #expect(timeline.events.first == "wipe")
  }

  @Test("a second confirmation while erasing does nothing")
  func secondConfirmationDoesNothing() async {
    viewModel.onEraseConfirmed()
    viewModel.onEraseConfirmed()
    await finish()

    #expect(timeline.events.filter { $0 == "wipe" }.count == 1)
  }

  @Test("a failed erase can be tried again")
  func failedEraseCanBeTriedAgain() async {
    viewModel.onEraseConfirmed()
    await finish()
    #expect(viewModel.state.eraseFailed)
    #expect(!viewModel.state.isErasing)
    #expect(!timeline.events.contains("route"))

    viewModel.onEraseClicked()
    viewModel.onEraseConfirmed()
    await finish()

    #expect(timeline.events == ["wipe", "wipe", "route"])
  }

  @Test("an erase that works routes to Welcome and clears the screen's state")
  func successRoutesToWelcome() async {
    viewModel.onEraseConfirmed()
    await finish()
    viewModel.onEraseConfirmed()
    await finish()

    #expect(timeline.events.last == "route")
    #expect(viewModel.state == SupersededUiState())
  }
}
