import NyxDomain
import NyxTestSupport
import Testing

@testable import FeatureChat

/// What reporting a chat does to the chat: "also block" goes through the same use case as Block.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct ChatViewModelReportTests {
  private let fixture = ChatFixture()
  private let id = ChatFixture.conversationId

  private func chat() async -> ChatViewModel {
    fixture.stubConversation(ChatFixture.didConversation())
    fixture.stubMessages([ChatFixture.didMessage(id: "own", senderId: ChatFixture.ownDid)])
    return await fixture.loadedViewModel()
  }

  @Test("Report opens the sheet in place of the menu")
  func opensTheSheet() async {
    let vm = await chat()
    vm.state.showChatMenu = true

    vm.onReportClicked()

    #expect(vm.state.showReportSheet)
    #expect(!vm.state.showChatMenu)
  }

  @Test("also block calls the block use case")
  func alsoBlockBlocks() async {
    let vm = await chat()

    vm.onReportBlock()

    #expect(
      await waitUntil {
        fixture.messageRepository.calls.contains(
          .setConversationBlocked(conversationId: id, blocked: true))
      })
  }
}
