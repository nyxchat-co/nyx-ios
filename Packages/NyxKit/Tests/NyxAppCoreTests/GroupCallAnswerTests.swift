import FeatureLock
import Foundation
import NyxDomain
import NyxGroupCall
import NyxTestSupport
import Testing
import os

@testable import NyxAppCore

/// The answered ring of a group call until the join has it: who ends its system call, and when.
@Suite(.timeLimit(.minutes(1)))
struct GroupCallAnswerTests {
  private static let uuid = UUID()

  enum Then: Sendable {
    case nothing, confirmed, cancelled, unanswered, outOfTime, callOver, endedOnTheSystem
    case takenByTheChat
  }

  struct Row: Sendable, CustomTestStringConvertible {
    let testDescription: String
    var entry = GroupCallEntry.needsIpWarning
    var isLive = true
    var isAppActive = true
    var then = Then.nothing
    /// Each join, with whether the IP question was accepted, and each end of the system call.
    let log: [String]
    var isHeld = false
    var notice: [Bool] = []
    var failure: GroupCallFailure?
  }

  static let rows = [
    Row(testDescription: "started", entry: .started(callId: "c"), log: ["join false"]),
    Row(testDescription: "asks in the open app", log: ["join false"], isHeld: true),
    Row(
      testDescription: "asks an app that is behind, which a notice says", isAppActive: false,
      log: ["join false"], isHeld: true, notice: [true]),
    Row(
      testDescription: "accepted", isAppActive: false, then: .confirmed,
      log: ["join false", "join true"], notice: [true, false]),
    Row(
      testDescription: "turned down", isAppActive: false, then: .cancelled,
      log: ["join false", "end unanswered"], notice: [true, false]),
    Row(
      testDescription: "not answered in 60 s", then: .unanswered,
      log: ["join false", "end unanswered"], notice: [false]),
    Row(
      testDescription: "not answered in the time the system runs an app that is behind",
      isAppActive: false, then: .outOfTime,
      log: ["join false", "end unanswered"], notice: [true, false]),
    Row(
      testDescription: "the call ended meanwhile", then: .callOver,
      log: ["join false", "end unanswered"], notice: [false], failure: .gone),
    Row(
      testDescription: "ended on the system, which knows it", then: .endedOnTheSystem,
      log: ["join false"], notice: [false]),
    Row(
      testDescription: "joined in the chat", then: .takenByTheChat, log: ["join false"],
      notice: [false]),
    Row(
      testDescription: "over before the question", isLive: false,
      log: ["join false", "end failed"], failure: .gone),
    Row(
      testDescription: "not joined", entry: .failed(.unavailable),
      log: ["join false", "end failed"], failure: .unavailable),
    Row(
      testDescription: "the microphone refused, which the app has said", entry: .microphoneRefused,
      log: ["join false", "end failed"]),
  ]

  @Test(
    "an answered ring keeps its system call until the call has it or the person gives up",
    arguments: rows)
  func keepsTheSystemCall(row: Row) async {
    let log = Lines()
    let notice = OSAllocatedUnfairLock(initialState: [Bool]())
    let (time, timePasses) = AsyncStream.makeStream(of: Void.self)
    let background = StubBackgroundTime(log: log)
    let answer = GroupCallAnswer(
      ports: GroupCallAnswer.Ports(
        join: { _, warned, ring in
          #expect(ring.system == Self.uuid)
          log.add("join \(warned)")
          return warned ? .started(callId: "c") : row.entry
        },
        isLive: { _ in row.isLive }, isLocked: { false },
        end: { uuid, reason in
          #expect(uuid == Self.uuid)
          log.add("end \(reason)")
        },
        hangUp: { _ in }, leavesTor: { true }, isAppActive: { row.isAppActive },
        showConfirmNeeded: { shown in notice.withLock { $0.append(shown) } },
        backgroundTime: background, nowMs: { 0 },
        sleep: {
          #expect($0 == 60_000)
          for await _ in time { break }
        }))
    let held = OSAllocatedUnfairLock<String?>(initialState: nil)
    let observing = Task {
      for await next in await answer.observe() {
        held.withLock { $0 = next?.asks == true ? next?.callId : nil }
      }
    }
    let failure = Task { await answer.failures.read().first { _ in true } }
    defer {
      observing.cancel()
      failure.cancel()
    }

    await answer.answered(callId: "c", system: Self.uuid)
    let asks = row.isHeld || row.then != .nothing
    await waitUntil {
      log.all.first == "join false" && (held.withLock { $0 } == "c") == asks
        && (row.isAppActive || notice.withLock { !$0.isEmpty })
    }
    #expect(await answer.isHolding || !asks)
    switch row.then {
    case .nothing: break
    case .confirmed:
      await answer.confirm(callId: "other")
      await answer.confirm(callId: "c")
    case .cancelled: await answer.cancel()
    case .unanswered: timePasses.yield()
    case .outOfTime: await background.runOut()
    case .callOver: await answer.callEnded("c")
    case .endedOnTheSystem: await answer.systemEnded(Self.uuid)
    case .takenByTheChat: #expect(await answer.take("c") == Self.uuid)
    }
    await waitUntil {
      log.all.count >= row.log.count && notice.withLock { $0.count } >= row.notice.count
        && (held.withLock { $0 } == "c") == row.isHeld
    }

    #expect(log.all == row.log)
    #expect(notice.withLock { $0 } == row.notice)
    #expect(await answer.isHolding == row.isHeld)
    await waitUntil { background.isRunning == row.isHeld }
    #expect(background.isRunning == row.isHeld)
    if row.then == .outOfTime { #expect(await background.linesAtTheEnd == row.log) }
    if let expected = row.failure { #expect(await failure.value == expected) }
  }

  @Test(
    "an answer hung up while it is joined asks nothing and says no failure, whatever the join finds",
    arguments: [uuid, nil], [GroupCallEntry.needsIpWarning, .replaced, .failed(.unavailable)])
  func hungUpWhileJoining(system: UUID?, entry: GroupCallEntry) async {
    let log = Lines()
    let (joined, joins) = AsyncStream.makeStream(of: Void.self)
    let answer = GroupCallAnswer(
      ports: GroupCallAnswer.Ports(
        join: { _, _, _ in
          log.add("join")
          for await _ in joined { break }
          return entry
        },
        isLive: { _ in true }, isLocked: { false }, end: { _, reason in log.add("end \(reason)") },
        hangUp: { _ in log.add("hang up") }, leavesTor: { true }, isAppActive: { true },
        showConfirmNeeded: { _ in }, backgroundTime: StubBackgroundTime(log: log), nowMs: { 0 },
        sleep: { _ in try? await Task.sleep(for: .seconds(60)) }))
    let failure = OSAllocatedUnfairLock<GroupCallFailure?>(initialState: nil)
    let failures = Task {
      for await next in await answer.failures.read() { failure.withLock { $0 = next } }
    }
    defer { failures.cancel() }
    await answer.answered(callId: "c", system: system)
    await waitUntil { log.all == ["join"] }

    await answer.decline()
    joins.finish()
    try? await Task.sleep(for: .milliseconds(50))

    #expect(await !answer.isHolding)
    #expect(log.all == (system == nil ? ["join"] : ["join", "hang up"]))
    #expect(failure.withLock { $0 } == nil)
  }

  @Test(
    "a locked app joins nothing, on an Answer or on the IP question accepted",
    arguments: [true, false])
  func lockedJoinsNothing(atTheAnswer: Bool) async {
    let log = Lines()
    let locked = OSAllocatedUnfairLock(initialState: atTheAnswer)
    let answer = GroupCallAnswer(
      ports: GroupCallAnswer.Ports(
        join: { _, warned, _ in
          log.add("join \(warned)")
          return warned ? .started(callId: "c") : .needsIpWarning
        },
        isLive: { _ in true }, isLocked: { locked.withLock { $0 } },
        end: { _, reason in log.add("end \(reason)") }, hangUp: { _ in }, leavesTor: { true },
        isAppActive: { true }, showConfirmNeeded: { _ in }, nowMs: { 0 },
        sleep: { _ in try? await Task.sleep(for: .seconds(60)) }))

    await answer.answered(callId: "c", system: Self.uuid)
    if !atTheAnswer {
      await waitUntil { log.all == ["join false"] }
      locked.withLock { $0 = true }
      await answer.confirm(callId: "c")
    }
    await waitUntil { log.all.last == "end failed" }

    #expect(log.all == (atTheAnswer ? ["end failed"] : ["join false", "end failed"]))
    #expect(await !answer.isHolding)
  }

  @Test("an erase gives up the held answer and forgets the ones before it")
  func forgetsAnswers() async {
    let answer = GroupCallAnswer(
      ports: GroupCallAnswer.Ports(
        join: { _, _, _ in .needsIpWarning }, isLive: { _ in true }, isLocked: { false },
        end: { _, _ in }, hangUp: { _ in }, leavesTor: { true }, isAppActive: { true },
        showConfirmNeeded: { _ in }, nowMs: { 0 },
        sleep: { _ in try? await Task.sleep(for: .seconds(60)) }))
    await answer.answered(callId: "c", system: Self.uuid)
    for await held in await answer.observe() where held?.asks == true { break }

    await answer.forget()

    #expect(await !answer.isHolding)
    #expect(await answer.answeredAt(callId: "c") == nil)
  }

  @MainActor
  @Test("the answers and the push's ring are made without the session, as in a locked launch")
  func madeWhileLocked() throws {
    let container = try ContainerHarness().container

    _ = container.groupCallAnswer
    _ = container.groupRings

    #expect(!container.isSessionOpened)
  }
}

extension GroupCallAnswer {
  /// The answers over `facade`, with the app in front and its calls live.
  static func over(
    _ facade: any GroupCallsFacade, end: @escaping @Sendable (UUID) -> Void = { _ in }
  ) -> GroupCallAnswer {
    GroupCallAnswer(
      ports: Ports(
        join: { await facade.join(callId: $0, warned: $1, from: .ring($2)) }, isLive: { _ in true },
        isLocked: { false },
        end: { uuid, _ in end(uuid) }, hangUp: { _ in }, leavesTor: { true }, isAppActive: { true },
        showConfirmNeeded: { _ in },
        nowMs: { 0 }))
  }
}

/// The background time of a held answer, and what `log` held as it was given back.
@MainActor
private final class StubBackgroundTime: AppLockBackgroundTime {
  private let log: Lines
  private var expiration: (@MainActor () -> Void)?
  private(set) var linesAtTheEnd: [String]?
  private let running = OSAllocatedUnfairLock(initialState: false)
  nonisolated var isRunning: Bool { running.withLock { $0 } }

  nonisolated init(log: Lines) { self.log = log }

  func begin(expiration: @escaping @MainActor () -> Void) -> Int? {
    self.expiration = expiration
    running.withLock { $0 = true }
    return 7
  }

  func runOut() { expiration?() }

  func end(_ token: Int) {
    #expect(token == 7)
    linesAtTheEnd = log.all
    running.withLock { $0 = false }
  }
}

/// What a test saw, in order.
final class Lines: Sendable {
  private let lines = OSAllocatedUnfairLock(initialState: [String]())
  var all: [String] { lines.withLock { $0 } }
  func add(_ line: String) { lines.withLock { $0.append(line) } }
}
