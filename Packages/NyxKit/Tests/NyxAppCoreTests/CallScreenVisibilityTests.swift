import NyxCallProtocol
import NyxDomain
import NyxTestSupport
import Testing

@testable import NyxAppCore

/// Whether the call screen is up, from a ring to the end of its call.
@MainActor
struct CallScreenVisibilityTests {
  /// What happens to the screen, one step after another.
  enum Step: Sendable {
    case state(CallPhase)
    case offScreen
    /// The app comes on screen.
    case onScreen
    case leftScreen
    case ringWaitIsOver
    case endedShownIsOver
  }

  struct Row: Sendable, CustomTestStringConvertible {
    let testDescription: String
    let steps: [(Step, CallVisibility)]
  }

  @Test(
    "where the screen is, step by step",
    arguments: [
      Row(
        testDescription: "a ring of the open app",
        steps: [
          (.state(.ringing), .shown), (.state(.ended), .endedShown), (.endedShownIsOver, .hidden),
        ]),
      Row(
        testDescription: "a ring from before the app was on screen",
        steps: [
          (.offScreen, .hidden), (.state(.ringing), .ringUnseen), (.onScreen, .ringUnseen),
          (.ringWaitIsOver, .shown),
        ]),
      Row(
        testDescription: "answered at the PIN",
        steps: [
          (.offScreen, .hidden), (.state(.pendingUnlock), .ringUnseen),
          (.state(.unlocking), .shown), (.onScreen, .shown), (.state(.active), .shown),
          (.state(.ended), .endedShown), (.endedShownIsOver, .returning("c2")),
        ]),
      Row(
        testDescription: "answered from outside, left with the ended screen",
        steps: [
          (.state(.unlocking), .shown), (.state(.active), .shown), (.state(.ended), .endedShown),
          (.leftScreen, .returning("c2")), (.leftScreen, .hidden), (.state(.ended), .hidden),
        ]),
      Row(
        testDescription: "a ring that ends with the app away",
        steps: [
          (.state(.ringing), .shown), (.offScreen, .shown), (.leftScreen, .ringUnseen),
          (.state(.ended), .hidden),
        ]),
    ])
  func whereTheScreenIs(row: Row) async {
    let (stream, continuation) = AsyncStream<CallState>.makeStream()
    let (ringWaits, ringWait) = AsyncStream<Void>.makeStream()
    var onScreen = true
    var isOver = false
    let model = CallScreenModel(
      calls: FakeCalls(stream: stream), isOnScreen: { onScreen },
      ringWait: { for await _ in ringWaits { break } },
      endedShown: { while !isOver { await Task.yield() } })
    let task = Task { await model.observe() }
    defer { task.cancel() }
    // The screen watches from before the call: what it sees first began without it
    continuation.yield(CallState.at(.idle))

    for (index, (step, visibility)) in row.steps.enumerated() {
      switch step {
      case .state(let phase):
        var next = CallState.at(phase)
        next.callID = "c2"
        next.direction = .incoming
        next.peer = CallPeer.ana
        // Each update is told from the one before it
        next.connectedAtMs = Int64(index)
        continuation.yield(next)
        while model.state != next { await Task.yield() }
      case .offScreen: onScreen = false
      case .onScreen:
        onScreen = true
        model.cameOnScreen()
      case .leftScreen: model.leftScreen()
      case .ringWaitIsOver:
        ringWait.yield()
        await waitUntil { model.visibility != .ringUnseen }
      case .endedShownIsOver:
        isOver = true
        await model.hideTask?.value
      }
      #expect(model.visibility == visibility, "after step \(index)")
    }
    continuation.finish()
  }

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

  @Test("a CallKit decline after an in-app decline stays hidden")
  func secondSystemDeclineStaysHidden() async {
    let shown = await shownAfter(
      [
        CallState.at(.ringing), CallState.at(.ended, .declined),
        CallState.at(.ringing), CallState.at(.ended, .declined),
      ], decliningInAppBefore: [1])
    #expect(shown == [true, true, true, false])
  }

  @Test(
    "a call that ends in the background shows no ended screen, unless it needs a subscription",
    arguments: [
      (true, nil, true), (false, nil, false), (false, .needsSubscription, true),
    ] as [(Bool, CallFailure?, Bool)])
  func endInTheBackground(isOnScreen: Bool, failure: CallFailure?, shows: Bool) async {
    var ended = CallState.at(.ended, .missed)
    ended.failure = failure
    // The second update of the same end comes with the app back on screen
    var again = ended
    again.outcome = .failed
    var onScreen = isOnScreen
    let shown = await shownAfter(
      [CallState.at(.ringing), ended, again], isOnScreen: { onScreen },
      afterEach: { if $0.state.phase == .ended { onScreen = true } })
    #expect(shown == [true, shows, shows])
  }

  @Test(
    "an ended call goes from the screen with the app, unless it needs a subscription",
    arguments: [(nil, false), (.needsSubscription, true)] as [(CallFailure?, Bool)])
  func leavingAfterTheEnd(failure: CallFailure?, shows: Bool) async {
    var ended = CallState.at(.ended, .answered)
    ended.failure = failure
    let shown = await shownAfter(
      [CallState.at(.active), ended], afterEach: { $0.leftScreen() })
    #expect(shown == [true, shows])
  }

  @Test(
    "a ring from before the app came on screen shows once it goes on there, and its end does not",
    arguments: [CallPhase.pendingUnlock, .ringing], [RingStart.offScreen, .beforeTheScreen, .left])
  func ringFromBefore(phase: CallPhase, start: RingStart) async {
    var ringing = CallState.at(phase)
    ringing.direction = .incoming
    for goesOn in [true, false] {
      let (stream, continuation) = AsyncStream<CallState>.makeStream()
      let (ringWaits, ringWait) = AsyncStream<Void>.makeStream()
      var onScreen = start != .offScreen
      let model = CallScreenModel(
        calls: FakeCalls(stream: stream), isOnScreen: { onScreen },
        ringWait: { for await _ in ringWaits { break } })
      let task = Task { await model.observe() }
      if start != .beforeTheScreen { continuation.yield(CallState.at(.idle)) }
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
        ringWait.yield()
        await waitUntil { model.isVisible }
      } else {
        continuation.yield(CallState.at(.ended, .missed))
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
    var ringing = CallState.at(.ringing)
    ringing.direction = .incoming
    let shown = await shownAfter([
      CallState.at(.idle), ringing, CallState.at(.ended, .missed),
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
    var ringing = CallState.at(.ringing)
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
    var ended = CallState.at(.ended, .failed)
    ended.failure = .needsSubscription
    continuation.yield(CallState.at(.preparing))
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

  @Test("a late observer of an already ended call shows nothing")
  func lateObserverShowsNothing() async {
    let shown = await shownAfter([CallState.at(.ended, .declined)])
    #expect(shown == [false])
  }
}
