import NyxCallProtocol
import NyxDomain
import NyxTestSupport
import SwiftUI
import Testing
import os

@testable import NyxAppCore

/// Whether the call screen comes up for a call that ended as declined.
struct CallScreenDeclineTests {
  private static func ended(_ outcome: CallOutcome) -> CallState {
    var state = CallState()
    state.phase = .ended
    state.outcome = outcome
    return state
  }

  @Test(
    "a ring declined outside the screen's own button opens nothing",
    arguments: [
      (CallPhase.ringing, CallOutcome.declined, false, true),
      (.pendingUnlock, .declined, false, true),
      (.ringing, .declined, true, false),
      (.ringing, .missed, false, false),
      (.active, .declined, false, false),
    ])
  func systemDeclineOpensNothing(
    before: CallPhase, outcome: CallOutcome, declinedHere: Bool, hidden: Bool
  ) {
    #expect(
      CallScreenModel.declinedElsewhere(
        before: before, Self.ended(outcome), declinedHere: declinedHere) == hidden)
  }
}

/// The screen model driven by the states a facade publishes.
@MainActor
struct CallScreenObserveTests {
  private static func state(_ phase: CallPhase, _ outcome: CallOutcome? = nil) -> CallState {
    var state = CallState()
    state.phase = phase
    state.outcome = outcome
    return state
  }

  /// Publishes `phases` one by one and returns whether the screen showed after each.
  private static func visibility(
    _ phases: [CallState], decliningInAppBefore: Set<Int> = [],
    isOnScreen: @escaping @MainActor () -> Bool = { true },
    afterEach: (CallScreenModel) -> Void = { _ in }
  ) async -> [Bool] {
    let (stream, continuation) = AsyncStream<CallState>.makeStream()
    let model = CallScreenModel(calls: FakeCalls(stream: stream), isOnScreen: isOnScreen)
    let task = Task { await model.observe() }
    var shown: [Bool] = []
    for (index, next) in phases.enumerated() {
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

  @Test("an answer waits for the microphone", arguments: [true, false])
  func answerWaitsForTheMicrophone(granted: Bool) async {
    var asked = 0
    await confirmation(expectedCount: granted ? 1 : 0) { answered in
      let (stream, _) = AsyncStream<CallState>.makeStream()
      let model = CallScreenModel(
        calls: FakeCalls(stream: stream, answered: { answered() }),
        microphone: {
          asked += 1
          return granted
        })
      model.answer([.audio])
      while asked == 0 { await Task.yield() }
      for _ in 0..<20 { await Task.yield() }
    }
  }

  @Test("an answer goes to the call it was given to", arguments: ["c1", "c2"])
  func answerIsForItsCall(ringingAtTheEnd: String) async {
    await confirmation(expectedCount: ringingAtTheEnd == "c1" ? 1 : 0) { answered in
      let (stream, continuation) = AsyncStream<CallState>.makeStream()
      let (question, reply) = AsyncStream<Void>.makeStream()
      let model = CallScreenModel(
        calls: FakeCalls(stream: stream, answered: { answered() }),
        microphone: {
          for await _ in question {}
          return true
        })
      let task = Task { await model.observe() }
      for callID in ["c1", ringingAtTheEnd] {
        if model.state.callID == "c1" { model.answer([.audio]) }
        var ringing = Self.state(.ringing)
        ringing.callID = callID
        continuation.yield(ringing)
        while model.state.callID != callID { await Task.yield() }
      }
      reply.finish()
      for _ in 0..<50 { await Task.yield() }
      continuation.finish()
      task.cancel()
    }
  }

  struct ConfirmRow: Sendable, CustomTestStringConvertible {
    let testDescription: String
    let question: CallQuestion
    var microphone = true
    let asked: [String]
  }

  @Test(
    "what the person agrees to goes to the call of the question",
    arguments: [
      ConfirmRow(
        testDescription: "tapped here",
        question: .ipWarning(callID: "c1", media: [.audio], heldBySystem: false),
        asked: ["confirm c1", "answer"]),
      ConfirmRow(
        testDescription: "tapped here, the microphone refused",
        question: .ipWarning(callID: "c1", media: [.audio], heldBySystem: false),
        microphone: false, asked: ["cancel"]),
      ConfirmRow(
        testDescription: "held by the system, the microphone refused",
        question: .ipWarning(callID: "c1", media: [.audio], heldBySystem: true),
        microphone: false, asked: ["confirm c1", "answer"]),
      ConfirmRow(
        testDescription: "a ring not read yet",
        question: .ipWarning(callID: nil, media: [.audio], heldBySystem: true),
        asked: ["confirm nil"]),
      ConfirmRow(
        testDescription: "the waiting call", question: .waitingIpWarning(callID: "c2"),
        asked: ["confirm c2", "end and answer c2"]),
    ])
  func confirmingTheQuestion(row: ConfirmRow) async {
    let (stream, continuation) = AsyncStream<CallState>.makeStream()
    let log = OSAllocatedUnfairLock(initialState: [String]())
    let model = CallScreenModel(
      calls: FakeCalls(stream: stream, asked: { line in log.withLock { $0.append(line) } }),
      microphone: { row.microphone })
    let task = Task { await model.observe() }
    defer { task.cancel() }
    var ringing = Self.state(.ringing)
    if case .ipWarning(let callID, _, _) = row.question { ringing.callID = callID }
    ringing.question = row.question
    continuation.yield(ringing)
    while model.state.question == nil { await Task.yield() }

    model.confirmWarning()
    for _ in 0..<200 where log.withLock({ $0.count }) < row.asked.count { await Task.yield() }

    #expect(log.withLock { $0 } == row.asked)
    continuation.finish()
  }

  @Test("a refused microphone does not decline an answer the system took while it was asked")
  func refusalAfterTheSystemAnswered() async {
    let (stream, continuation) = AsyncStream<CallState>.makeStream()
    let (prompted, prompt) = AsyncStream<Void>.makeStream()
    let (refused, refusal) = AsyncStream<Void>.makeStream()
    let log = OSAllocatedUnfairLock(initialState: [String]())
    let model = CallScreenModel(
      calls: FakeCalls(stream: stream, asked: { line in log.withLock { $0.append(line) } }),
      microphone: {
        prompt.yield()
        for await _ in refused { break }
        return false
      })
    let task = Task { await model.observe() }
    defer { task.cancel() }
    var ringing = Self.state(.ringing)
    ringing.callID = "c1"
    ringing.question = .ipWarning(callID: "c1", media: [.audio], heldBySystem: false)
    continuation.yield(ringing)
    while model.state.question == nil { await Task.yield() }

    model.confirmWarning()
    for await _ in prompted { break }
    ringing.question = .ipWarning(callID: "c1", media: [.audio], heldBySystem: true)
    continuation.yield(ringing)
    while model.state.question != ringing.question { await Task.yield() }
    refusal.yield()
    for _ in 0..<200 { await Task.yield() }

    #expect(log.withLock { $0 }.isEmpty)
    continuation.finish()
  }

  @Test("a tap on the second caller says at once that it was answered", arguments: [true, false])
  func waitingAnswerIsSaidAtTheTap(isNamed: Bool) async {
    let (stream, continuation) = AsyncStream<CallState>.makeStream()
    let log = OSAllocatedUnfairLock(initialState: [String]())
    let model = CallScreenModel(
      calls: FakeCalls(stream: stream, asked: { line in log.withLock { $0.append(line) } }),
      microphone: { false })
    let task = Task { await model.observe() }
    defer { task.cancel() }
    var active = Self.state(.active)
    active.isNamed = isNamed
    active.waiting = WaitingCall(callID: "c2", peer: Self.peer, media: [.audio])
    continuation.yield(active)
    while model.state.waiting == nil { await Task.yield() }

    model.endAndAnswerWaiting()
    for _ in 0..<200 where log.withLock({ $0.isEmpty }) { await Task.yield() }

    #expect(log.withLock { $0 } == ["pending c2"])
    #expect(model.isWaitingPinPending == !isNamed)
    continuation.finish()
  }

  /// Where the tapped second caller is by the time the PIN is entered.
  enum AfterTheTap: CaseIterable { case stillWaits, ringsNext, replaced }

  @Test(
    "the PIN answers the second caller the person tapped, wherever it is by then, and no other",
    arguments: AfterTheTap.allCases)
  func pinAnswersTheTappedCall(_ row: AfterTheTap) async {
    let (stream, continuation) = AsyncStream<CallState>.makeStream()
    let log = OSAllocatedUnfairLock(initialState: [String]())
    let model = CallScreenModel(
      calls: FakeCalls(stream: stream, asked: { line in log.withLock { $0.append(line) } }),
      microphone: { true })
    let task = Task { await model.observe() }
    defer { task.cancel() }
    var active = Self.state(.active)
    active.callID = "c1"
    active.isNamed = false
    active.waiting = WaitingCall(callID: "c2", peer: Self.peer, media: [.audio])
    continuation.yield(active)
    while model.state.waiting == nil { await Task.yield() }
    model.endAndAnswerWaiting()
    for _ in 0..<200 where log.withLock({ $0.isEmpty }) { await Task.yield() }

    var next = active
    switch row {
    case .stillWaits: break
    case .ringsNext:
      next = Self.state(.pendingUnlock)
      next.callID = "c2"
      next.direction = .incoming
      next.isNamed = false
    case .replaced: next.waiting = WaitingCall(callID: "c3", peer: Self.peer, media: [.audio])
    }
    continuation.yield(next)
    while model.state != next { await Task.yield() }
    #expect(model.isWaitingPinPending == (row != .replaced))

    model.pinSucceeded()
    for _ in 0..<200 { await Task.yield() }

    let answers: [AfterTheTap: [String]] = [
      .stillWaits: ["end and answer c2"], .ringsNext: ["answer"], .replaced: [],
    ]
    #expect(log.withLock { $0 } == ["pending c2"] + (answers[row] ?? []))
    #expect(!model.isWaitingPinPending)
    continuation.finish()
  }

  @Test(
    "a waiting call that is answered, or rings as the first ends, shows with the camera off",
    arguments: [CallPhase.accepting, .ringing])
  func nextCallStartsWithoutTheCamera(phase: CallPhase) async {
    var (preparing, first, second) = (
      Self.state(.preparing), Self.state(.active), Self.state(phase)
    )
    preparing.media = [.audio, .video]
    first.callID = "c1"
    first.isMuted = true
    first.waiting = WaitingCall(callID: "c2", peer: Self.peer, media: [.audio])
    second.callID = "c2"
    second.direction = .incoming
    var controls: [[Bool]] = []
    let shown = await Self.visibility(
      [preparing, first, second], afterEach: { controls.append([$0.isCameraOn, $0.state.isMuted]) })
    #expect(shown == [true, true, true])
    #expect(controls == [[true, false], [true, true], [false, false]])
  }

  private static let peer = CallPeer(
    conversationID: "c2", ourDid: "did:peer:2.ours", peerDid: "did:peer:2.theirs",
    displayName: "Ana")

  @Test(
    "a second caller shows beside a call that is on, and beside one that rings only when it is named",
    arguments: [
      (CallPhase.active, false, true), (.offered, false, true), (.ringing, true, true),
      (.ringing, false, false), (.unlocking, false, false),
    ])
  func secondCaller(phase: CallPhase, isNamed: Bool, shows: Bool) async {
    var state = Self.state(phase)
    state.isNamed = isNamed
    state.waiting = WaitingCall(callID: "c2", peer: Self.peer, media: [.audio])
    _ = await Self.visibility(
      [state], afterEach: { #expect(($0.secondCaller != nil) == shows) })
  }

  @Test(
    "Hang up and the answer handle stay on a small screen beside a second caller, whatever the text size",
    arguments: [CallPhase.active, .ringing], [DynamicTypeSize.large, .accessibility5])
  func controlsBesideASecondCaller(phase: CallPhase, textSize: DynamicTypeSize) async {
    let phone = CGSize(width: 375, height: 667)
    func lowestRows(of state: CallState) async -> Int {
      var rows = 0
      _ = await Self.visibility(
        [state],
        afterEach: { model in
          let screen = CallScreen(model: model, pin: { AnyView(EmptyView()) })
            .environment(\.dynamicTypeSize, textSize)
          let colour: UInt32 = phase == .active ? 0xE22B1F : 0x84D25D
          let snapshot = ViewSnapshot(screen, size: phone)
          rows = (400..<667).count {
            snapshot.count(near: colour, in: CGRect(x: 0, y: $0, width: 375, height: 1)) > 0
          }
        })
      return rows
    }
    var state = Self.state(phase)
    state.isNamed = true
    state.direction = .incoming
    state.peer = Self.peer
    state.waiting = WaitingCall(callID: "c3", peer: Self.peer, media: [.audio])
    #expect(await lowestRows(of: state) >= 60)
  }

  @Test("a CallKit decline after an in-app decline stays hidden")
  func secondSystemDeclineStaysHidden() async {
    let shown = await Self.visibility(
      [
        Self.state(.ringing), Self.state(.ended, .declined),
        Self.state(.ringing), Self.state(.ended, .declined),
      ], decliningInAppBefore: [1])
    #expect(shown == [true, true, true, false])
  }

  @Test("a call after one that flipped to the back camera shows isFrontCamera == true")
  func nextCallStartsOnTheFrontCamera() async {
    let (stream, continuation) = AsyncStream<CallState>.makeStream()
    let model = CallScreenModel(calls: FakeCalls(stream: stream))
    let task = Task { await model.observe() }
    var first = Self.state(.active)
    first.callID = "first"
    continuation.yield(first)
    while model.state.callID != "first" { await Task.yield() }
    model.isFrontCamera = false

    var second = Self.state(.ringing)
    second.callID = "second"
    continuation.yield(second)
    while model.state.callID != "second" { await Task.yield() }

    #expect(model.isFrontCamera)
    continuation.finish()
    task.cancel()
  }

  @Test(
    "a call that ends in the background shows no ended screen, unless it needs a subscription",
    arguments: [
      (true, nil, true), (false, nil, false), (false, .needsSubscription, true),
    ] as [(Bool, CallFailure?, Bool)])
  func endInTheBackground(isOnScreen: Bool, failure: CallFailure?, shows: Bool) async {
    var ended = Self.state(.ended, .missed)
    ended.failure = failure
    // The second update of the same end comes with the app back on screen
    var again = ended
    again.outcome = .failed
    var onScreen = isOnScreen
    let shown = await Self.visibility(
      [Self.state(.ringing), ended, again], isOnScreen: { onScreen },
      afterEach: { if $0.state.phase == .ended { onScreen = true } })
    #expect(shown == [true, shows, shows])
  }

  @Test(
    "an ended call goes from the screen with the app, unless it needs a subscription",
    arguments: [(nil, false), (.needsSubscription, true)] as [(CallFailure?, Bool)])
  func leavingAfterTheEnd(failure: CallFailure?, shows: Bool) async {
    var ended = Self.state(.ended, .answered)
    ended.failure = failure
    let shown = await Self.visibility(
      [Self.state(.active), ended], afterEach: { $0.leftScreen() })
    #expect(shown == [true, shows])
  }

  @Test(
    "a ring from before the app came on screen shows once it goes on there, and its end does not",
    arguments: [CallPhase.pendingUnlock, .ringing], [RingStart.offScreen, .beforeTheScreen, .left])
  func ringFromBefore(phase: CallPhase, start: RingStart) async {
    var ringing = Self.state(phase)
    ringing.direction = .incoming
    for goesOn in [true, false] {
      let (stream, continuation) = AsyncStream<CallState>.makeStream()
      var onScreen = start != .offScreen
      let model = CallScreenModel(calls: FakeCalls(stream: stream), isOnScreen: { onScreen })
      let task = Task { await model.observe() }
      if start != .beforeTheScreen { continuation.yield(Self.state(.idle)) }
      continuation.yield(ringing)
      while model.state.phase != phase { await Task.yield() }
      if start == .left {
        #expect(model.isVisible)
        model.leftScreen()
      }
      onScreen = true
      model.cameOnScreen()
      #expect(!model.isVisible)

      if goesOn {
        for _ in 0..<600 where !model.isVisible { try? await Task.sleep(for: .milliseconds(5)) }
      } else {
        continuation.yield(Self.state(.ended, .missed))
        while model.state.phase != .ended { await Task.yield() }
      }
      #expect(model.isVisible == goesOn)
      continuation.finish()
      task.cancel()
    }
  }

  enum RingStart { case offScreen, beforeTheScreen, left }

  @Test("a ring that ends on the open app shows its end")
  func ringWatchedToItsEnd() async {
    var ringing = Self.state(.ringing)
    ringing.direction = .incoming
    let shown = await Self.visibility([
      Self.state(.idle), ringing, Self.state(.ended, .missed),
    ])
    #expect(shown == [false, true, true])
  }

  @Test("an answer held for the IP warning shows at once when the app comes on screen")
  func heldAnswerShowsAtOnce() async {
    let (stream, continuation) = AsyncStream<CallState>.makeStream()
    var onScreen = false
    let model = CallScreenModel(calls: FakeCalls(stream: stream), isOnScreen: { onScreen })
    let task = Task { await model.observe() }
    defer { task.cancel() }
    var ringing = Self.state(.ringing)
    ringing.direction = .incoming
    ringing.callID = "c1"
    ringing.question = .ipWarning(callID: "c1", media: [.audio], heldBySystem: true)
    continuation.yield(ringing)
    while model.state.question == nil { await Task.yield() }
    #expect(!model.isVisible)

    onScreen = true
    model.cameOnScreen()

    #expect(model.isVisible)
    continuation.finish()
  }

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
      var next = Self.state(phase, phase == .ended ? .answered : nil)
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

  @Test("a call that ended shows its end once, and asks for a subscription once")
  func endShowsOnce() async {
    let (stream, continuation) = AsyncStream<CallState>.makeStream()
    var isOver = false
    var asked = 0
    let model = CallScreenModel(
      calls: FakeCalls(stream: stream), endedShown: { while !isOver { await Task.yield() } },
      onNeedsSubscription: { asked += 1 })
    let task = Task { await model.observe() }
    defer { task.cancel() }
    var ended = Self.state(.ended, .failed)
    ended.failure = .needsSubscription
    continuation.yield(Self.state(.preparing))
    continuation.yield(ended)
    ended.isMuted = true
    continuation.yield(ended)
    while !model.state.isMuted { await Task.yield() }
    #expect(model.isVisible)
    isOver = true
    await model.hideTask?.value

    ended.isMuted = false
    continuation.yield(ended)
    while model.state.isMuted { await Task.yield() }

    #expect(!model.isVisible)
    #expect(asked == 1)
  }

  @Test(
    "a call that comes in starts with the camera off, and one that glare made keeps it",
    arguments: [
      (CallPhase.ended, CallPhase.pendingUnlock, false), (.active, .ringing, false),
      (.offered, .accepting, true),
    ])
  func cameraOfTheNextCall(before: CallPhase, next: CallPhase, isOn: Bool) async {
    var (placed, first, second) = (Self.state(.preparing), Self.state(before), Self.state(next))
    placed.callID = "c1"
    placed.media = [.audio, .video]
    first.callID = "c1"
    second.callID = next == .pendingUnlock ? nil : "c2"
    second.direction = .incoming
    var cameras: [Bool] = []
    _ = await Self.visibility(
      [placed, first, second], afterEach: { cameras.append($0.isCameraOn) })
    #expect(cameras == [true, true, isOn])
  }

  @Test("a late observer of an already ended call shows nothing")
  func lateObserverShowsNothing() async {
    let shown = await Self.visibility([Self.state(.ended, .declined)])
    #expect(shown == [false])
  }
}

private struct FakeCalls: CallsFacade {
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
