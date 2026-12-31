import NyxDomain
import NyxFoundation
import NyxTestSupport
import Testing
import os

@testable import NyxData

/// `DeliveredReceiptBatcher`: the hold, the batch, and what ends or empties it
/// (`docs/protocols/whistles.md`, "Messages, receipts and the ratchet"). nyx-android's
/// `DeliveredReceiptBatcherTest`. The clock is the test's own, so every bound is read as an instant
/// of it, and "nothing yet" as the clock's parked sleepers, never as a short wait.
@Suite(.timeLimit(.minutes(1)))
struct DeliveredReceiptBatcherTests {
  private static let conversation = "conversation-1"
  private static let otherConversation = "conversation-2"
  private static let peer = "did:key:zPeer0000000000000000"
  private static let otherPeer = "did:key:zOtherPeer00000000000"

  /// One call of the repository: when it came, and what it was asked to send.
  private struct Frame: Equatable {
    let at: Duration
    let conversationId: String
    let senderDid: String
    let ids: [String]
  }

  private let clock = TestClock()
  private let repository = FakeMessageRepository()
  private let visibility = FakeAppVisibility()
  private let sink = RecordingLogSink()
  private let sent = OSAllocatedUnfairLock(initialState: [Frame]())
  private let ranges = OSAllocatedUnfairLock(initialState: [ClosedRange<Int64>]())
  private let picked = OSAllocatedUnfairLock(initialState: [Int64]())

  init() {
    let clock = clock
    let sent = sent
    repository.stub { stubs in
      stubs.sendDeliveredReceipt = { conversationId, senderDid, ids in
        let frame = Frame(
          at: clock.now.offset, conversationId: conversationId, senderDid: senderDid, ids: ids)
        sent.withLock { $0.append(frame) }
      }
    }
  }

  private var frames: [Frame] { sent.withLock { $0 } }

  /// A batcher whose holds are `hold(range)` milliseconds, which the test records.
  private func batcher(
    ridesAlong: @escaping @Sendable (String) -> Bool = { _ in false },
    hold: @escaping @Sendable (ClosedRange<Int64>) -> Int64 = { $0.lowerBound }
  ) -> DeliveredReceiptBatcher {
    let ranges = ranges
    let picked = picked
    let repository = repository
    return DeliveredReceiptBatcher(
      messages: { repository }, visibility: visibility, ridesAlong: ridesAlong, clock: clock,
      pickHoldMs: { range in
        let chosen = hold(range)
        ranges.withLock { $0.append(range) }
        picked.withLock { $0.append(chosen) }
        return chosen
      },
      log: NyxLog(.chat, sink: sink, debugLevelsEnabled: true))
  }

  private func frame(_ ms: Int64, _ conversation: String, _ peer: String, _ ids: [String]) -> Frame
  {
    Frame(at: .milliseconds(ms), conversationId: conversation, senderDid: peer, ids: ids)
  }

  /// Returns once `count` frames have been handed to the repository.
  private func waitForFrames(_ count: Int) async -> Bool {
    await waitUntil { frames.count >= count }
  }

  // MARK: - The hold

  @Test("sends a receipt under no mailbox reach, whatever frame began its hold")
  func holdRunsWithNoReach() async throws {
    let reaches = OSAllocatedUnfairLock(initialState: [MailboxReach?]())
    repository.stub { stubs in
      stubs.sendDeliveredReceipt = { _, _, _ in
        reaches.withLock { $0.append(MailboxReach.current) }
      }
    }
    let batcher = batcher()

    MailboxReach.$current.withValue(MailboxReach(mailbox: "did:mb:other")) {
      batcher.enqueue(conversationId: Self.conversation, senderDid: Self.peer, id: "a")
    }
    await clock.waitForSleepers(1)
    clock.advance(by: .seconds(8))

    #expect(await waitUntil { reaches.withLock { !$0.isEmpty } })
    #expect(reaches.withLock { $0.map { $0 == nil } } == [true])
  }

  @Test("should hold a receipt for a random time of 2 to 8 seconds")
  func holdRange() {
    let batcher = batcher()

    batcher.enqueue(conversationId: Self.conversation, senderDid: Self.peer, id: "a")

    #expect(ranges.withLock { $0 } == [2_000...8_000])
  }

  @Test("should hold no longer than a whistle link stays open when nothing moves on it")
  func holdEndsBeforeTheLinkCloses() {
    #expect(
      Duration.milliseconds(DeliveredReceiptBatcher.maxHoldMs) < AppConstants.Whistle.linkIdleClose)
  }

  @Test("should send nothing before the shortest hold, and the frame at exactly it")
  func shortestHold() async throws {
    let batcher = batcher()
    batcher.enqueue(conversationId: Self.conversation, senderDid: Self.peer, id: "a")
    await clock.waitForSleepers(1)

    clock.advance(by: .milliseconds(1_999))

    // The timer is still parked on its 2 000 ms deadline
    #expect(clock.nextDeadline == .at(.milliseconds(2_000)))
    #expect(frames.isEmpty)

    clock.advance(by: .milliseconds(1))
    #expect(await waitForFrames(1))
    #expect(frames == [frame(2_000, Self.conversation, Self.peer, ["a"])])
  }

  @Test("should send the frame at exactly the longest hold and never later")
  func longestHold() async throws {
    let batcher = batcher(hold: { $0.upperBound })
    batcher.enqueue(conversationId: Self.conversation, senderDid: Self.peer, id: "a")
    await clock.waitForSleepers(1)

    clock.advance(by: .milliseconds(7_999))
    #expect(clock.nextDeadline == .at(.milliseconds(8_000)))
    #expect(frames.isEmpty)

    clock.advance(by: .milliseconds(1))
    #expect(await waitForFrames(1))
    #expect(frames == [frame(8_000, Self.conversation, Self.peer, ["a"])])
  }

  @Test("should send every frame of many pairs inside the window, whatever the holds are")
  func manyPairsInsideTheWindow() async throws {
    // Given 200 pairs owed at once, with the holds the system's random gives
    let batcher = batcher(hold: { .random(in: $0) })
    for index in 0..<200 {
      batcher.enqueue(conversationId: "conversation-\(index)", senderDid: Self.peer, id: "id")
    }
    await clock.waitForSleepers(200)

    // When the clock reaches the longest hold
    clock.advance(by: .milliseconds(7_999))
    let before = frames.count
    clock.advance(by: .milliseconds(1))

    // Then every pair went out once, none before its own hold, and the holds are not one value
    #expect(await waitForFrames(200))
    #expect(before <= 200)
    let holds = picked.withLock { $0 }
    #expect(holds.allSatisfy { (2_000...8_000).contains($0) })
    #expect(Set(holds).count > 50)
    #expect(
      frames.map(\.conversationId).sorted() == (0..<200).map { "conversation-\($0)" }.sorted())
  }

  @Test("should draw the holds of the shipped batcher from the whole window, not one value")
  func shippedHoldsAreRandom() async throws {
    // Given the batcher as the container builds it, with only the clock the test's
    let repository = repository
    let batcher = DeliveredReceiptBatcher(
      messages: { repository }, visibility: visibility, ridesAlong: { _ in false }, clock: clock)

    // When 50 pairs owe a receipt
    for index in 0..<50 {
      batcher.enqueue(conversationId: "conversation-\(index)", senderDid: Self.peer, id: "id")
    }
    await clock.waitForSleepers(50)

    // Then every deadline is inside the window, and they are not one instant
    let holds = clock.deadlines.map(\.offset)
    #expect(holds.allSatisfy { $0 >= .milliseconds(2_000) && $0 <= .milliseconds(8_000) })
    #expect(Set(holds).count > 1)
    try await batcher.flushNow()
  }

  @Test("should send the ids that arrive inside one hold as one frame, and not stretch the hold")
  func oneFrameForOneHold() async throws {
    let batcher = batcher()
    batcher.enqueue(conversationId: Self.conversation, senderDid: Self.peer, id: "a")
    await clock.waitForSleepers(1)
    clock.advance(by: .milliseconds(900))
    batcher.enqueue(conversationId: Self.conversation, senderDid: Self.peer, id: "b")
    clock.advance(by: .milliseconds(1_000))
    batcher.enqueue(conversationId: Self.conversation, senderDid: Self.peer, id: "c")

    clock.advance(by: .milliseconds(100))

    // One frame with the three ids, at the end of the first message's hold
    #expect(await waitForFrames(1))
    #expect(frames == [frame(2_000, Self.conversation, Self.peer, ["a", "b", "c"])])
    #expect(clock.sleeperCount == 0)
  }

  @Test("should start a new hold for an id that comes after the frame went out")
  func newHoldAfterTheFrame() async throws {
    let batcher = batcher()
    batcher.enqueue(conversationId: Self.conversation, senderDid: Self.peer, id: "a")
    await clock.waitForSleepers(1)
    clock.advance(by: .milliseconds(2_000))
    #expect(await waitForFrames(1))

    batcher.enqueue(conversationId: Self.conversation, senderDid: Self.peer, id: "b")
    await clock.waitForSleepers(1)
    clock.advance(by: .milliseconds(2_000))

    #expect(await waitForFrames(2))
    #expect(
      frames == [
        frame(2_000, Self.conversation, Self.peer, ["a"]),
        frame(4_000, Self.conversation, Self.peer, ["b"]),
      ])
  }

  @Test("should owe an id once, however often it is queued")
  func idOwedOnce() async throws {
    let batcher = batcher()
    batcher.enqueue(conversationId: Self.conversation, senderDid: Self.peer, id: "a")
    batcher.enqueue(conversationId: Self.conversation, senderDid: Self.peer, id: "a")

    try await batcher.flushNow()

    #expect(frames.map(\.ids) == [["a"]])
  }

  @Test(
    "should ignore an empty id and a blank sender",
    arguments: [(Self.peer, ""), ("  ", "a"), ("", "a")])
  func ignoresWhatCannotBeSent(senderDid: String, id: String) async throws {
    let batcher = batcher()

    batcher.enqueue(conversationId: Self.conversation, senderDid: senderDid, id: id)
    try await batcher.flushNow()

    // Not even the app's visits are watched, which the first receipt owed starts
    #expect(visibility.stopReaderCount == 0)
    #expect(frames.isEmpty)
  }

  // MARK: - What is never merged

  @Test("should never put receipts of different senders or conversations in one frame")
  func neverMerged() async throws {
    // Given the same ids owed four ways: two senders in one conversation, and one sender in two
    let batcher = batcher()
    batcher.enqueue(conversationId: Self.conversation, senderDid: Self.peer, id: "a")
    batcher.enqueue(conversationId: Self.conversation, senderDid: Self.otherPeer, id: "b")
    batcher.enqueue(conversationId: Self.otherConversation, senderDid: Self.peer, id: "c")
    batcher.enqueue(conversationId: Self.conversation, senderDid: Self.peer, id: "d")

    try await batcher.flushNow()

    // Each pair has its own frame, to its own DID, in the order the holds began
    #expect(
      frames == [
        frame(0, Self.conversation, Self.peer, ["a", "d"]),
        frame(0, Self.conversation, Self.otherPeer, ["b"]),
        frame(0, Self.otherConversation, Self.peer, ["c"]),
      ])
  }

  // MARK: - At most 64 ids to a frame

  @Test("should send 64 ids as one frame and 65 as two, with no id lost or repeated")
  func sixtyFourIdsToAFrame() async throws {
    let batcher = batcher()
    let ids = (1...65).map { "id-\($0)" }
    for id in ids.prefix(64) {
      batcher.enqueue(conversationId: Self.conversation, senderDid: Self.peer, id: id)
    }
    for id in ids {
      batcher.enqueue(conversationId: Self.otherConversation, senderDid: Self.peer, id: id)
    }
    await clock.waitForSleepers(2)

    clock.advance(by: .milliseconds(2_000))

    #expect(await waitForFrames(3))
    let first = frames.filter { $0.conversationId == Self.conversation }
    #expect(first.map(\.ids) == [Array(ids.prefix(64))])
    let second = frames.filter { $0.conversationId == Self.otherConversation }
    #expect(second.map(\.ids) == [Array(ids.prefix(64)), [ids[64]]])
  }

  @Test("should split a long flush into frames of at most 64 ids, in order")
  func longFlush() async throws {
    let batcher = batcher()
    let ids = (1...300).map { "id-\($0)" }
    for id in ids {
      batcher.enqueue(conversationId: Self.conversation, senderDid: Self.peer, id: id)
    }

    try await batcher.flushNow()

    #expect(frames.map(\.ids.count) == [64, 64, 64, 64, 44])
    #expect(frames.flatMap(\.ids) == ids)
  }

  @Test("should drop the oldest ids of a pair past 1,024")
  func idsOfOnePairAreBounded() async throws {
    let batcher = batcher()
    let ids = (1...1_030).map { "id-\($0)" }
    for id in ids {
      batcher.enqueue(conversationId: Self.conversation, senderDid: Self.peer, id: id)
    }

    try await batcher.flushNow()

    #expect(frames.flatMap(\.ids) == Array(ids.suffix(DeliveredReceiptBatcher.maxIdsPerPair)))
  }

  @Test("should drop the oldest pair past 512 pairs")
  func pairsAreBounded() async throws {
    let batcher = batcher()
    for index in 0...DeliveredReceiptBatcher.maxPairs {
      batcher.enqueue(conversationId: Self.conversation, senderDid: "did:key:z\(index)", id: "a")
    }

    try await batcher.flushNow()

    let senders = frames.map(\.senderDid)
    #expect(senders.count == DeliveredReceiptBatcher.maxPairs)
    #expect(!senders.contains("did:key:z0"))
    #expect(senders.contains("did:key:z\(DeliveredReceiptBatcher.maxPairs)"))
  }

  // MARK: - Riding along

  @Test("should never write a receipt of a direct chat alone, however long it waits")
  func receiptRidesAlongNeverAlone() async throws {
    let batcher = batcher(ridesAlong: { _ in true })
    batcher.enqueue(conversationId: Self.conversation, senderDid: Self.peer, id: "a")
    await clock.waitForSleepers(1)

    clock.advance(by: .seconds(60))
    try await batcher.flushNow()

    #expect(frames.isEmpty)
  }

  @Test("should send the parked receipts of a peer right after a frame went to that peer only")
  func receiptFollowsTheNextFrameToItsPeer() async throws {
    let batcher = batcher(ridesAlong: { _ in true })
    batcher.enqueue(conversationId: Self.conversation, senderDid: Self.peer, id: "a")
    batcher.enqueue(conversationId: Self.otherConversation, senderDid: Self.otherPeer, id: "b")
    await clock.waitForSleepers(2)
    clock.advance(by: .seconds(10))

    batcher.frameWent(to: Self.peer)

    #expect(await waitForFrames(1))
    #expect(frames.map(\.ids) == [["a"]])
    #expect(frames.map(\.senderDid) == [Self.peer])
  }

  @Test("should send a receipt that came after the hold ended when the next frame goes")
  func receiptAfterTheHoldRidesAlong() async throws {
    let batcher = batcher(ridesAlong: { _ in true })
    batcher.enqueue(conversationId: Self.conversation, senderDid: Self.peer, id: "a")
    await clock.waitForSleepers(1)
    clock.advance(by: .seconds(10))
    batcher.enqueue(conversationId: Self.conversation, senderDid: Self.peer, id: "b")

    batcher.frameWent(to: Self.peer)

    #expect(await waitForFrames(1))
    #expect(frames.map(\.ids) == [["a", "b"]])
  }

  @Test("should keep the hold timer and flushNow of a whistle receipt, which has no ride")
  func whistleReceiptKeepsItsHold() async throws {
    let batcher = batcher(ridesAlong: { $0 != Self.otherConversation })
    batcher.enqueue(conversationId: Self.conversation, senderDid: Self.peer, id: "a")
    batcher.enqueue(conversationId: Self.otherConversation, senderDid: Self.otherPeer, id: "w")
    await clock.waitForSleepers(2)
    clock.advance(by: .seconds(2))

    #expect(await waitForFrames(1))
    #expect(frames.map(\.conversationId) == [Self.otherConversation])
    try await batcher.flushNow()
    #expect(frames.map(\.conversationId) == [Self.otherConversation])
  }

  // MARK: - flushNow

  @Test(
    "should send everything owed at once on flushNow, and nothing again when the holds would end")
  func flushNowSendsAtOnce() async throws {
    let batcher = batcher(hold: { $0.upperBound })
    batcher.enqueue(conversationId: Self.conversation, senderDid: Self.peer, id: "a")
    batcher.enqueue(conversationId: Self.conversation, senderDid: Self.otherPeer, id: "b")
    await clock.waitForSleepers(2)

    try await batcher.flushNow()
    let atFlush = frames
    clock.advance(by: .seconds(60))

    // Both went at once, once, and their timers are gone
    #expect(
      atFlush == [
        frame(0, Self.conversation, Self.peer, ["a"]),
        frame(0, Self.conversation, Self.otherPeer, ["b"]),
      ])
    #expect(clock.sleeperCount == 0)
    #expect(frames == atFlush)
  }

  @Test("should return from flushNow only after the send a hold's timer has in hand is handed over")
  func flushWaitsForTheSendUnderWay() async throws {
    // Given a hold that ended and whose send is stuck inside the repository
    let gate = TestGate()
    let events = OSAllocatedUnfairLock(initialState: [String]())
    repository.stub { stubs in
      stubs.sendDeliveredReceipt = { _, _, _ in
        try await gate.wait()
        events.withLock { $0.append("sent") }
      }
    }
    let batcher = batcher()
    batcher.enqueue(conversationId: Self.conversation, senderDid: Self.peer, id: "a")
    await clock.waitForSleepers(1)
    clock.advance(by: .milliseconds(2_000))
    #expect(await waitUntil { repository.calls.count == 1 })

    // When a flush finds nothing owed, since the timer took the id
    let flush = Task {
      try await batcher.flushNow()
      events.withLock { $0.append("flushed") }
    }
    // Its bound is the sleeper parked, 3 s after the clock's 2 s
    let bound = TestClock.Instant.at(.milliseconds(2_000) + DeliveredReceiptBatcher.flushWait)
    #expect(await waitUntil { clock.deadlines == [bound] })
    gate.open()
    try await flush.value

    // Then it came back after the send had been handed over
    #expect(events.withLock { $0 } == ["sent", "flushed"])
  }

  @Test("should flush when the app leaves the foreground, at every stop")
  func flushesAtEveryStop() async throws {
    // Given a receipt owed, and the app watched since the first one
    let batcher = batcher(hold: { $0.upperBound })
    #expect(visibility.stopReaderCount == 0)
    batcher.enqueue(conversationId: Self.conversation, senderDid: Self.peer, id: "a")
    #expect(visibility.stopReaderCount == 1)
    await clock.waitForSleepers(1)

    // When the app goes to the background, 500 ms in
    clock.advance(by: .milliseconds(500))
    visibility.emitStop()

    // Then the receipt went at once, not after its 8 s
    #expect(await waitForFrames(1))
    #expect(frames == [frame(500, Self.conversation, Self.peer, ["a"])])

    // When a later visit ends too
    clock.advance(by: .seconds(30))
    batcher.enqueue(conversationId: Self.conversation, senderDid: Self.peer, id: "b")
    visibility.emitStop()

    // Then it is flushed as well, and the queue watches the app once
    #expect(await waitForFrames(2))
    #expect(frames.map(\.ids) == [["a"], ["b"]])
    #expect(visibility.stopReaderCount == 1)
  }

  @Test("should not let a hold that a flush ended send a newer hold of the same pair early")
  func staleTimerSendsNothing() async throws {
    // Given a hold of 2 s that a flush ends at 500 ms
    let batcher = batcher()
    batcher.enqueue(conversationId: Self.conversation, senderDid: Self.peer, id: "a")
    await clock.waitForSleepers(1)
    clock.advance(by: .milliseconds(500))
    try await batcher.flushNow()

    // When the same pair owes another receipt at 600 ms, and the first hold's end passes
    clock.advance(by: .milliseconds(100))
    batcher.enqueue(conversationId: Self.conversation, senderDid: Self.peer, id: "b")
    await clock.waitForSleepers(1)
    clock.advance(by: .milliseconds(1_400))

    // Then the newer hold is still parked on its own 2 s: 600 + 2 000
    #expect(clock.nextDeadline == .at(.milliseconds(2_600)))
    #expect(frames == [frame(500, Self.conversation, Self.peer, ["a"])])
    clock.advance(by: .milliseconds(600))
    #expect(await waitForFrames(2))
    #expect(frames.last == frame(2_600, Self.conversation, Self.peer, ["b"]))
  }

  @Test("should not lose or repeat any id when receipts and flushes race on many tasks")
  func racingEnqueuesAndFlushes() async throws {
    // Given 8 tasks queueing 500 ids each, to 4 conversations, while another flushes over and over
    let batcher = batcher()

    // When
    await withTaskGroup(of: Void.self) { group in
      for worker in 0..<8 {
        group.addTask {
          for index in 0..<500 {
            batcher.enqueue(
              conversationId: "conversation-\(index % 4)", senderDid: Self.peer,
              id: "w\(worker)-\(index)")
          }
        }
      }
      group.addTask { for _ in 0..<50 { try? await batcher.flushNow() } }
    }
    try await batcher.flushNow()

    // Then every id went out exactly once, in frames of at most 64
    let ids = frames.flatMap(\.ids)
    #expect(ids.count == 8 * 500)
    #expect(Set(ids).count == 8 * 500)
    #expect(frames.allSatisfy { $0.ids.count <= 64 })
  }

  // MARK: - Failures

  @Test("should send the other receipts when the repository throws for one, and log only its type")
  func oneFailureDoesNotStopTheRest() async throws {
    // Given a repository that fails for the first sender, with text that names its DID
    let sent = sent
    let clock = clock
    repository.stub { stubs in
      stubs.sendDeliveredReceipt = { conversationId, senderDid, ids in
        if senderDid == Self.peer { throw TestFailure("socket gone for \(Self.peer)") }
        sent.withLock {
          $0.append(
            Frame(
              at: clock.now.offset, conversationId: conversationId, senderDid: senderDid, ids: ids))
        }
      }
    }
    let batcher = batcher()
    batcher.enqueue(conversationId: Self.conversation, senderDid: Self.peer, id: "a")
    batcher.enqueue(conversationId: Self.conversation, senderDid: Self.otherPeer, id: "b")

    try await batcher.flushNow()

    // The failure is dropped like a failed receipt always was, the rest is sent, and the log
    // names the type of the failure and no DID
    #expect(frames.map(\.senderDid) == [Self.otherPeer])
    #expect(
      sink.messages(at: .debug) == ["Could not send a batch of delivered receipts: TestFailure"])
  }

  @Test(
    "should let the caller's cancellation out of a flush, and send a later receipt on its own hold")
  func cancelledFlush() async throws {
    // Given a repository that is stuck while a flush runs
    let gate = TestGate()
    repository.stub { $0.sendDeliveredReceipt = { _, _, _ in try await gate.wait() } }
    let batcher = batcher()
    batcher.enqueue(conversationId: Self.conversation, senderDid: Self.peer, id: "a")
    let flush = Task { try await batcher.flushNow() }
    #expect(await waitUntil { repository.calls.count == 1 })

    // When its caller is cancelled
    flush.cancel()

    // Then it ends with a cancellation
    await #expect(throws: CancellationError.self) { try await flush.value }

    // When a later receipt is queued, with the repository answering again
    let sent = sent
    let clock = clock
    repository.stub { stubs in
      stubs.sendDeliveredReceipt = { conversationId, senderDid, ids in
        sent.withLock {
          $0.append(
            Frame(
              at: clock.now.offset, conversationId: conversationId, senderDid: senderDid, ids: ids))
        }
      }
    }
    batcher.enqueue(conversationId: Self.conversation, senderDid: Self.peer, id: "b")
    #expect(await waitUntil { clock.deadlines == [.at(.milliseconds(2_000))] })
    clock.advance(by: .milliseconds(2_000))

    // Then it goes out on its own hold
    #expect(await waitForFrames(1))
    #expect(frames.map(\.ids) == [["b"]])
  }

  @Test("should return from a flush that never ends after the bound")
  func boundedFlush() async throws {
    // Given a repository that never answers
    let gate = TestGate()
    repository.stub { $0.sendDeliveredReceipt = { _, _, _ in try await gate.wait() } }
    let batcher = batcher()
    batcher.enqueue(conversationId: Self.conversation, senderDid: Self.peer, id: "a")
    await clock.waitForSleepers(1)

    // When the flush waits, and the bound passes
    let flush = Task { try await batcher.flushNow() }
    // The hold's own timer ended with the flush: the bound is the one sleeper left
    #expect(await waitUntil { clock.deadlines == [.at(DeliveredReceiptBatcher.flushWait)] })
    clock.advance(by: DeliveredReceiptBatcher.flushWait)

    // Then it returns without an error
    try await flush.value
  }

  // MARK: - The app lock

  @Test("should drop what is owed and stop its timers at the app lock")
  func lockDropsWhatIsOwed() async throws {
    // Given receipts owed to two senders
    let batcher = batcher()
    batcher.enqueue(conversationId: Self.conversation, senderDid: Self.peer, id: "a")
    batcher.enqueue(conversationId: Self.conversation, senderDid: Self.otherPeer, id: "b")
    await clock.waitForSleepers(2)

    // When the lock fires, and the holds would have ended
    await MainActor.run { batcher.onLocked() }
    clock.advance(by: .seconds(10))
    try await batcher.flushNow()

    // Then nothing is sent behind the login screen
    #expect(clock.sleeperCount == 0)
    #expect(frames.isEmpty)
  }

  @Test("should send receipts queued after the lock, in the next session")
  func nextSessionIsServed() async throws {
    // Given a lock that emptied the queue
    let batcher = batcher()
    batcher.enqueue(conversationId: Self.conversation, senderDid: Self.peer, id: "old")
    await MainActor.run { batcher.onLocked() }

    // When the next session queues one
    batcher.enqueue(conversationId: Self.conversation, senderDid: Self.peer, id: "new")
    await clock.waitForSleepers(1)
    clock.advance(by: .milliseconds(2_000))

    // Then only the new one is sent
    #expect(await waitForFrames(1))
    #expect(frames.map(\.ids) == [["new"]])
  }
}
