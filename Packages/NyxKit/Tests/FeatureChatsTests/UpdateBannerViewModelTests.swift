import Foundation
import NyxDomain
import NyxProtocol
import NyxTestSupport
import Testing
import os

@testable import FeatureChats

/// The chat list's "A new version is available" banner: iOS's own view model tests (Android's
/// `FlexibleUpdateViewModelTest` covers Play's download flow, which iOS does not have).
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct UpdateBannerViewModelTests {
  private static let store = URL(string: "https://apps.apple.com/app/id1")

  private let dismissals = InMemoryUpdateDismissals()
  private let opened = OSAllocatedUnfairLock<[URL]>(initialState: [])

  private func viewModel(
    soft: SoftUpdate?, running: Int = 10, dismissed: Int = 0, storeURL: URL? = store,
    required: AsyncStream<UpdateRequired?> = AsyncStream { $0.finish() }
  ) -> UpdateBannerViewModel {
    dismissals.build = dismissed
    let opened = opened
    return UpdateBannerViewModel(
      observeSoftUpdate: { AsyncStream { $0.yield(soft) } },
      runningBuild: running, storeURL: storeURL,
      openURL: { url in
        opened.withLock { $0.append(url) }
        return true
      },
      dismissals: dismissals, observeUpdateRequired: { required })
  }

  private func observed(_ viewModel: UpdateBannerViewModel) async -> Task<Void, Never> {
    let following = Task { await viewModel.observe() }
    // `observe()` is no job of the view model, so there is no job to wait for: let its two
    // streams hand over what they hold
    for _ in 0..<50 { await Task.yield() }
    return following
  }

  @Test(
    "offers the update only while it is newer than the running build and, if available, than the dismissed one",
    arguments: [
      (soft: SoftUpdate(isUrgent: false, build: 11), dismissed: 0, offered: true),
      (soft: SoftUpdate(isUrgent: false, build: 10), dismissed: 0, offered: false),
      (soft: SoftUpdate(isUrgent: false, build: 11), dismissed: 11, offered: false),
      (soft: SoftUpdate(isUrgent: false, build: 12), dismissed: 11, offered: true),
      (soft: SoftUpdate(isUrgent: true, build: 11), dismissed: 11, offered: true),
      (soft: SoftUpdate(isUrgent: true, build: 10), dismissed: 0, offered: false),
    ])
  func offers(soft: SoftUpdate, dismissed: Int, offered: Bool) async {
    let viewModel = viewModel(soft: soft, dismissed: dismissed)

    let following = await observed(viewModel)

    #expect((viewModel.offer != nil) == offered)
    following.cancel()
  }

  @Test("offers nothing while the mediator names no update")
  func nothingNamed() async {
    let viewModel = viewModel(soft: nil)

    let following = await observed(viewModel)

    #expect(viewModel.offer == nil)
    following.cancel()
  }

  @Test("keeps the banner without a button while the app has no App Store page")
  func noStorePage() async {
    let viewModel = viewModel(soft: SoftUpdate(isUrgent: false, build: 11), storeURL: nil)

    let following = await observed(viewModel)

    #expect(viewModel.offer != nil)
    #expect(!viewModel.hasStorePage)
    viewModel.onUpdateTapped()
    #expect(opened.withLock { $0 }.isEmpty)
    following.cancel()
  }

  @Test("hides the banner while the mediator refuses this build")
  func requiredUpdateWins() async {
    let (required, ask) = AsyncStream.makeStream(of: UpdateRequired?.self)
    let viewModel = viewModel(soft: SoftUpdate(isUrgent: true, build: 11), required: required)
    let following = await observed(viewModel)
    #expect(viewModel.offer != nil)

    ask.yield(UpdateRequired(minClient: 50))
    #expect(await waitUntil { viewModel.offer == nil })

    ask.yield(nil)
    #expect(await waitUntil { viewModel.offer != nil })
    following.cancel()
  }

  @Test("remembers a dismissal of an available update for that build, so only a newer one returns")
  func dismissal() async {
    let viewModel = viewModel(soft: SoftUpdate(isUrgent: false, build: 11))
    let following = await observed(viewModel)

    viewModel.onDismissed()

    #expect(viewModel.offer == nil)
    #expect(dismissals.build == 11)
    let next = self.viewModel(
      soft: SoftUpdate(isUrgent: false, build: 12), dismissed: dismissals.build)
    let nextFollowing = await observed(next)
    #expect(next.offer?.build == 12)
    following.cancel()
    nextFollowing.cancel()
  }

  @Test("an urgent update has no dismissal and is back in a new view model")
  func urgentDoesNotDismiss() async {
    let urgent = SoftUpdate(isUrgent: true, build: 11)
    let viewModel = viewModel(soft: urgent)
    let following = await observed(viewModel)

    viewModel.onDismissed()

    #expect(viewModel.offer == urgent)
    #expect(dismissals.build == 0)
    let next = self.viewModel(soft: urgent)
    let nextFollowing = await observed(next)
    #expect(next.offer == urgent)
    following.cancel()
    nextFollowing.cancel()
  }

  @Test("opens the App Store page from the banner's button")
  func opensTheStore() async throws {
    let viewModel = viewModel(soft: SoftUpdate(isUrgent: false, build: 11))

    viewModel.onUpdateTapped()
    await advanceUntilIdle(viewModel)

    #expect(opened.withLock { $0 } == [try #require(Self.store)])
  }
}

private final class InMemoryUpdateDismissals: UpdateDismissals, @unchecked Sendable {
  var build = 0

  func dismissedBuild() -> Int { build }

  func dismiss(build: Int) { self.build = build }
}
