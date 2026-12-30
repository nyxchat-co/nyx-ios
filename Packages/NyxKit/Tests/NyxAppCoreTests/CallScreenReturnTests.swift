import NyxCallProtocol
import NyxDomain
import Testing

@testable import NyxAppCore

/// Which chat the end of the call screen leads to.
@MainActor
struct CallScreenReturnTests {
  struct ReturnRow: Sendable, CustomTestStringConvertible {
    let testDescription: String
    /// The calls' states in order: each phase, and the chat its call is in.
    var steps: [(CallPhase, String)] = [
      (.pendingUnlock, "a"), (.unlocking, "a"), (.accepting, "a"), (.active, "a"), (.ended, "a"),
    ]
    var direction = CallDirection.incoming
    var isOnScreen = true
    var isInFront = true
    var isLocked = false
    var endsAway = false
    var failure: CallFailure?
    var opens: [String] = []
  }

  @Test(
    "the chat follows a call that was answered with the app closed, locked or behind another one",
    arguments: [
      ReturnRow(testDescription: "answered at the PIN", opens: ["a"]),
      ReturnRow(
        testDescription: "answered behind another app",
        steps: [(.ringing, "a"), (.accepting, "a"), (.active, "a"), (.ended, "a")],
        isOnScreen: false, opens: ["a"]),
      ReturnRow(
        testDescription: "answered in the open app",
        steps: [(.idle, "a"), (.ringing, "a"), (.accepting, "a"), (.active, "a"), (.ended, "a")]),
      ReturnRow(
        testDescription: "placed here",
        steps: [(.preparing, "a"), (.active, "a"), (.ended, "a")], direction: .outgoing,
        isOnScreen: false),
      ReturnRow(
        testDescription: "never connected",
        steps: [(.pendingUnlock, "a"), (.unlocking, "a"), (.accepting, "a"), (.ended, "a")]),
      ReturnRow(testDescription: "missed", steps: [(.pendingUnlock, "a"), (.ended, "a")]),
      ReturnRow(testDescription: "the app is away again", isInFront: false),
      ReturnRow(
        testDescription: "ended away, before the lock", isInFront: false, endsAway: true),
      ReturnRow(
        testDescription: "the app locked during it", isInFront: false, isLocked: true, opens: ["a"]),
      ReturnRow(
        testDescription: "ended away, after the lock", isInFront: false, isLocked: true,
        endsAway: true, opens: ["a"]),
      ReturnRow(testDescription: "needs a subscription", failure: .needsSubscription),
      ReturnRow(
        testDescription: "a second caller still rings",
        steps: [(.unlocking, "a"), (.active, "a"), (.ringing, "b")]),
      ReturnRow(
        testDescription: "a second caller was answered after the first",
        steps: [
          (.unlocking, "a"), (.active, "a"), (.ringing, "b"), (.accepting, "b"), (.active, "b"),
          (.ended, "b"),
        ], opens: ["b"]),
      ReturnRow(
        testDescription: "a second caller gave up",
        steps: [(.unlocking, "a"), (.active, "a"), (.ringing, "b"), (.ended, "b")], opens: ["a"]),
      ReturnRow(
        testDescription: "a call of the open app after it",
        steps: [
          (.unlocking, "a"), (.active, "a"), (.ended, "a"), (.ringing, "b"), (.accepting, "b"),
          (.active, "b"), (.ended, "b"),
        ]),
    ])
  func chatAfterTheCall(row: ReturnRow) async {
    let (stream, continuation) = AsyncStream<CallState>.makeStream()
    var onScreen = row.isOnScreen
    var opened: [String] = []
    var isOver = false
    let model = CallScreenModel(
      calls: FakeCalls(stream: stream), isOnScreen: { onScreen }, isInFront: { row.isInFront },
      isLocked: { row.isLocked }, endedShown: { while !isOver { await Task.yield() } },
      onReturn: { opened.append($0) })
    let task = Task { await model.observe() }
    defer { task.cancel() }

    for (phase, chat) in row.steps {
      var next = CallState.at(phase, phase == .ended ? .answered : nil)
      next.callID = chat
      next.direction = row.direction
      next.failure = phase == .ended ? row.failure : nil
      next.peer = CallPeer(
        conversationID: chat, ourDid: "did:peer:2.ours", peerDid: "did:peer:2.theirs",
        displayName: "Ana")
      // The app comes to the front for the call itself
      if phase == .active { onScreen = true }
      if phase == .ended, row.endsAway { onScreen = false }
      continuation.yield(next)
      while model.state != next { await Task.yield() }
    }
    if !row.endsAway { #expect(opened.isEmpty) }
    isOver = true
    await model.hideTask?.value

    #expect(opened == row.opens)
  }
}
