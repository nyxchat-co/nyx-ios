import NyxDesignSystem
import NyxDomain
import NyxL10n
import NyxTestSupport
import SwiftUI
import Testing
import ViewInspector

@testable import FeatureChat

@MainActor
@Suite(.timeLimit(.minutes(1)))
struct ChatViewerReactionsTests {
  private struct BarHost: View {
    let bar: AnyView
    var body: some View { bar }
  }

  @Test("a pick in the viewer's bar reacts to its message as a pick in the chat does")
  func pickReacts() async throws {
    let react = StubUseCase<ReactToMessageParams, ReactionOutcome>(.set)
    let viewModel = MessageReactionsViewModel(
      conversationId: "c1",
      observeReactionsUseCase: ObserveReactionsUseCase(
        repository: FakeMessageReactionRepository(answer: { _ in SupportFeed([]).stream() })),
      reactToMessageUseCase: react)
    let emoji = try #require(viewModel.quickBar.first)
    let host = BarHost(
      bar: ChatViewerReactions(reactions: viewModel)
        .bar(messageId: "m1", ownDid: nil, onMore: {}))
    let label = L10n.string(.messageReactWith, emoji)

    try host.inspect().find(
      ViewType.Button.self, where: { try $0.accessibilityLabel().string() == label }
    ).tap()

    #expect(await advanceUntilIdle(viewModel))
    #expect(react.calls == [ReactToMessageParams(messageId: "m1", emoji: emoji)])
  }

  @Test("a refused reaction in the viewer is shown as a notice")
  func refusalIsShown() async throws {
    let react = StubUseCase<ReactToMessageParams, ReactionOutcome>(.refused)
    let viewModel = MessageReactionsViewModel(
      conversationId: "c1",
      observeReactionsUseCase: ObserveReactionsUseCase(
        repository: FakeMessageReactionRepository(answer: { _ in SupportFeed([]).stream() })),
      reactToMessageUseCase: react)
    let notifier = InAppNotifier(announce: { _ in })
    let task = Task { await showNotices(of: viewModel, in: notifier) }
    defer { task.cancel() }

    for _ in 0..<50 { await Task.yield() }
    viewModel.react("m1", "👍")

    #expect(await waitUntil { notifier.current != nil })
  }
}
