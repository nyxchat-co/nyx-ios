import Foundation
import NyxDesignSystem
import NyxDomain
import NyxFoundation
import NyxL10n
import NyxProtocol
import NyxTestSupport
import Testing

@testable import FeatureChat

/// One chat: nyx-android's `ChatViewModelTest`, case for case, with the same names.
///
/// Android builds a shared view model in `setup` and every test reads it; here each test builds
/// the one it reads from `ChatFixture`, whose stubs are Android's. A case that checks nothing was
/// sent lets the view model go first, which ends its streams, so the log it reads is complete. Where Android re-stubs a flow
/// after the shared view model drained its own, the port stubs before it builds. A hot Kotlin flow
/// (`MutableStateFlow`, `MutableSharedFlow`) is a stream the test keeps open and feeds, and the test
/// waits on the state it changes rather than on the view model's jobs, which that stream keeps
/// running.
///
/// Android's mocked `ExportAttachmentUseCase`, `OpenAttachmentPlayerUseCase` and
/// `CloseAttachmentPlayerUseCase` are the real use cases over the fixture's export and playback
/// fakes; a mocked `Player` is the `FakeAttachmentMediaPlayer` the fixture drives each opened
/// player through.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct ChatViewModelTests {
  let fixture = ChatFixture()
  let conversationId = ChatFixture.conversationId

  // MARK: Loading

  @Test("successful conversation and messages loading updates state correctly")
  func successfulLoad() async {
    // Given
    let conversation = ChatFixture.testConversation()
    fixture.stubConversation(conversation)
    fixture.stubMessages(ChatFixture.testMessages())

    // When
    let state = await fixture.loadedViewModel().state

    // Then
    #expect(state.conversation?.id == conversation.id)
    #expect(state.messages.count == 2)
    #expect(!state.isLoadingConversation)
    #expect(!state.isLoadingMessages)
    #expect(state.isReady)
    #expect(state.error == nil)
  }

  // MARK: Composing and sending

  @Test("message input updates correctly")
  func messageInput() async {
    // Given
    let vm = fixture.makeViewModel()
    #expect(vm.state.messageInput == "")

    // When
    vm.updateMessageInput("Hello, this is a test message!")

    // Then
    #expect(vm.state.messageInput == "Hello, this is a test message!")
  }

  @Test("send message clears input and calls use case")
  func sendClearsInput() async {
    // Given a loaded conversation (sending needs the current user's pairwise DID) and input
    let vm = await fixture.loadedViewModel()
    vm.updateMessageInput("Test message to send")

    // When
    vm.sendMessage()
    #expect(await advanceUntilIdle(vm))

    // Then
    #expect(vm.state.messageInput == "")
    #expect(fixture.sendMessage.calls.count == 1)
  }

  @Test(
    "a send that throws before the message is stored restores the draft and says why",
    arguments: [
      (AppError.databaseError(message: "locked"), L10nKey.chatSendFailedDraftRestored),
      (.validationError(message: "Message is too long"), .errorMessageTooLong),
    ])
  func failedSendRestoresTheDraft(failure: AppError, message: L10nKey) async {
    fixture.sendMessage.stub(throwing: failure)
    let vm = await fixture.loadedViewModel()
    let toasts = StreamLog(vm.transientMessages)
    vm.updateMessageInput("Test message to send")

    vm.sendMessage()
    #expect(await advanceUntilIdle(vm))

    #expect(await toasts.waitFor(count: 1))
    #expect(toasts.elements == [message])
    #expect(vm.state.messageInput == "Test message to send")
    guard case .error = vm.state.messageSendingState else {
      Issue.record("the send did not end in an error state")
      return
    }
  }

  @Test("a restored draft goes in front of what was typed meanwhile")
  func restoredDraftKeepsNewText() async {
    let release = TestGate()
    fixture.sendMessage.stub(answer: { _ in
      try await release.wait()
      throw AppError.databaseError(message: "locked")
    })
    let vm = await fixture.loadedViewModel()
    vm.updateMessageInput("first")
    vm.sendMessage()
    vm.updateMessageInput("second")

    release.open()
    #expect(await advanceUntilIdle(vm))

    #expect(vm.state.messageInput == "first\nsecond")
  }

  @Test("a failed send puts the mentions back with the text")
  func failedSendRestoresMentions() async {
    fixture.sendMessage.stub(throwing: AppError.databaseError(message: "locked"))
    let vm = await fixture.loadedViewModel()
    let bob = Mention(start: 3, len: 4, did: "did:key:zBob")
    vm.updateMessageInput("hi @Bob")
    vm.state.mentionDrafts = [bob]

    vm.sendMessage()
    #expect(await advanceUntilIdle(vm))

    #expect(vm.state.messageInput == "hi @Bob")
    #expect(vm.state.mentionDrafts == [bob])
  }

  @Test("send an empty or whitespace-only message is ignored", arguments: ["", "   \n  \t  "])
  func sendEmptyIgnored(input: String) async {
    let vm = await fixture.loadedViewModel()
    vm.updateMessageInput(input)

    vm.sendMessage()
    #expect(await advanceUntilIdle(vm))

    #expect(fixture.sendMessage.calls.isEmpty)
  }

  // MARK: U+0000 and the whistle thread limit (docs/protocols/whistles.md, "Messages, receipts and
  // the ratchet")
  //
  // Every send test below waits for the conversation to load first. Without it sendMessage stops
  // at "conversation not loaded" and never reaches the use case, so a missing guard would pass.

  @Test(
    "send a message of U+0000, with or without whitespace, is ignored",
    arguments: ["\u{0000}\u{0000}", "\u{0000} \n\t\u{0000}"])
  func sendOnlyNulIgnored(input: String) async {
    let vm = await fixture.loadedViewModel()
    vm.updateMessageInput(input)

    vm.sendMessage()
    #expect(await advanceUntilIdle(vm))

    // Then it would leave as an empty body, so nothing is sent and nothing is cleared
    #expect(fixture.sendMessage.calls.isEmpty)
    #expect(vm.state.messageInput == input)
  }

  @Test("send keeps the stored text as typed, U+0000 included")
  func sendKeepsNul() async {
    // Given the repository removes U+0000 only when it packs the body
    let vm = await fixture.loadedViewModel()
    vm.updateMessageInput("  a\u{0000}b  ")

    vm.sendMessage()
    #expect(await advanceUntilIdle(vm))

    #expect(fixture.sendMessage.calls.map(\.content) == ["a\u{0000}b"])
  }

  @Test("a whistle message over 16 000 characters is refused and the draft kept")
  func whistleOverLimitRefused() async {
    let vm = await fixture.whistleViewModel()
    let draft = String(repeating: "x", count: MessageText.maxWhistleTextLength + 1)
    vm.updateMessageInput(draft)

    vm.sendMessage()
    #expect(await advanceUntilIdle(vm))

    // Then the gateway would ACK and drop it with no receipt, so it never leaves
    #expect(fixture.sendMessage.calls.isEmpty)
    #expect(vm.state.messageInput == draft)
    #expect(vm.state.messageTooLong)
  }

  @Test("a whistle message of exactly 16 000 characters is sent")
  func whistleAtLimitSent() async {
    let vm = await fixture.whistleViewModel()
    let draft = String(repeating: "x", count: MessageText.maxWhistleTextLength)
    vm.updateMessageInput(draft)

    vm.sendMessage()
    #expect(await advanceUntilIdle(vm))

    #expect(fixture.sendMessage.calls.map(\.content) == [draft])
    #expect(vm.state.messageInput == "")
    #expect(!vm.state.messageTooLong)
  }

  @Test("U+0000 and surrounding whitespace do not count toward the whistle limit")
  func nulNotCounted() async {
    let vm = await fixture.whistleViewModel()
    let atLimit = String(repeating: "x", count: MessageText.maxWhistleTextLength)
    vm.updateMessageInput("  \(atLimit)\u{0000}\u{0000}  ")

    vm.sendMessage()
    #expect(await advanceUntilIdle(vm))

    // Then the row keeps the U+0000; the body that leaves is exactly at the limit
    let sent = fixture.sendMessage.calls.map(\.content)
    #expect(sent == ["\(atLimit)\u{0000}\u{0000}"])
    #expect(sent.first.map(MessageText.wireLength) == MessageText.maxWhistleTextLength)
  }

  @Test("a leading U+0000 keeps its space in the body and counts toward the whistle limit")
  func leadingNulCounts() async {
    // Given trimming stops at the U+0000, so the space behind it leaves with the body
    let vm = await fixture.whistleViewModel()
    vm.updateMessageInput(
      "\u{0000} \(String(repeating: "x", count: MessageText.maxWhistleTextLength))")

    vm.sendMessage()
    #expect(await advanceUntilIdle(vm))

    #expect(fixture.sendMessage.calls.isEmpty)
    #expect(vm.state.messageTooLong)
  }

  @Test("a direct message is not held to the whistle limit")
  func directNotHeldToWhistleLimit() async {
    // Given the default conversation is DIRECT
    let vm = await fixture.loadedViewModel()
    vm.updateMessageInput(String(repeating: "x", count: MessageText.maxWhistleTextLength + 1))

    vm.sendMessage()
    #expect(await advanceUntilIdle(vm))

    #expect(fixture.sendMessage.calls.count == 1)
    #expect(vm.state.messageInput == "")
    #expect(!vm.state.messageTooLong)
  }

  @Test("editing the draft clears the too-long message")
  func editingClearsTooLong() async {
    // Given a refused whistle draft
    let vm = await fixture.whistleViewModel()
    vm.updateMessageInput(String(repeating: "x", count: MessageText.maxWhistleTextLength + 1))
    vm.sendMessage()
    #expect(await advanceUntilIdle(vm))
    #expect(vm.state.messageTooLong)

    // When
    vm.updateMessageInput(String(repeating: "x", count: MessageText.maxWhistleTextLength))

    // Then the message described the draft that was refused, not this one
    #expect(!vm.state.messageTooLong)
  }

  // MARK: Chat text budget (docs/protocols/attachments.md, "Limits")

  @Test(
    "should keep the draft and say it is too long when a direct draft is over the chat budget")
  func directOverBudget() async {
    // Given the default conversation is DIRECT, which shows no counter
    let vm = await fixture.loadedViewModel()
    let toasts = StreamLog(vm.transientMessages)
    let draft = String(repeating: "x", count: MessageText.maxChatTextBytes + 1)
    vm.updateMessageInput(draft)

    // When
    vm.sendMessage()
    #expect(await advanceUntilIdle(vm))

    // Then nothing is stored or sent, the draft stays with Send still offered, and the existing
    // "Message is too long" says why
    #expect(await toasts.waitFor(count: 1))
    #expect(fixture.sendMessage.calls.isEmpty)
    #expect(vm.state.messageInput == draft)
    #expect(vm.state.canSendDraft)
    #expect(vm.state.messageLimit == nil)
    #expect(!vm.state.messageTooLong)
    #expect(toasts.elements == [.errorMessageTooLong])
  }

  @Test("should keep the draft and say it is too long when a group draft is over the chat budget")
  func groupOverBudget() async {
    // Given
    let vm = await fixture.groupViewModel()
    let toasts = StreamLog(vm.transientMessages)
    let draft = "x" + String(repeating: "\n", count: MessageText.maxChatTextBytes / 2) + "x"
    vm.updateMessageInput(draft)

    // When
    vm.sendMessage()
    #expect(await advanceUntilIdle(vm))

    // Then the newlines fit by characters, not by the bytes they leave as
    #expect(await toasts.waitFor(count: 1))
    #expect(fixture.sendMessage.calls.isEmpty)
    #expect(vm.state.messageInput == draft)
    #expect(vm.state.canSendDraft)
    #expect(toasts.elements == [.errorMessageTooLong])
  }

  @Test("should send a direct draft at the chat budget")
  func directAtBudget() async {
    var vm: ChatViewModel? = await fixture.loadedViewModel()
    let toasts = StreamLog(vm!.transientMessages)
    let draft = String(repeating: "x", count: MessageText.maxChatTextBytes)
    vm!.updateMessageInput(draft)

    vm!.sendMessage()
    #expect(await advanceUntilIdle(vm!))
    let messageInput = vm!.state.messageInput
    vm = nil

    #expect(fixture.sendMessage.calls.map(\.content) == [draft])
    #expect(messageInput == "")
    #expect(await toasts.waitForEnd())
    #expect(toasts.elements.isEmpty)
  }

  @Test("should measure the trimmed draft against the chat budget")
  func trimmedAgainstBudget() async {
    // Given the row is stored trimmed, so surrounding whitespace never leaves
    let vm = await fixture.loadedViewModel()
    let atBudget = String(repeating: "x", count: MessageText.maxChatTextBytes)
    vm.updateMessageInput("\n\n  \(atBudget)  \n")

    vm.sendMessage()
    #expect(await advanceUntilIdle(vm))

    #expect(fixture.sendMessage.calls.map(\.content) == [atBudget])
  }

  @Test("should send a refused direct draft once it is edited to fit")
  func refusedThenEdited() async {
    // Given a direct draft refused as too long
    let vm = await fixture.loadedViewModel()
    let toasts = StreamLog(vm.transientMessages)
    vm.updateMessageInput(String(repeating: "x", count: MessageText.maxChatTextBytes + 1))
    vm.sendMessage()
    #expect(await advanceUntilIdle(vm))
    #expect(await toasts.waitFor(count: 1))
    let fits = String(repeating: "x", count: MessageText.maxChatTextBytes)

    // When the user shortens it and presses Send again
    vm.updateMessageInput(fits)
    vm.sendMessage()
    #expect(await advanceUntilIdle(vm))

    // Then the refusal held nothing back, and was said once
    #expect(fixture.sendMessage.calls.map(\.content) == [fits])
    #expect(toasts.elements == [.errorMessageTooLong])
  }

  @Test("a whistle draft over both limits gets the whistle notice and no toast")
  func whistleOverBothLimits() async {
    // Given 32 769 control characters are over 16 000 characters and over the byte budget
    var vm: ChatViewModel? = await fixture.whistleViewModel()
    let toasts = StreamLog(vm!.transientMessages)
    vm!.updateMessageInput(
      String(repeating: "\u{0001}", count: MessageText.maxChatTextBytes / 6 + 1))

    // When
    vm!.sendMessage()
    #expect(await advanceUntilIdle(vm!))
    let state = vm!.state
    vm = nil

    // Then the composer's own footer gives the 16 000-character reason, as before
    #expect(fixture.sendMessage.calls.isEmpty)
    #expect(state.messageTooLong)
    #expect(state.messageLimit == MessageText.maxWhistleTextLength)
    #expect(await toasts.waitForEnd())
    #expect(toasts.elements.isEmpty)
  }

  // MARK: Header and loading

  @Test("navigation back calls navigation handler")
  func navigateBack() async {
    let vm = fixture.makeViewModel()
    let events = StreamLog(vm.events)

    vm.navigateBack()

    #expect(await events.waitFor(count: 1))
    #expect(events.elements == [.navigateBack])
  }

  @Test("sorted messages are ordered by timestamp")
  func sortedMessages() async {
    // Given messages with different timestamps
    fixture.stubMessages([
      ChatFixture.testMessage("Third", timestamp: 3_000),
      ChatFixture.testMessage("First", timestamp: 1_000),
      ChatFixture.testMessage("Second", timestamp: 2_000),
    ])

    // When
    let state = await fixture.loadedViewModel().state

    // Then oldest first
    #expect(state.sortedMessages.map(\.content) == ["First", "Second", "Third"])
  }

  @Test("other participant name is extracted correctly from direct conversation")
  func otherParticipant() async {
    let state = await fixture.loadedViewModel().state

    #expect(state.otherParticipant == "Alice Johnson")
  }

  @Test("whistle conversation exposes the organisation as the header")
  func whistleHeader() async {
    // Given a whistle row as openWhistle writes it: the organisation's name and logo
    var whistle = ChatFixture.testConversation()
    whistle.name = "Nyx Demo Desk"
    whistle.type = .whistle
    whistle.avatarUrl = "https://mediator.example/orgs/org_demo/logo.png"
    whistle.orgId = "org_demo"
    fixture.stubConversation(whistle)

    // When
    let state = await fixture.loadedViewModel().state

    // Then the header names the organisation instead of falling back to "Unknown User"
    #expect(state.headerTitle == "Nyx Demo Desk")
    #expect(state.headerLogoUrl == "https://mediator.example/orgs/org_demo/logo.png")
  }

  @Test("error handling works correctly for use case failures")
  func loadFailure() async {
    // Given the use case throws, its text quoting SQL and an id
    fixture.getConversationById.stub(
      throwing: TestFailure("no such row: conversations.id = 'conv-secret-1'"))

    // When
    let state = await fixture.loadedViewModel().state

    // Then
    #expect(!state.isLoadingConversation)
    // A string resource, never the failure's text
    #expect(state.error == .errorUnknownError)
    #expect(!state.isReady)
    #expect(fixture.logSink.messages(at: .error) == ["Failed to load chat data: TestFailure"])
    #expect(fixture.logSink.messages.allSatisfy { !$0.contains("conv-secret-1") })
  }

  @Test("retry loading calls use cases again")
  func retryLoading() async {
    // Given a failed initial load
    fixture.stubConversation(nil)
    let vm = await fixture.loadedViewModel()
    fixture.stubConversation(ChatFixture.testConversation())

    // When
    vm.retryLoading()
    #expect(await advanceUntilIdle(vm))

    // Then
    #expect(fixture.getConversationById.calls.count >= 2)
    #expect(fixture.windowLimits.count >= 2)
  }

  @Test("retry after a failure that followed loaded data shows loading, as the first load does")
  func retryAfterLoadedDataShowsLoading() async {
    // Given a chat that loaded, and then its conversation stream failed
    let (first, firstContinuation) = AsyncThrowingStream.makeStream(
      of: Conversation?.self, throwing: (any Error).self)
    fixture.getConversationById.stub(first)
    let vm = fixture.makeViewModel()
    vm.onAppear()
    firstContinuation.yield(ChatFixture.testConversation())
    #expect(await waitUntil { vm.state.isReady })
    firstContinuation.finish(throwing: TestFailure("stream failed"))
    #expect(await waitUntil { vm.state.error != nil })
    let (second, secondContinuation) = AsyncThrowingStream.makeStream(
      of: Conversation?.self, throwing: (any Error).self)
    fixture.getConversationById.stub(second)

    // When
    vm.retryLoading()

    // Then both flags are up at once, and the first value clears them and the error as it does
    // on the first load
    #expect(vm.state.isLoadingConversation)
    #expect(vm.state.isLoadingMessages)
    #expect(!vm.state.isReady)
    #expect(await waitUntil { !vm.state.isLoadingConversation && vm.state.error == nil })
    secondContinuation.yield(ChatFixture.testConversation())
    #expect(await waitUntil { vm.state.isReady })
    secondContinuation.finish()
  }

  @Test("clear error resets error state")
  func clearError() async {
    let vm = await fixture.loadedViewModel()

    vm.clearChatError()
    #expect(await advanceUntilIdle(vm))
    vm.clearChatError()

    #expect(vm.state.error == nil)
  }

  // MARK: Scroll target (arriving from message search)

  @Test("setScrollToMessage stores the target the screen should scroll to")
  func setScrollTarget() async {
    let vm = await fixture.loadedViewModel()

    vm.setScrollToMessage("message_42")

    #expect(vm.state.scrollToMessageId == "message_42")
  }

  @Test("clearScrollToMessage drops the target once the screen has scrolled")
  func clearScrollTarget() async {
    let vm = await fixture.loadedViewModel()
    vm.setScrollToMessage("message_42")

    vm.clearScrollToMessage()

    // Then the highlight is a one-shot, so re-entering the chat must not re-trigger it
    #expect(vm.state.scrollToMessageId == nil)
  }

  @Test("setScrollToMessage replaces an earlier target")
  func replaceScrollTarget() async {
    let vm = await fixture.loadedViewModel()

    vm.setScrollToMessage("message_1")
    vm.setScrollToMessage("message_2")

    #expect(vm.state.scrollToMessageId == "message_2")
  }

  @Test("scroll target starts unset")
  func scrollTargetUnset() async {
    let vm = await fixture.loadedViewModel()

    #expect(vm.state.scrollToMessageId == nil)
  }
}
