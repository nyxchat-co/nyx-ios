import NyxDomain
import NyxL10n
import NyxTestSupport
import Observation
import Testing
import os

@testable import FeatureChat

@MainActor
@Suite(.timeLimit(.minutes(1)))
struct MessageReactionsViewModelTests {
  private let react = StubUseCase<ReactToMessageParams, ReactionOutcome>(.set)

  private func viewModel(_ feed: SupportFeed<[MessageReaction]>) -> MessageReactionsViewModel {
    MessageReactionsViewModel(
      conversationId: "c1",
      observeReactionsUseCase: ObserveReactionsUseCase(
        repository: FakeMessageReactionRepository(answer: { _ in feed.stream() })),
      reactToMessageUseCase: react)
  }

  @Test("the chat's reactions follow the store, and the reactors sheet opens and closes")
  func followsTheStore() async {
    let feed = SupportFeed<[MessageReaction]>([])
    let vm = viewModel(feed)
    vm.onAppear()

    let held = [MessageReaction(messageId: "m1", reactorDid: "a", emoji: "👍", at: 1)]
    feed.value = held
    #expect(await waitUntil { vm.reactions == held })

    vm.showReactors("m1")
    #expect(vm.reactorsOf == "m1")
    vm.dismissReactors()
    #expect(vm.reactorsOf == nil)
  }

  @Test("a tap reacts, and a refusal is told")
  func tapReacts() async {
    react.stub(.refused)
    let vm = viewModel(SupportFeed([]))
    let notices = StreamLog(vm.notices)

    vm.react("m1", "👍")
    #expect(await advanceUntilIdle(vm))

    #expect(react.calls == [ReactToMessageParams(messageId: "m1", emoji: "👍")])
    #expect(await notices.waitFor(count: 1))
    #expect(notices.elements == [.messageReactRefused])
  }

  private final class MemoryUsageStore: ReactionUsageStore {
    private let held = OSAllocatedUnfairLock<[ReactionUsage]>(initialState: [])
    func load() throws -> [ReactionUsage] { held.withLock { $0 } }
    func save(_ usage: [ReactionUsage]) throws { held.withLock { $0 = usage } }
  }

  @Test("a redraw that hit the strips cache still follows a reaction taken back")
  func cacheHitKeepsTheDependency() async {
    let feed = SupportFeed<[MessageReaction]>([])
    let vm = viewModel(feed)
    vm.onAppear()
    _ = vm.strips(ownDid: "me")

    let changed = OSAllocatedUnfairLock(initialState: false)
    withObservationTracking {
      _ = vm.strips(ownDid: "me")
    } onChange: {
      changed.withLock { $0 = true }
    }
    feed.value = [MessageReaction(messageId: "m1", reactorDid: "me", emoji: "👍", at: 1)]

    #expect(await waitUntil { changed.withLock { $0 } })
  }

  @Test("a use recorded by one screen survives a later use recorded by another of the same chat")
  func usageSurvivesTheOtherScreen() async {
    let store = MemoryUsageStore()
    func screen() -> MessageReactionsViewModel {
      MessageReactionsViewModel(
        conversationId: "c1",
        observeReactionsUseCase: ObserveReactionsUseCase(
          repository: FakeMessageReactionRepository(answer: { _ in SupportFeed([]).stream() })),
        reactToMessageUseCase: react, usageStore: store)
    }
    let first = screen()
    let second = screen()

    first.react("m1", "🔥")
    #expect(await advanceUntilIdle(first))
    second.react("m1", "👍")
    #expect(await advanceUntilIdle(second))

    #expect(Set(((try? store.load()) ?? []).map(\.emoji)) == ["🔥", "👍"])
  }
}
