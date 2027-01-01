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
      (.settingUp, .chatSettingUp),
      (.waitingForMain, .chatFinishOnPhone),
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

  /// A chat on a device that can ask for it where `asks` says so.
  private func chat(
    asking asks: StubChatSetups, _ edit: (inout Conversation) -> Void = { _ in }
  ) async -> ChatViewModel {
    let vm = await chat(edit)
    vm.chatAsks = ObserveChatSetupUseCase(directory: asks)
    return vm
  }

  private nonisolated static let openings: [(ChatSetup, Bool, Bool)] = [
    (.notSetUp, true, true), (.notSetUp, false, true), (.beingSetUp, true, true),
    (.beingSetUp, false, false), (.settingUp, true, false), (.waitingForMain, true, false),
  ]

  @Test(
    "the word on a chat that is not set up comes up by itself at its opening", arguments: openings)
  func comesUpByItself(setup: ChatSetup, offered: Bool, shows: Bool) async {
    let asks = StubChatSetups()
    asks.offers = offered
    let vm = await chat(asking: asks)

    await says(setup, to: vm)
    // A later reading is taken only once the first one is done with
    await says(setup == .waitingForMain ? .beingSetUp : .waitingForMain, to: vm)

    #expect(vm.state.showChatSetup == shows)
    #expect(vm.state.canAskForChat == offered)
  }

  @Test("once closed the word does not come up by itself again, and the menu still opens it")
  func explainedOnce() async {
    let asks = StubChatSetups()
    asks.offers = true
    let vm = await chat(asking: asks)
    await says(.notSetUp, to: vm)
    #expect(await waitUntil { vm.state.showChatSetup })
    #expect(ChatStatusBannerContent(state: vm.state) == .chatUseHere)
    vm.onChatSetupClosed()
    #expect(!vm.state.showChatSetup)
    #expect(await waitUntil { asks.offeredChats.contains(ChatFixture.didConversation().id) })
    #expect(asks.asked.isEmpty)

    // A stream has one reader: the chat opened again reads its own
    fixture.chatSetup = AsyncStream<ChatSetup?>.makeStream()
    let again = await chat(asking: asks)
    await says(.notSetUp, to: again)
    await says(.beingSetUp, to: again)
    #expect(!again.state.showChatSetup)

    again.onChatSetupRequested()
    #expect(again.state.showChatSetup)
  }

  @Test("the word with no offer comes up once, and the offer still once when it can be made")
  func explanationAndOfferApart() async {
    let asks = StubChatSetups()
    // A stream has one reader: the chat opened again reads its own
    func opened() async -> ChatViewModel {
      fixture.chatSetup = AsyncStream<ChatSetup?>.makeStream()
      let vm = await chat(asking: asks)
      await says(.notSetUp, to: vm)
      // A later reading is taken only once the first one is done with
      await says(.waitingForMain, to: vm)
      return vm
    }
    let explaining = await opened()
    #expect(explaining.state.showChatSetup)
    explaining.onChatSetupClosed()
    #expect(await waitUntil { asks.explainedChats.count == 1 })
    #expect(asks.offeredChats.isEmpty)
    #expect(!(await opened()).state.showChatSetup)

    asks.offers = true
    let offering = await opened()
    #expect(offering.state.showChatSetup)
    offering.onChatSetupClosed()
    #expect(await waitUntil { asks.offeredChats.count == 1 })
    #expect(!(await opened()).state.showChatSetup)
  }

  @Test("yes asks for the chat, and an ask that cannot be made says so")
  func accepted() async {
    let asks = StubChatSetups()
    asks.offers = true
    asks.answers = false
    let vm = await chat(asking: asks)
    var said = vm.transientMessages.makeAsyncIterator()
    await says(.notSetUp, to: vm)
    #expect(await waitUntil { vm.state.showChatSetup })

    vm.onChatSetupAccepted()

    #expect(!vm.state.showChatSetup)
    #expect(await said.next() == .errorNeedsConnection)
    #expect(asks.asked == [ChatFixture.didConversation().id])
  }

  @Test("a blocked contact's chat says it is blocked, not that it is not set up, and stays clear")
  func blockedSaysNothing() async {
    let asks = StubChatSetups()
    asks.offers = true
    let vm = await chat(asking: asks) { $0.blocked = true }

    await says(.notSetUp, to: vm)
    // A later reading is taken only once the first one is done with
    await says(.beingSetUp, to: vm)

    #expect(ChatStatusBannerContent(state: vm.state) == nil)
    // The screen blurs behind a modal, and draws none of this one here
    #expect(!vm.state.isAnyModalShowing)
    #expect(!vm.state.isChatSetupShowing)
  }
}
