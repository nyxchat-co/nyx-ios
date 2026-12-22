import Foundation
import GRDB
import NyxFoundation
import NyxPersistence
import NyxProtocol
import NyxTestSupport
import Testing
import os

@testable import NyxData
@testable import NyxNetwork
@testable import NyxPersistence

/// The inbound journal over a real encrypted database and the real `WebSocketManager`, with the
/// process killed at each step of a message's path: the state one process leaves is what a second
/// pipeline, opened over the same database, starts from.
///
/// - Killed between the admission and the settle: the row is `PENDING`, the handlers' effects may
///   be partial, and no ACK went out. The next session replays the row and settles it `DONE`, and
///   the delivery the mediator repeats is ACKed as a duplicate.
/// - Killed between the settle and the ACK: the row is `DONE`, so the repeated delivery is ACKed
///   without a handler.
@Suite(.timeLimit(.minutes(1)))
struct InboundJournalKillTests {
  static let ourDID = "did:peer:2.EzOurPairwiseDid"
  static let peerDID = "did:peer:2.EzPeerPairwiseDid"
  static let payload = "kill-jwe"
  static let first = InboundPipelineFixture.delivery("delivery-1", payload)
  static let again = InboundPipelineFixture.delivery("delivery-2", payload)
  static let typeAck = InboundPipelineFixture.typeAck

  /// A pipeline over `database`, its Navia unpacking `payload` to the message `m-1`.
  private func pipeline(over database: TestDatabase) throws -> InboundPipelineFixture {
    let pipeline = try InboundPipelineFixture(database: database)
    pipeline.navia.stubUnpack(
      Self.payload,
      to: InboundPipelineFixture.message(
        "m-1", type: "https://example.org/protocols/basic/1.0/message", body: "{}",
        from: Self.peerDID, to: Self.ourDID))
    pipeline.packer.answer { _ in .packed(FakeFramePacker.packed) }
    return pipeline
  }

  private func rows(_ database: TestDatabase) async throws -> [InboxJournalRecord] {
    try await database.database.read { db in try InboxJournalRecord.fetchAll(db) }
  }

  @Test("a message admitted and never settled is replayed and settled, and its redelivery ACKed")
  func killedBetweenAdmissionAndDone() async throws {
    // Given - the first process admitted m-1 and died inside its handler
    let database = try TestDatabase()
    let dying = try pipeline(over: database)
    let entered = OSAllocatedUnfairLock(initialState: 0)
    let stuck = TestGate()
    dying.manager.addMessageHandler(id: "handler") { _ in
      entered.withLock { $0 += 1 }
      try await stuck.wait()
    }
    dying.manager.onInboundFrame(Self.first)
    try #require(await waitUntil { entered.withLock { $0 } == 1 })
    let left = try #require(try await rows(database).first)
    #expect(left.state == InboxJournalState.pending.rawValue)
    #expect(left.attempts == 1)
    #expect(left.payload != nil)
    #expect(dying.packed.isEmpty)

    // When - the next process opens the database, registers its handler, replays, and gets the
    // delivery again from the mediator
    let next = try pipeline(over: database)
    let handled = OSAllocatedUnfairLock(initialState: [String]())
    next.manager.addMessageHandler(id: "handler") { json in
      handled.withLock { $0.append(json) }
    }
    await next.manager.replayInbox()

    // Then - the replay ran the handler from the stored document and ACKed nothing; the row is
    // DONE with no payload
    #expect(handled.withLock { $0.count } == 1)
    #expect(next.packed.isEmpty)
    let replayed = try #require(try await rows(database).first)
    #expect(replayed.state == InboxJournalState.done.rawValue)
    #expect(replayed.payload == nil)

    // When - the redelivery arrives on the new socket
    try await next.receive(Self.again)

    // Then - no handler ran again, and the delivery was ACKed
    #expect(handled.withLock { $0.count } == 1)
    #expect(next.packed == ["\(Self.typeAck) [delivery-2]"])

    // Cleanup - the first process's stuck run ends against a settled row and changes nothing
    stuck.open()
    dying.manager.disconnect()
    try await dying.waitForIdle()
    #expect(try await rows(database).first?.state == InboxJournalState.done.rawValue)
  }

  @Test("a message settled but never ACKed is ACKed on redelivery with no handler run")
  func killedBetweenDoneAndAck() async throws {
    // Given - the first process handled m-1 and settled it, and its ACK was never packed: Navia
    // closed behind it
    let database = try TestDatabase()
    let dying = try pipeline(over: database)
    dying.packer.answer { _ in .naviaClosed }
    let firstRun = OSAllocatedUnfairLock(initialState: 0)
    dying.manager.addMessageHandler(id: "handler") { _ in firstRun.withLock { $0 += 1 } }
    try await dying.receive(Self.first)
    #expect(firstRun.withLock { $0 } == 1)
    #expect(try await rows(database).first?.state == InboxJournalState.done.rawValue)

    // When - the next process gets the delivery again
    let next = try pipeline(over: database)
    let handled = OSAllocatedUnfairLock(initialState: 0)
    next.manager.addMessageHandler(id: "handler") { _ in handled.withLock { $0 += 1 } }
    await next.manager.replayInbox()
    try await next.receive(Self.again)

    // Then - no handler ran, and the delivery was ACKed
    #expect(handled.withLock { $0 } == 0)
    #expect(next.packed == ["\(Self.typeAck) [delivery-2]"])
    #expect(try await rows(database).count == 1)
  }

  @Test("a handler that keeps failing is ACKed only on the fifth delivery, and the row is DEAD")
  func failingHandlerIsDeadLetteredAfterFiveRuns() async throws {
    // Given
    let database = try TestDatabase()
    let pipeline = try pipeline(over: database)
    let runs = OSAllocatedUnfairLock(initialState: 0)
    pipeline.manager.addMessageHandler(id: "handler") { _ in
      runs.withLock { $0 += 1 }
      throw TestFailure("handler failure")
    }

    // When - the first four deliveries
    for attempt in 1..<AppConstants.WebSocket.inboxMaxHandlerAttempts {
      try await pipeline.receive(
        InboundPipelineFixture.delivery("delivery-\(attempt)", Self.payload))
      // Then - unACKed, and PENDING with the run counted
      #expect(pipeline.packed.isEmpty, "attempt \(attempt)")
      let row = try #require(try await rows(database).first)
      #expect(row.state == InboxJournalState.pending.rawValue, "attempt \(attempt)")
      #expect(row.attempts == attempt)
    }

    // When - the last one
    try await pipeline.receive(InboundPipelineFixture.delivery("delivery-last", Self.payload))

    // Then
    #expect(try await rows(database).first?.state == InboxJournalState.dead.rawValue)
    #expect(try await rows(database).first?.payload == nil)
    #expect(pipeline.packed == ["\(Self.typeAck) [delivery-last]"])

    // When - the mediator delivers it once more
    try await pipeline.receive(InboundPipelineFixture.delivery("delivery-after", Self.payload))

    // Then - the dead message is a duplicate: ACKed, and not handled
    #expect(runs.withLock { $0 } == AppConstants.WebSocket.inboxMaxHandlerAttempts)
    #expect(pipeline.packed.last == "\(Self.typeAck) [delivery-after]")
  }

  @Test("a row whose runs were all spent by crashes is dead-lettered by the replay, unhandled")
  func spentRowIsNotRunAgain() async throws {
    // Given - five processes died inside the handler of m-1
    let database = try TestDatabase()
    let store = database.inboxJournal
    let admitted = try await store.admit(
      InboxJournalRecord(
        frameDigest: "digest-1", senderDid: Self.peerDID, messageId: "m-1", payload: "{}",
        state: InboxJournalState.pending.rawValue, receivedAt: 1_000),
      maxAttempts: AppConstants.WebSocket.inboxMaxHandlerAttempts)
    #expect(admitted.row.attempts == 1)
    for _ in 1..<AppConstants.WebSocket.inboxMaxHandlerAttempts {
      _ = try await store.claim(
        "digest-1", maxAttempts: AppConstants.WebSocket.inboxMaxHandlerAttempts)
    }
    let next = try pipeline(over: database)
    let handled = OSAllocatedUnfairLock(initialState: 0)
    next.manager.addMessageHandler(id: "handler") { _ in handled.withLock { $0 += 1 } }

    // When
    await next.manager.replayInbox()

    // Then
    #expect(handled.withLock { $0 } == 0)
    #expect(try await rows(database).first?.state == InboxJournalState.dead.rawValue)
  }
}
