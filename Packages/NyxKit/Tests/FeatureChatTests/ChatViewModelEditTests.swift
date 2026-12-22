import Foundation
import NyxDomain
import NyxL10n
import NyxProtocol
import NyxTestSupport
import Testing

@testable import FeatureChat

/// Edit mode of the chat screen: nyx-android's `ChatViewModel` cases for `startEdit`,
/// `cancelEdit` and the edit send.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct ChatViewModelEditTests {
  private let fixture = ChatFixture()

  private nonisolated static func text(
    _ id: String, from sender: String, _ content: String = "see you at eight"
  ) -> Message {
    Message(
      id: id, conversationId: ChatFixture.conversationId, senderId: sender, content: content,
      timestamp: 1_000, status: .sent, type: .text)
  }

  private func loaded(_ messages: Message...) async -> ChatViewModel {
    fixture.stubConversation(ChatFixture.didConversation())
    fixture.stubMessages(messages)
    return await fixture.loadedViewModel()
  }

  @Test(
    "edit mode puts the text in the field, keeps the draft and the reply, and the X brings them back"
  )
  func editModeSwapsTheComposer() async {
    let vm = await loaded(Self.text("own", from: ChatFixture.ownDid, "see you at eight"))
    vm.updateMessageInput("half a draft")

    vm.startEdit("own")

    #expect(vm.state.editing == EditingMessage(messageId: "own", original: "see you at eight"))
    #expect(vm.state.messageInput == "see you at eight")
    #expect(!vm.state.canSendDraft, "the text is unchanged")
    #expect(vm.state.attachAvailability == .hidden)

    vm.updateMessageInput("see you at nine")
    #expect(vm.state.canSendDraft)
    vm.onScheduleDraftSheetRequested()
    #expect(vm.state.scheduleSheet == nil, "an edit is saved in place, never scheduled")

    vm.cancelEdit()

    #expect(vm.state.editing == nil)
    #expect(vm.state.messageInput == "half a draft")
  }

  @Test("edit mode is refused for their message and while another edit is open")
  func editRefusals() async {
    let vm = await loaded(
      Self.text("own", from: ChatFixture.ownDid, "first"),
      Self.text("other", from: ChatFixture.ownDid, "second"),
      Self.text("theirs", from: ChatFixture.otherDid))

    vm.startEdit("theirs")
    #expect(vm.state.editing == nil)

    vm.startEdit("own")
    vm.startEdit("other")
    #expect(vm.state.editing?.messageId == "own")
  }

  @Test("sending an edit saves the trimmed text, ends the mode and sends no new message")
  func sendEditSavesTheText() async {
    let vm = await loaded(Self.text("own", from: ChatFixture.ownDid))
    vm.startEdit("own")
    vm.updateMessageInput("  see you at nine \n")

    vm.sendMessage()
    #expect(await advanceUntilIdle(vm))

    #expect(
      fixture.editMessage.calls
        == [EditMessageParams(messageId: "own", text: "see you at nine", linkPreview: nil)])
    #expect(fixture.sendMessage.calls.isEmpty)
    #expect(vm.state.editing == nil)
    #expect(vm.state.messageInput.isEmpty)
  }

  @Test("an unchanged text ends the mode and saves nothing")
  func unchangedEditSavesNothing() async {
    let vm = await loaded(Self.text("own", from: ChatFixture.ownDid))
    vm.startEdit("own")

    vm.sendMessage()
    #expect(await advanceUntilIdle(vm))

    #expect(fixture.editMessage.calls.isEmpty)
    #expect(vm.state.editing == nil)
  }

  @Test("a text over the chat budget keeps the mode and says it is too long")
  func overBudgetEditStays() async {
    let vm = await loaded(Self.text("own", from: ChatFixture.ownDid))
    let toasts = StreamLog(vm.transientMessages)
    vm.startEdit("own")
    vm.updateMessageInput(String(repeating: "x", count: MessageText.maxChatTextBytes + 1))

    vm.sendMessage()
    #expect(await advanceUntilIdle(vm))

    #expect(await toasts.waitFor(count: 1))
    #expect(toasts.elements == [.errorMessageTooLong])
    #expect(fixture.editMessage.calls.isEmpty)
    #expect(vm.state.isEditing)
  }

  @Test("a refused edit is told")
  func refusedEditIsTold() async {
    fixture.editMessage.stub(.refused)
    let vm = await loaded(Self.text("own", from: ChatFixture.ownDid))
    let toasts = StreamLog(vm.transientMessages)
    vm.startEdit("own")
    vm.updateMessageInput("changed")

    vm.sendMessage()
    #expect(await advanceUntilIdle(vm))

    #expect(await toasts.waitFor(count: 1))
    #expect(toasts.elements == [.messageEditRefused])
  }

  @Test("edit mode ends and the draft comes back when the message is deleted meanwhile")
  func editEndsWhenTheMessageIsDeleted() async {
    let feed = SupportFeed(
      MessageWindow(messages: [Self.text("own", from: ChatFixture.ownDid)], hasOlder: false))
    fixture.stubConversation(ChatFixture.didConversation())
    fixture.messageRepository.stub { $0.getMessageWindow = { _, _ in feed.stream() } }
    let vm = fixture.makeViewModel()
    vm.onAppear()
    #expect(await waitUntil { vm.state.messages.count == 1 })
    vm.updateMessageInput("half a draft")
    vm.startEdit("own")
    #expect(vm.state.isEditing)

    var deleted = Self.text("own", from: ChatFixture.ownDid)
    deleted.deletedAt = 2_000
    feed.value = MessageWindow(messages: [deleted], hasOlder: false)

    #expect(await waitUntil { !vm.state.isEditing })
    #expect(vm.state.messageInput == "half a draft")
  }
}
