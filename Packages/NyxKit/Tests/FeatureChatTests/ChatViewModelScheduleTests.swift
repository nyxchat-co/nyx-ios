import Foundation
import NyxDomain
import NyxProtocol
import NyxTestSupport
import Testing

@testable import FeatureChat

/// Scheduling from the chat screen: the port of nyx-android's `ScheduledSendViewModelTest`, with
/// the cases of `ChatViewModelTest` that schedule the draft. What the use cases do with a time is theirs to test; these cases
/// pin what the screen hands them and what it says back.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct ChatViewModelScheduleTests {
  private let fixture = ChatFixture()

  private static let inAnHour = Int64(Date().timeIntervalSince1970 * 1_000) + 3_600_000

  private static func scheduled(_ id: String = "later", content: String = "see you") -> Message {
    Message(
      id: id, conversationId: ChatFixture.conversationId, senderId: ChatFixture.ownDid,
      content: content, timestamp: inAnHour, status: .scheduled, type: .text,
      scheduledAt: inAnHour)
  }

  /// A loaded direct chat the schedule use cases see as active, with `messages` shown and waiting.
  private func directViewModel(_ messages: Message...) async -> ChatViewModel {
    fixture.messageRepository.stub {
      $0.getConversationById = { _ in ChatFixture.didConversation() }
    }
    fixture.stubMessages(messages)
    fixture.scheduledMessages.rows = messages
    return await fixture.directViewModel()
  }

  private func draft(_ text: String, in vm: ChatViewModel) {
    vm.updateMessageInput(text)
  }

  @Test("should store the draft as a scheduled message, clear the composer and say it is scheduled")
  func schedulesTheDraft() async {
    let vm = await directViewModel()
    let toasts = StreamLog(vm.transientMessages)
    draft("  see you  ", in: vm)

    vm.scheduleDraft(at: Self.inAnHour)
    #expect(await settle(vm))

    let rows = fixture.scheduledMessages.rows
    #expect(rows.map(\.content) == ["see you"])
    #expect(rows.first?.scheduledAt == Self.inAnHour)
    #expect(rows.first?.senderId == ChatFixture.ownDid)
    #expect(vm.state.messageInput.isEmpty)
    #expect(await toasts.waitFor(count: 1))
    #expect(toasts.elements == [.scheduleDone])
    #expect(fixture.sendMessage.calls.isEmpty)
  }

  @Test("should refuse a time that is not ahead, with the draft kept")
  func refusesAPastTime() async {
    let vm = await directViewModel()
    let toasts = StreamLog(vm.transientMessages)
    draft("see you", in: vm)

    vm.scheduleDraft(at: 1)
    #expect(await settle(vm))

    #expect(await toasts.waitFor(count: 1))
    #expect(toasts.elements == [.schedulePastTime])
    #expect(vm.state.messageInput == "see you")
    #expect(fixture.scheduledMessages.rows.isEmpty)
  }

  @Test("should bring the draft back and say so when the use case refuses it")
  func restoresARefusedDraft() async {
    let vm = await directViewModel()
    let closed = {
      var conversation = ChatFixture.didConversation()
      conversation.status = .closed
      return conversation
    }()
    fixture.messageRepository.stub { $0.getConversationById = { _ in closed } }
    let toasts = StreamLog(vm.transientMessages)
    draft("see you", in: vm)

    vm.scheduleDraft(at: Self.inAnHour)
    #expect(await settle(vm))

    #expect(vm.state.messageInput == "see you")
    #expect(await toasts.waitFor(count: 1))
    #expect(toasts.elements == [.scheduleErrorNotScheduled])
    #expect(fixture.scheduledMessages.rows.isEmpty)
  }

  @Test("should schedule held attachments with the draft as their caption")
  func schedulesAttachments() async {
    let vm = await directViewModel()
    await fixture.hold(
      vm, OutgoingAttachment(sourceUri: TestSources.photo, kind: .image), fromPhotoPicker: true)
    draft("the view", in: vm)

    vm.scheduleDraft(at: Self.inAnHour)
    #expect(await settle(vm))

    #expect(fixture.sendAttachments.calls.map(\.scheduledAt) == [Self.inAnHour])
    #expect(fixture.sendAttachments.calls.first?.caption == "the view")
    #expect(vm.state.pendingAttachments.isEmpty)
  }

  @Test("should open the time sheet from a long press only where the draft can be scheduled")
  func opensTheTimeSheet() async {
    let vm = await directViewModel()

    vm.onScheduleDraftSheetRequested()
    #expect(vm.state.scheduleSheet == nil)

    draft("see you", in: vm)
    vm.onScheduleDraftSheetRequested()
    #expect(vm.state.scheduleSheet == .draft)

    vm.onScheduleSheetDismissed()
    #expect(vm.state.scheduleSheet == nil)
  }

  @Test("should offer no schedule in a whistle thread")
  func noScheduleInAWhistle() async {
    let vm = await fixture.whistleViewModel()
    draft("a tip", in: vm)

    vm.onScheduleDraftSheetRequested()

    #expect(vm.state.scheduleSheet == nil)
    #expect(!vm.state.canScheduleDraft)
  }

  @Test("should move a scheduled message to a new time and close its sheet")
  func changesTheTime() async {
    let vm = await directViewModel(Self.scheduled())
    vm.onScheduledMessageClicked("later")
    #expect(vm.state.scheduleSheet == .menu("later"))

    vm.changeScheduledTime("later", at: Self.inAnHour + 60_000)
    #expect(await settle(vm))

    #expect(vm.state.scheduleSheet == nil)
    #expect(fixture.scheduledMessages.rows.first?.scheduledAt == Self.inAnHour + 60_000)
  }

  @Test("should save the new text of a scheduled message")
  func savesTheText() async {
    let vm = await directViewModel(Self.scheduled())

    vm.saveScheduledText("later", text: "  see you at six ")
    #expect(await settle(vm))

    #expect(fixture.scheduledMessages.rows.map(\.content) == ["see you at six"])
  }

  @Test("should delete a scheduled message")
  func deletes() async {
    let vm = await directViewModel(Self.scheduled())

    vm.deleteScheduled("later")
    #expect(await settle(vm))

    #expect(fixture.scheduledMessages.rows.isEmpty)
  }

  @Test("should send a scheduled message now")
  func sendsNow() async {
    let vm = await directViewModel(Self.scheduled())

    vm.sendScheduledNow("later")
    #expect(await settle(vm))

    #expect(fixture.scheduledMessages.claims.map(\.messageId) == ["later"])
  }

  @Test("should say a message was already sent or deleted instead of failing")
  func saysGone() async {
    let vm = await directViewModel(Self.scheduled())
    let toasts = StreamLog(vm.transientMessages)
    fixture.scheduledMessages.rows = []

    // A reader that has not taken one message when the next arrives keeps only the newer.
    vm.deleteScheduled("later")
    #expect(await toasts.waitFor(count: 1))
    vm.saveScheduledText("missing", text: "late")
    #expect(await settle(vm))

    #expect(await toasts.waitFor(count: 2))
    #expect(toasts.elements == [.scheduleErrorGone, .scheduleErrorGone])
  }

  @Test("canScheduleDraft needs a draft and a chat that takes a scheduled message")
  func canScheduleDraft() {
    func state(_ type: ConversationType, _ status: ConversationStatus, draft: String) -> ChatUiState
    {
      var conversation = ChatFixture.testConversation()
      conversation.type = type
      conversation.status = status
      var state = ChatUiState()
      state.conversation = conversation
      state.messageInput = draft
      return state
    }

    #expect(state(.direct, .active, draft: "hi").canScheduleDraft)
    #expect(state(.group, .active, draft: "hi").canScheduleDraft)
    #expect(!state(.direct, .active, draft: " ").canScheduleDraft)
    #expect(!state(.direct, .closed, draft: "hi").canScheduleDraft)
    #expect(!state(.whistle, .active, draft: "hi").canScheduleDraft)
    #expect(!state(.noteToSelf, .active, draft: "hi").canScheduleDraft)

    var editing = state(.direct, .active, draft: "hi there")
    editing.editing = EditingMessage(messageId: "own", original: "hi")
    #expect(editing.canSendDraft)
    #expect(!editing.canScheduleDraft)
  }
}
