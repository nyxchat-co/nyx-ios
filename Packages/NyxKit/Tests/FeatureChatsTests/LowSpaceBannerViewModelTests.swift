import NyxDomain
import NyxTestSupport
import Testing

@testable import FeatureChats

/// The "Phone is almost full" banner over the chat list: iOS's own view model tests (Android has
/// none, `docs/parity.md`, Storage).
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct LowSpaceBannerViewModelTests {
  private static let gib: Int64 = 1 << 30
  private static let day: Int64 = 24 * 60 * 60 * 1_000

  private let space = FakeFreeSpace(total: 128 * LowSpaceBannerViewModelTests.gib, free: 50)
  private let settings = InMemoryStorageSettings()
  private let repository = FakeStorageRepository()
  private let clock = FixedClock(now: 100 * LowSpaceBannerViewModelTests.day)

  init() {
    repository.totalsAnswer = StorageTotals(messagesBytes: 1_000, mediaBytes: 2_000, cacheBytes: 30)
  }

  private func makeViewModel() -> LowSpaceBannerViewModel {
    LowSpaceBannerViewModel(
      getBanner: GetLowSpaceBannerUseCase(
        space: space, settings: settings, repository: repository, clock: clock),
      dismissBanner: DismissLowSpaceBannerUseCase(settings: settings, clock: clock))
  }

  private func refreshed() async -> LowSpaceBannerViewModel {
    let viewModel = makeViewModel()
    viewModel.refresh()
    await advanceUntilIdle(viewModel)
    return viewModel
  }

  @Test("should look at nothing until the list asks")
  func looksAtNothingInInit() async {
    let viewModel = makeViewModel()
    await advanceUntilIdle(viewModel)

    #expect(viewModel.banner == nil)
    #expect(repository.totalsReads == 0)
  }

  @Test("should show how much Nyx uses while the phone is almost full")
  func showsBanner() async {
    let viewModel = await refreshed()

    #expect(viewModel.banner == LowSpaceBanner(nyxBytes: 3_030))
  }

  @Test("should show nothing while the phone has room")
  func hasRoom() async {
    space.free = 100 * Self.gib

    let viewModel = await refreshed()

    #expect(viewModel.banner == nil)
    #expect(repository.totalsReads == 0)
  }

  @Test("should drop the banner when the phone has room again")
  func roomAgain() async {
    let viewModel = await refreshed()
    #expect(viewModel.banner != nil)

    space.free = 100 * Self.gib
    viewModel.refresh()
    await advanceUntilIdle(viewModel)

    #expect(viewModel.banner == nil)
  }

  @Test("should hide the banner for 7 days once dismissed")
  func dismisses() async {
    let viewModel = await refreshed()

    viewModel.onDismissed()
    #expect(viewModel.banner == nil)
    #expect(settings.dismissedAt == clock.now)

    viewModel.refresh()
    await advanceUntilIdle(viewModel)
    #expect(viewModel.banner == nil)

    clock.now += 8 * Self.day
    viewModel.refresh()
    await advanceUntilIdle(viewModel)
    #expect(viewModel.banner != nil)
  }

  @Test("should show nothing when the usage cannot be read")
  func readFails() async {
    struct Failure: Error {}
    repository.failure = Failure()

    let viewModel = await refreshed()

    #expect(viewModel.banner == nil)
  }
}
