import NyxDesignSystem
import NyxDomain
import NyxL10n
import NyxTestSupport
import SwiftUI
import Testing
import ViewInspector

@testable import FeatureChats
@testable import NyxDesignSystem

/// "Share to" read through its view tree, which `ShareToNyxUITests` read on the simulator: the
/// title and the conversations that can take the share, the pick that hands the share over, and
/// Back, which drops it. The screen is driven through the real `ShareTargetViewModel` over a
/// `PendingShareStore`; no test boots the app. The share extension and the system's share sheet
/// that starts it are another process: only a full app run, with the share staged in the app
/// group, shows the hand-over from them, and the shared line in the chat's composer is read in
/// `SharedInComposerTests` (FeatureChat).
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct ShareTargetScreenTests {
  private let store = PendingShareStore()
  private let shared = SharedContent(text: "Shared from a UI test")

  private func conversation(_ id: String, _ name: String) -> Conversation {
    Conversation(
      id: id, name: name, participants: [], lastMessage: nil, unreadCount: 0, isPinned: false,
      createdAt: 0, updatedAt: 0, type: .group, status: .active, avatarUrl: nil)
  }

  private func screen(_ conversations: Conversation...) async -> (
    ShareTargetScreen, ShareTargetViewModel
  ) {
    store.offer(shared)
    let viewModel = shareTargetViewModel(
      StubNoParamsUseCase<AsyncThrowingStream<[Conversation], any Error>>(
        answer: { TestStreams.of(conversations) }), store: store)
    viewModel.onAppear()
    await advanceUntilIdle(viewModel)
    return (ShareTargetScreen(viewModel: viewModel, onEvent: { _ in }), viewModel)
  }

  @Test("should show Share to over the conversations that can take the share")
  func titleAndTargets() async throws {
    let (view, _) = await screen(conversation("a", "Share Target"), conversation("b", "Family"))

    let tree = try view.inspect()

    _ = try tree.find(text: L10n.string(.shareTargetTitle))
    _ = try tree.find(text: "Share Target")
    _ = try tree.find(text: "Family")
  }

  @Test("should hand the share to the picked conversation and open its chat in place of the list")
  func pickHandsTheShareOver() async throws {
    let (view, viewModel) = await screen(conversation("a", "Share Target"))
    var sent = viewModel.events.makeAsyncIterator()

    // The first row is the note to self; the conversation is the second
    try view.inspect().findAll(ChatItem.self)[1].hStack().callOnTapGesture()

    #expect(await sent.next() == .openChat(conversationId: "a"))
    #expect(store.claim("a") == shared, "the chat gets the share for its composer")
  }

  @Test("should offer the button for the chats picked, and no tap on a whistle meanwhile")
  func selectionShowsItsButton() async throws {
    let (_, viewModel) = await screen(conversation("a", "Family"), conversation("b", "Work"))
    let tree = { (state: ShareTargetUiState) in
      try ShareTargetContent(
        state: state, onQueryChange: { _ in }, onTargetClick: { _ in }, onCancel: {}
      ).inspect()
    }
    #expect(throws: (any Error).self) { try tree(viewModel.state).find(GlassButton.self) }
    var state = viewModel.state
    state.targets.whistles = [
      Conversation(
        id: "w", name: "Org", participants: [], lastMessage: nil, unreadCount: 0, isPinned: false,
        createdAt: 0, updatedAt: 0, type: .whistle, status: .active, avatarUrl: nil)
    ]

    state.selectedIds = ["a"]
    _ = try tree(state).find(text: L10n.string(.contactExistsOpenChat))
    state.selectedIds = ["a", "b"]
    _ = try tree(state).find(text: L10n.plural(.forwardSendTo, count: 2))

    let whistle = try #require(
      try tree(state).findAll(ChatItem.self).last?.actualView())
    #expect(whistle.onLongPress == nil, "a whistle is never picked")
    let dimmed = try tree(state).findAll(ChatItem.self).filter { $0.isDisabled() }
    #expect(dimmed.count == 1)
  }

  @Test("should drop the share, and leave, when Back is tapped")
  func backDropsTheShare() async throws {
    let (view, viewModel) = await screen(conversation("a", "Share Target"))
    var sent = viewModel.events.makeAsyncIterator()
    let back = try view.inspect().find(
      ViewType.Button.self,
      where: { button in
        (try? button.labelView().find(
          NyxIconView.self, where: { try $0.actualView().label == L10n.string(.contentDescBack) }
        )) != nil
      })

    try back.tap()

    #expect(await sent.next() == .navigateBack)
    #expect(!store.chooseTarget(shared, "a"), "nothing waits for a target any more")
    #expect(store.claim("a") == nil)
  }
}
