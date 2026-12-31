import Foundation
import NyxDomain
import NyxFoundation
import NyxProtocol
import NyxTestSupport
import Testing

@testable import FeatureChat

/// The draft a chat keeps: written after a pause in typing, gone with a send, and back when the
/// chat opens again.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct ChatViewModelDraftTests {
  private let fixture = ChatFixture()
  private let clock = TestClock()
  private let id = ChatFixture.conversationId

  init() {
    fixture.clock = clock
  }

  private func chat(_ edit: (inout Conversation) -> Void = { _ in }) async -> ChatViewModel {
    var conversation = ChatFixture.didConversation()
    edit(&conversation)
    fixture.stubConversation(conversation)
    fixture.stubMessages([ChatFixture.didMessage(id: "own", senderId: ChatFixture.ownDid)])
    return await fixture.loadedViewModel()
  }

  private func idle(_ vm: ChatViewModel) async {
    #expect(await advanceUntilIdle(vm, clock: clock))
  }

  private var draftWrites: [FakeMessageRepository.Call] {
    fixture.messageRepository.calls.filter {
      if case .setConversationDraft = $0 { true } else { false }
    }
  }

  @Test("the stored draft and its reply are in the composer when the chat opens")
  func restoresTheDraft() async {
    fixture.messageRepository.stub {
      $0.getMessage = { _ in ChatFixture.didMessage(id: "own", senderId: ChatFixture.otherDid) }
    }

    let vm = await chat {
      $0.draftText = "half typed"
      $0.draftReplyToId = "own"
    }
    await idle(vm)

    #expect(vm.state.messageInput == "half typed")
    #expect(vm.state.replyingTo != nil)
    #expect(draftWrites.isEmpty, "what was just read is not written back")
  }

  @Test("typing is written once it pauses, and a send removes the draft at once")
  func writesAfterThePauseAndClearsOnSend() async {
    let vm = await chat()

    vm.updateMessageInput("see you")
    #expect(await clock.waitForSleepers(1))
    clock.advance(by: ChatViewModel.draftDebounce - .milliseconds(1))
    await Task.yield()
    #expect(draftWrites.isEmpty)
    clock.advance(by: .milliseconds(1))
    await idle(vm)
    #expect(
      draftWrites == [.setConversationDraft(conversationId: id, text: "see you", replyToId: nil)])

    vm.sendMessage()
    await idle(vm)
    #expect(
      draftWrites.last == .setConversationDraft(conversationId: id, text: nil, replyToId: nil))
  }

  @Test("a message sent before its text was written leaves no draft")
  func sendingBeforeThePauseLeavesNoDraft() async {
    let vm = await chat()

    vm.updateMessageInput("ok")
    #expect(await clock.waitForSleepers(1))
    vm.sendMessage()
    clock.advance(by: ChatViewModel.draftDebounce)
    await idle(vm)

    #expect(draftWrites.isEmpty)
  }

  @Test("a reply is kept with the draft by its local id, and cancelling it removes it")
  func replyIsKeptAndCancelled() async {
    let vm = await chat()

    vm.startReply("own")
    vm.updateMessageInput("yes")
    #expect(await clock.waitForSleepers(1))
    clock.advance(by: ChatViewModel.draftDebounce)
    await idle(vm)
    #expect(
      draftWrites.last == .setConversationDraft(conversationId: id, text: "yes", replyToId: "own"))

    vm.cancelReply()
    #expect(await clock.waitForSleepers(1))
    clock.advance(by: ChatViewModel.draftDebounce)
    await idle(vm)
    #expect(
      draftWrites.last == .setConversationDraft(conversationId: id, text: "yes", replyToId: nil))
  }

  @Test("the text of an edit is never the draft; the draft from before it is what stays")
  func editDoesNotOverwriteTheDraft() async {
    let vm = await chat { $0.draftText = "keep me" }

    vm.startEdit("own")
    vm.updateMessageInput("edited")
    clock.advance(by: ChatViewModel.draftDebounce * 2)
    await idle(vm)
    vm.cancelEdit()
    await idle(vm)

    #expect(draftWrites.isEmpty)
    #expect(vm.state.messageInput == "keep me")
  }

  @Test("leaving the screen writes a draft still waiting for its pause")
  func leavingFlushesTheDraft() async {
    let vm = await chat()

    vm.updateMessageInput("not yet")
    vm.onScreenStopped()
    #expect(await waitUntil { !draftWrites.isEmpty })

    #expect(
      draftWrites == [.setConversationDraft(conversationId: id, text: "not yet", replyToId: nil)])
  }

  @Test("a draft of a chat whose composer is gone is dropped")
  func dropsTheDraftWithoutAComposer() async {
    let vm = await chat {
      $0.blocked = true
      $0.draftText = "unsent"
    }
    await idle(vm)

    #expect(vm.state.messageInput.isEmpty)
    #expect(draftWrites == [.setConversationDraft(conversationId: id, text: nil, replyToId: nil)])
  }
}
