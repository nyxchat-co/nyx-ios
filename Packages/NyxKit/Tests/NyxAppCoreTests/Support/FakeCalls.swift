import NyxCallProtocol
import NyxDomain

@testable import NyxAppCore

extension CallState {
  static func at(_ phase: CallPhase, _ outcome: CallOutcome? = nil) -> CallState {
    var state = CallState()
    state.phase = phase
    state.outcome = outcome
    return state
  }
}

extension CallPeer {
  static let ana = CallPeer(
    conversationID: "c2", ourDid: "did:peer:2.ours", peerDid: "did:peer:2.theirs",
    displayName: "Ana")
}

/// Publishes `states` one by one and returns whether the screen showed after each.
@MainActor
func shownAfter(
  _ states: [CallState], decliningInAppBefore: Set<Int> = [],
  isOnScreen: @escaping @MainActor () -> Bool = { true },
  afterEach: (CallScreenModel) -> Void = { _ in }
) async -> [Bool] {
  let (stream, continuation) = AsyncStream<CallState>.makeStream()
  let model = CallScreenModel(calls: FakeCalls(stream: stream), isOnScreen: isOnScreen)
  let task = Task { await model.observe() }
  var shown: [Bool] = []
  for (index, next) in states.enumerated() {
    if decliningInAppBefore.contains(index) { model.decline() }
    continuation.yield(next)
    while model.state.phase != next.phase || model.state.outcome != next.outcome {
      await Task.yield()
    }
    for _ in 0..<5 { await Task.yield() }
    afterEach(model)
    shown.append(model.isVisible)
  }
  continuation.finish()
  task.cancel()
  return shown
}

struct FakeCalls: CallsFacade {
  let stream: AsyncStream<CallState>
  var answered: @Sendable () async -> Void = {}
  /// What the screen asked of the calls, in order.
  var asked: @Sendable (String) -> Void = { _ in }

  func deleteCalls(callIDs: [String]) async throws {}
  func deleteLog(conversationID: String) async throws {}
  func clearLog() async throws {}
  func observeState() -> AsyncStream<CallState> { stream }
  func observeCallable(conversationID: String) -> AsyncStream<CallAvailability> {
    AsyncStream { $0.finish() }
  }
  func observeLog() -> AsyncStream<[CallLogRow]> { AsyncStream { $0.finish() } }
  func observeConversationLog(conversationID: String) -> AsyncStream<[CallLogEntry]> {
    AsyncStream { $0.finish() }
  }
  func start(conversationID: String, media: Set<CallMedia>, warned: Bool) async {}
  func isMailboxChat(conversationID: String) async -> Bool { false }
  func answerPending(callID: String) async { asked("pending \(callID)") }
  func confirmMailboxWarning(callID: String?) async { asked("confirm \(callID ?? "nil")") }
  func setMailboxChatOpen(conversationID: String, open: Bool) async {}
  func cancelQuestion() async { asked("cancel") }
  func answer(media: Set<CallMedia>) async {
    asked("answer")
    await answered()
  }
  func decline() async {}
  func pinEntered() async {}
  func hangUp() async {}
  func endCall(withConversation conversationID: String) async {}
  func askBeforeAnswer(callID: String?, media: Set<CallMedia>) async -> Bool { false }
  func endAndAnswerWaiting(callID: String) async { asked("end and answer \(callID)") }
  func declineWaiting() async {}
  func setMuted(_ muted: Bool) async {}
  func setCameraEnabled(_ enabled: Bool) async {}
  func flipCamera() async {}
  func setSpeaker(_ on: Bool) async {}
}
