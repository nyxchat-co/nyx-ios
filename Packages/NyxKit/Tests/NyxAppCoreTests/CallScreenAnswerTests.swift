import NyxCallProtocol
import NyxDomain
import Testing
import os

@testable import NyxAppCore

/// What a tap on an answer or on the IP question asks of the calls.
@MainActor
struct CallScreenAnswerTests {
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
        var ringing = CallState.at(.ringing)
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
    var ringing = CallState.at(.ringing)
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
    var ringing = CallState.at(.ringing)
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
    var active = CallState.at(.active)
    active.isNamed = isNamed
    active.waiting = WaitingCall(callID: "c2", peer: CallPeer.ana, media: [.audio])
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
    var active = CallState.at(.active)
    active.callID = "c1"
    active.isNamed = false
    active.waiting = WaitingCall(callID: "c2", peer: CallPeer.ana, media: [.audio])
    continuation.yield(active)
    while model.state.waiting == nil { await Task.yield() }
    model.endAndAnswerWaiting()
    for _ in 0..<200 where log.withLock({ $0.isEmpty }) { await Task.yield() }

    var next = active
    switch row {
    case .stillWaits: break
    case .ringsNext:
      next = CallState.at(.pendingUnlock)
      next.callID = "c2"
      next.direction = .incoming
      next.isNamed = false
    case .replaced: next.waiting = WaitingCall(callID: "c3", peer: CallPeer.ana, media: [.audio])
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
}
