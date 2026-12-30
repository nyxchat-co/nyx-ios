import NyxCallProtocol
import NyxDomain
import Testing
import os

@testable import FeatureChat
@testable import NyxAppCore

/// A call back tapped in the call log where the call's media leaves Tor asks first.
@MainActor
struct CallIpPlaceTests {
  @Test("a call placed behind the IP warning sets the question and starts nothing")
  func warningAsks() async {
    let calls = WarningCalls()
    let prompt = CallIpPrompt()

    let notice = await calls.place(conversationID: "c1", media: [.video], ipCall: prompt)

    #expect(notice == nil)
    #expect(prompt.pending == CallIpPrompt.PendingCall(conversationID: "c1", media: [.video]))
    #expect(calls.started.withLock { $0 } == 0)
  }
}

private final class WarningCalls: CallsFacade {
  let started = OSAllocatedUnfairLock(initialState: 0)

  func observeCallable(conversationID: String) -> AsyncStream<CallAvailability> {
    AsyncStream { continuation in
      continuation.yield(.ipWarning)
      continuation.finish()
    }
  }

  func start(conversationID: String, media: Set<CallMedia>, warned: Bool) async {
    started.withLock { $0 += 1 }
  }

  func observeState() -> AsyncStream<CallState> { AsyncStream { $0.finish() } }
  func observeLog() -> AsyncStream<[CallLogRow]> { AsyncStream { $0.finish() } }
  func observeConversationLog(conversationID: String) -> AsyncStream<[CallLogEntry]> {
    AsyncStream { $0.finish() }
  }
  func deleteCalls(callIDs: [String]) async throws {}
  func deleteLog(conversationID: String) async throws {}
  func clearLog() async throws {}
  func answer(media: Set<CallMedia>) async {}
  func decline() async {}
  func pinEntered() async {}
  func hangUp() async {}
  func endCall(withConversation conversationID: String) async {}
  func endAndAnswerWaiting(callID: String) async {}
  func isMailboxChat(conversationID: String) async -> Bool { false }
  func askBeforeAnswer(callID: String?, media: Set<CallMedia>) async -> Bool { false }
  func answerPending(callID: String) async {}
  func confirmMailboxWarning(callID: String?) async {}
  func setMailboxChatOpen(conversationID: String, open: Bool) async {}
  func cancelQuestion() async {}
  func declineWaiting() async {}
  func setMuted(_ muted: Bool) async {}
  func setCameraEnabled(_ enabled: Bool) async {}
  func flipCamera() async {}
  func setSpeaker(_ on: Bool) async {}
}
