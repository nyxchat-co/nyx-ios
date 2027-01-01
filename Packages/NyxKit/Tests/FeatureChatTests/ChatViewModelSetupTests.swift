import Foundation
import NyxDomain
import NyxProtocol
import NyxTestSupport
import Testing

@testable import FeatureChat

/// A chat a linked device cannot write in yet: a line in place of the composer, and the draft kept
/// for when the composer comes back.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct ChatViewModelSetupTests {
  private let fixture = ChatFixture()

  init() {
    fixture.chatSetup = AsyncStream<ChatSetup?>.makeStream()
  }

  private func chat(_ edit: (inout Conversation) -> Void = { _ in }) async -> ChatViewModel {
    var conversation = ChatFixture.didConversation()
    edit(&conversation)
    fixture.stubConversation(conversation)
    fixture.stubMessages([ChatFixture.didMessage(id: "own", senderId: ChatFixture.ownDid)])
    return await fixture.loadedViewModel()
  }

  private func says(_ setup: ChatSetup?, to vm: ChatViewModel) async {
    fixture.chatSetup?.continuation.yield(setup)
    #expect(await waitUntil { vm.state.chatSetup == setup })
  }

  private var draftWrites: [FakeMessageRepository.Call] {
    fixture.messageRepository.calls.filter {
      if case .setConversationDraft = $0 { true } else { false }
    }
  }

  @Test(
    "the line stands where the composer did, nothing is sent or retried, and the draft comes back",
    arguments: [
      (ChatSetup.notSetUp, ChatStatusBannerContent.chatNotSetUp),
      (.beingSetUp, .chatBeingSetUp),
    ])
  func noComposer(setup: ChatSetup, banner: ChatStatusBannerContent) async {
    let vm = await chat { $0.draftText = "half typed" }

    await says(setup, to: vm)

    #expect(ChatStatusBannerContent(state: vm.state) == banner)
    #expect(!vm.state.showsComposer)
    #expect(!vm.state.canSendMessage)
    #expect(!vm.state.canReply)
    #expect(!vm.state.canRetrySend)
    vm.flushDraft()
    #expect(draftWrites.isEmpty)

    await says(nil, to: vm)

    #expect(ChatStatusBannerContent(state: vm.state) == nil)
    #expect(vm.state.showsComposer)
    #expect(vm.state.messageInput == "half typed")
    #expect(draftWrites.isEmpty)
  }

  @Test("a chat that was not set up as it opened takes its draft once it is")
  func draftComesWhenSetUp() async {
    var conversation = ChatFixture.didConversation()
    conversation.draftText = "half typed"
    let rows = AsyncThrowingStream<Conversation?, any Error>.makeStream()
    fixture.getConversationById.stub(answer: { _ in rows.stream })
    fixture.stubMessages([])
    let vm = fixture.makeViewModel()
    vm.onAppear()
    await says(.notSetUp, to: vm)
    rows.continuation.yield(conversation)
    #expect(await waitUntil { vm.state.conversation != nil })
    #expect(vm.state.messageInput == "")

    await says(nil, to: vm)

    #expect(vm.state.messageInput == "half typed")
    #expect(draftWrites.isEmpty)
  }

  @Test("a share into a chat that is not set up is handed back, and no draft is touched")
  func shareHandedBack() async {
    let vm = await chat { $0.draftText = "half typed" }
    await says(.notSetUp, to: vm)
    var handedBack: [SharedContent] = []
    vm.handBackShare = { handedBack.append($0) }
    var said = vm.transientMessages.makeAsyncIterator()
    let shared = SharedContent(media: ["nyx-pick://image-1"], text: "look")

    vm.onSharedIn(shared)

    #expect(await said.next() == .linkedChatNotSetUp)
    #expect(handedBack == [shared])
    #expect(vm.state.pendingAttachments.isEmpty)
    await says(nil, to: vm)
    #expect(vm.state.messageInput == "half typed")
    #expect(draftWrites.isEmpty)
  }

  @Test("a blocked contact's chat says it is blocked, not that it is not set up")
  func blockedSaysNothing() async {
    let vm = await chat { $0.blocked = true }

    await says(.notSetUp, to: vm)

    #expect(ChatStatusBannerContent(state: vm.state) == nil)
  }
}
