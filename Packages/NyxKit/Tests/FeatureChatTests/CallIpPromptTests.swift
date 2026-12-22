import NyxCallProtocol
import NyxDomain
import Testing

@testable import FeatureChat

/// A call tapped in a chat on its own mailbox: the IP warning, and what each answer does.
@MainActor
struct CallIpPromptTests {
  @Test("a call tapped in a mailbox chat asks first and places nothing")
  func askingPlacesNothing() async {
    let calls = RecordingCalls()
    let prompt = CallIpPrompt()

    prompt.ask(conversationID: "c1", media: [.video])

    #expect(prompt.pending == CallIpPrompt.PendingCall(conversationID: "c1", media: [.video]))
    #expect(await calls.log == [])
  }

  @Test("Call anyway places the call once and closes the question")
  func confirmingPlacesTheCall() async {
    let calls = RecordingCalls()
    let prompt = CallIpPrompt()
    prompt.ask(conversationID: "c1", media: [.audio])

    await prompt.confirm(calls: calls)
    await prompt.confirm(calls: calls)

    #expect(await calls.log == ["start c1 warned true"])
    #expect(prompt.pending == nil)
  }

  @Test("Cancel closes the question and places nothing")
  func cancelling() async {
    let calls = RecordingCalls()
    let prompt = CallIpPrompt()
    prompt.ask(conversationID: "c1", media: [.audio])

    prompt.cancel()
    await prompt.confirm(calls: calls)

    #expect(prompt.pending == nil)
    #expect(await calls.log == [])
  }

  @Test(
    "the button works behind the IP warning, and not when busy or not offered",
    arguments: [
      (CallAvailability.available, true), (.ipWarning, true), (.busy, false),
      (.notOffered, false), (.notCallable, false),
    ])
  func whichAvailabilitiesWork(availability: CallAvailability, works: Bool) {
    #expect(availability.buttonWorks == works)
  }
}

private actor RecordingCalls: CallsFacade {
  private(set) var log: [String] = []

  func start(conversationID: String, media: Set<CallMedia>, warned: Bool) async {
    log.append("start \(conversationID) warned \(warned)")
  }
  func isMailboxChat(conversationID: String) async -> Bool { true }
  func incomingNeedsMailboxWarning() async -> Bool { false }
  func waitingNeedsMailboxWarning() async -> Bool { false }
  func setMailboxChatOpen(conversationID: String, open: Bool) async {}
  func heldMailboxAnswer() async -> Set<CallMedia>? { nil }
  func declineHeldMailboxAnswer() async {}
  func confirmMailboxWarning(callID: String) async {}

  nonisolated func observeState() -> AsyncStream<CallState> { AsyncStream { $0.finish() } }
  nonisolated func observeCallable(conversationID: String) -> AsyncStream<CallAvailability> {
    AsyncStream { $0.finish() }
  }
  nonisolated func observeLog() -> AsyncStream<[CallLogRow]> { AsyncStream { $0.finish() } }
  nonisolated func observeConversationLog(conversationID: String) -> AsyncStream<[CallLogEntry]> {
    AsyncStream { $0.finish() }
  }
  func deleteCalls(callIDs: [String]) async throws {}
  func deleteLog(conversationID: String) async throws {}
  func clearLog() async throws {}
  func answer(media: Set<CallMedia>) async {}
  func decline() async {}
  func pinEntered() async {}
  func declineBusy() async {}
  func hangUp() async {}
  func endCall(withConversation conversationID: String) async {}
  func endAndAnswerWaiting() async {}
  func declineWaiting() async {}
  func setMuted(_ muted: Bool) async {}
  func setCameraEnabled(_ enabled: Bool) async {}
  func flipCamera() async {}
  func setSpeaker(_ on: Bool) async {}
}
