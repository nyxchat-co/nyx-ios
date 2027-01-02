import Foundation
import NyxDomain
import NyxFoundation
import NyxTestSupport
import Testing
import os

@testable import NyxNetwork

/// The inbound journal's rules in the dispatch stage and in `replayInbox()`: a message is admitted
/// `PENDING` before any handler runs, its delivery is ACKed only after the row is `DONE` (or `DEAD`
/// on the last attempt), a failure or a crash leaves it for redelivery, and a replay settles what
/// the first run did not finish as a delivery would. nyx-android's `WebSocketManagerInboxJournalTest`, over an
/// in-memory journal (`FakeInboxJournal`) with the rules of the real one; the same cases over the
/// real database are the kill tests of `InboundJournalKillTests`.
extension WebSocketManagerInboundPipelineTests {
  private static let maxAttempts = AppConstants.WebSocket.inboxMaxHandlerAttempts

  /// The row an earlier session left for the message `id` from the peer.
  private func leftRow(
    _ id: String = "m-1", state: InboxState = .pending, attempts: Int = 1
  ) -> InboxRow {
    InboxRow(
      frameDigest: "digest-\(id)", senderDid: Inbound.peerDID, messageId: id,
      payload: state == .pending ? #"{"id":"\#(id)"}"# : nil, state: state, attempts: attempts,
      receivedAt: 1_000)
  }

  /// A manager whose handler records the id of each message and throws while `failing` says so.
  private func failingManager(_ failing: OSAllocatedUnfairLock<Bool>) -> (
    WebSocketManager, Timeline
  ) {
    let manager = fixture.manager()
    let events = Timeline()
    manager.addMessageHandler(id: Inbound.handlerID) { json in
      events.record(Self.idOf(json))
      if failing.withLock({ $0 }) { throw TestFailure("handler failure") }
    }
    return (manager, events)
  }

  // MARK: - Admission

  @Test("a message is admitted PENDING before its handlers run and DONE after them")
  func admittedBeforeTheHandlersAndDoneAfter() async throws {
    // Given - a handler that reads the journal while it runs
    let manager = fixture.manager()
    let during = Timeline()
    manager.addMessageHandler(id: Inbound.handlerID) { _ in
      during.record("\(self.fixture.journal.state(of: "m-1")?.rawValue ?? "none")")
    }

    // When
    manager.onInboundFrame(Inbound.delivery("delivery-1", frame("f-1", Inbound.message("m-1"))))
    try await waitForIdle(manager)

    // Then
    #expect(during.events == ["PENDING"])
    #expect(fixture.journal.state(of: "m-1") == .done)
    #expect(fixture.journal.row(of: "m-1")?.payload == nil)
    #expect(ackedIDs == ["delivery-1"])
  }

  @Test("a handler that throws leaves the row PENDING and sends no ACK")
  func handlerErrorLeavesTheDeliveryUnACKed() async throws {
    // Given
    let (manager, events) = failingManager(OSAllocatedUnfairLock(initialState: true))

    // When
    manager.onInboundFrame(Inbound.delivery("delivery-1", frame("f-1", Inbound.message("m-1"))))
    try await waitForIdle(manager)

    // Then - the handler ran, the row waits for the redelivery, and nothing was ACKed
    #expect(events.events == ["m-1"])
    #expect(fixture.journal.state(of: "m-1") == .pending)
    #expect(fixture.journal.row(of: "m-1")?.attempts == 1)
    #expect(ackPacks == 0)
  }

  @Test("the redelivery of a failed message runs its handlers again, and ACKs once they succeed")
  func redeliveryAfterAFailureIsHandledAndACKed() async throws {
    // Given - a first run that failed
    let failing = OSAllocatedUnfairLock(initialState: true)
    let (manager, events) = failingManager(failing)
    let wire = frame("f-1", Inbound.message("m-1"))
    manager.onInboundFrame(Inbound.delivery("delivery-1", wire))
    try await waitForIdle(manager)
    failing.withLock { $0 = false }

    // When - the mediator delivers it again
    manager.onInboundFrame(Inbound.delivery("delivery-2", wire))
    try await waitForIdle(manager)

    // Then
    #expect(events.events == ["m-1", "m-1"])
    #expect(fixture.journal.state(of: "m-1") == .done)
    #expect(ackedIDs == ["delivery-2"])
  }

  @Test("the last allowed failure dead-letters the message and ACKs it, and not before")
  func lastFailureGoesDeadAndACKs() async throws {
    // Given - a handler that always throws
    let (manager, events) = failingManager(OSAllocatedUnfairLock(initialState: true))
    let wire = frame("f-1", Inbound.message("m-1"))

    // When - every delivery but the last
    for attempt in 1..<Self.maxAttempts {
      manager.onInboundFrame(Inbound.delivery("delivery-\(attempt)", wire))
      try await waitForIdle(manager)
      #expect(fixture.journal.state(of: "m-1") == .pending, "attempt \(attempt)")
      #expect(ackPacks == 0, "attempt \(attempt)")
    }
    manager.onInboundFrame(Inbound.delivery("delivery-last", wire))
    try await waitForIdle(manager)

    // Then
    #expect(fixture.journal.state(of: "m-1") == .dead)
    #expect(ackedIDs == ["delivery-last"])
    #expect(events.events.count == Self.maxAttempts)

    // When - the mediator delivers it once more
    manager.onInboundFrame(Inbound.delivery("delivery-after", wire))
    try await waitForIdle(manager)

    // Then - a dead message is a duplicate: ACKed, and no handler sees it
    #expect(events.events.count == Self.maxAttempts)
    #expect(ackedIDs == ["delivery-last", "delivery-after"])
  }

  @Test("a failed DONE write leaves the delivery unACKed, and the redelivery runs the handlers")
  func crashBetweenTheHandlersAndDone() async throws {
    // Given - the handlers return but the row cannot be settled, as when the process dies there
    let events = Timeline()
    let manager = fixture.manager()
    manager.addMessageHandler(id: Inbound.handlerID) { json in events.record(Self.idOf(json)) }
    fixture.journal.failMarkDone(with: TestFailure("database unavailable"))
    let wire = frame("f-1", Inbound.message("m-1"))

    // When
    manager.onInboundFrame(Inbound.delivery("delivery-1", wire))
    try await waitForIdle(manager)

    // Then - nothing was ACKed, and the row still waits
    #expect(ackPacks == 0)
    #expect(fixture.journal.state(of: "m-1") == .pending)

    // When - the database is back and the mediator redelivers
    fixture.journal.failMarkDone(with: nil)
    manager.onInboundFrame(Inbound.delivery("delivery-2", wire))
    try await waitForIdle(manager)

    // Then - the handlers ran again, under their idempotence, and the row settled
    #expect(events.events == ["m-1", "m-1"])
    #expect(fixture.journal.state(of: "m-1") == .done)
    #expect(ackedIDs == ["delivery-2"])
  }

  @Test("a DONE row whose ACK was lost is ACKed again on redelivery with no handler run")
  func crashBetweenDoneAndTheACK() async throws {
    // Given - the first run settled the row and the process died before the ACK went out
    fixture.journal.seed(leftRow("m-1", state: .done))
    let (manager, events) = recordingManager()

    // When - the same message comes back, under another frame digest as a repack does
    manager.onInboundFrame(Inbound.delivery("delivery-1", frame("f-1b", Inbound.message("m-1"))))
    try await waitForIdle(manager)

    // Then
    #expect(events.events.isEmpty)
    #expect(ackedIDs == ["delivery-1"])
  }

  @Test("another sender's message with the same id is its own message")
  func sameIdOtherSender() async throws {
    // Given - m-1 of the peer is DONE
    fixture.journal.seed(leftRow("m-1", state: .done))
    let (manager, events) = recordingManager()

    // When - another sender uses the id
    manager.onInboundFrame(
      Inbound.delivery(
        "delivery-1", frame("f-2", Inbound.message("m-1", from: Inbound.throwawayDID))))
    try await waitForIdle(manager)

    // Then
    #expect(events.events == ["m-1"])
    #expect(ackedIDs == ["delivery-1"])
  }

  @Test("a handler set that closes under a running message gives its attempt back")
  func interruptedRunReleasesItsAttempt() async throws {
    // Given - a handler held while the connection is closed under it
    let gate = TestGate()
    let entered = Timeline()
    let manager = fixture.manager()
    manager.addMessageHandler(id: Inbound.handlerID) { _ in
      entered.record("m-1")
      try await gate.wait()
    }
    manager.onInboundFrame(Inbound.delivery("delivery-1", frame("f-1", Inbound.message("m-1"))))
    try await waitForEvents(entered, 1)

    // When
    manager.disconnect()
    gate.open()
    try await waitForIdle(manager)

    // Then - the run said nothing about the message: it waits PENDING with no attempt spent, and
    // no ACK left
    #expect(fixture.journal.state(of: "m-1") == .pending)
    #expect(fixture.journal.row(of: "m-1")?.attempts == 0)
    #expect(ackPacks == 0)
  }

  @Test(
    "a handler that meets a closed session gives its attempt back and leaves the message unACKed",
    arguments: [false, true])
  func closedSessionKeepsTheAttempt(wrapped: Bool) async throws {
    let manager = fixture.manager()
    let refusal = ChatsUnreadableError()
    manager.addMessageHandler(id: Inbound.handlerID) { _ in
      throw wrapped ? AppError.databaseError(cause: refusal) : refusal
    }

    for _ in 0..<5 {
      manager.onInboundFrame(Inbound.delivery("delivery-1", frame("f-1", Inbound.message("m-1"))))
      try await waitForIdle(manager)
    }

    #expect(fixture.journal.state(of: "m-1") == .pending)
    #expect(fixture.journal.row(of: "m-1")?.attempts == 0)
    #expect(ackPacks == 0)
  }

  @Test(
    "a message a full or busy database could not store waits unACKed for any number of deliveries, then is handled",
    arguments: [
      DatabaseBusyError(), AppError.databaseError(cause: DatabaseBusyError()),
      AppError.databaseError(cause: NaviaStoreError(code: 5)),
      StorageUnavailableError(), CocoaError(.fileWriteOutOfSpace), POSIXError(.ENOSPC),
      AppError.databaseError(cause: StorageUnavailableError()),
    ] as [any Error])
  func fullDiskKeepsTheMessage(failure: any Error) async throws {
    let full = OSAllocatedUnfairLock(initialState: true)
    let stored = Timeline()
    let manager = fixture.manager()
    manager.addMessageHandler(id: Inbound.handlerID) { json in
      if full.withLock({ $0 }) { throw failure }
      stored.record(Self.idOf(json))
    }
    let wire = frame("f-1", Inbound.message("m-1"))

    // The journal takes the row but not the attempt back, and then takes that too
    for journalIsFull in [true, false] {
      fixture.journal.failRelease(with: journalIsFull ? StorageUnavailableError() : nil)
      for _ in 0...Self.maxAttempts {
        manager.onInboundFrame(Inbound.delivery("delivery-1", wire))
        try await waitForIdle(manager)
      }
    }
    #expect(fixture.journal.state(of: "m-1") == .pending)
    #expect(fixture.journal.row(of: "m-1")?.attempts == 0)
    #expect(ackPacks == 0)

    full.withLock { $0 = false }
    manager.onInboundFrame(Inbound.delivery("delivery-1", wire))
    try await waitForIdle(manager)

    #expect(stored.events == ["m-1"])
    #expect(ackedIDs == ["delivery-1"])
  }

  @Test(
    "a message whose handler meets a damaged page is set aside until the next start, and the others go on",
    arguments: [false, true])
  func damageSetsTheMessageAside(wrapped: Bool) async throws {
    let manager = fixture.manager()
    let events = Timeline()
    manager.addMessageHandler(id: Inbound.handlerID) { json in
      events.record(Self.idOf(json))
      if Self.idOf(json) == "m-1" {
        throw wrapped ? AppError.messageError(cause: ChatsDamagedError()) : ChatsDamagedError()
      }
    }

    for _ in 0..<3 {
      manager.onInboundFrame(Inbound.delivery("delivery-1", frame("f-1", Inbound.message("m-1"))))
      try await waitForIdle(manager)
    }
    manager.onInboundFrame(Inbound.delivery("delivery-2", frame("f-2", Inbound.message("m-2"))))
    try await waitForIdle(manager)
    await manager.replayInbox()

    #expect(events.events == ["m-1", "m-2"])
    #expect(fixture.journal.state(of: "m-1") == .pending)
    #expect(fixture.journal.row(of: "m-1")?.attempts == 0)
    #expect(fixture.journal.state(of: "m-2") == .done)
    #expect(ackedIDs == ["delivery-2"])

    // The next start has an empty set: the page may have been healed, and the message runs again
    let restarted = fixture.manager()
    let again = Timeline()
    restarted.addMessageHandler(id: Inbound.handlerID) { again.record(Self.idOf($0)) }
    await restarted.replayInbox()

    #expect(again.events == ["m-1"])
    #expect(fixture.journal.state(of: "m-1") == .done)
  }

  @Test("a message that fails for another reason still ends after its attempts, wrapped or not")
  func otherFailuresStillEnd() async throws {
    let manager = fixture.manager()
    manager.addMessageHandler(id: Inbound.handlerID) { _ in
      throw AppError.databaseError(cause: TestFailure("constraint"))
    }

    for _ in 0..<Self.maxAttempts {
      manager.onInboundFrame(Inbound.delivery("delivery-1", frame("f-1", Inbound.message("m-1"))))
      try await waitForIdle(manager)
    }

    #expect(fixture.journal.state(of: "m-1") == .dead)
    #expect(ackedIDs == ["delivery-1"])
  }

  @Test("a journal that refuses to settle a message is given its attempt back by the next replay")
  func refusedJournalOwesTheAttempt() async throws {
    let (manager, _) = recordingManager()
    fixture.journal.failMarkDone(with: ChatsDamagedError())
    manager.onInboundFrame(Inbound.delivery("delivery-1", frame("f-1", Inbound.message("m-1"))))
    try await waitForIdle(manager)
    #expect(ackPacks == 0)

    fixture.journal.failMarkDone(with: nil)
    await manager.replayInbox()

    #expect(fixture.journal.state(of: "m-1") == .done)
    #expect(fixture.journal.row(of: "m-1")?.attempts == 1)
  }

  // MARK: - Replay

  @Test("a replay runs the handlers over a PENDING row and settles it DONE, unACKed")
  func replaySettlesTheRow() async throws {
    // Given - a row a previous session did not finish
    fixture.journal.seed(leftRow("m-1", attempts: 1))
    let (manager, events) = recordingManager()

    // When
    await manager.replayInbox()

    // Then - the handler saw the stored document, and the row is DONE with no payload left
    #expect(events.events == ["m-1"])
    #expect(fixture.journal.state(of: "m-1") == .done)
    #expect(fixture.journal.row(of: "m-1")?.payload == nil)
    #expect(ackPacks == 0)
  }

  @Test("a replayed row whose frame never comes back is settled and loses its payload")
  func replayedRowWithoutARedelivery() async throws {
    // Given - a row left by a killed session, and a mediator that never delivers its frame again
    fixture.journal.seed(leftRow("m-1", attempts: 1))
    let (manager, events) = recordingManager()

    // When - the session start after the next one replays too
    await manager.replayInbox()
    await manager.replayInbox()

    // Then - the handlers ran once, and nothing is left to run at any later session start
    #expect(events.events == ["m-1"])
    #expect(fixture.journal.state(of: "m-1") == .done)
    #expect(fixture.journal.row(of: "m-1")?.payload == nil)
    #expect(fixture.journal.claims.count == 1)
  }

  @Test("the redelivery after a replay is ACKed as a duplicate with no second run")
  func redeliveryAfterAReplay() async throws {
    // Given - a replayed row
    fixture.journal.seed(leftRow("m-1", attempts: 1))
    let (manager, events) = recordingManager()
    await manager.replayInbox()

    // When - the mediator, which never got the ACK, delivers the frame on the new socket
    manager.onInboundFrame(Inbound.delivery("delivery-1", frame("f-1", Inbound.message("m-1"))))
    try await waitForIdle(manager)

    // Then
    #expect(events.events == ["m-1"])
    #expect(fixture.journal.state(of: "m-1") == .done)
    #expect(ackedIDs == ["delivery-1"])
  }

  @Test("a replay runs the rows oldest first and none that is settled")
  func replayOrderAndScope() async throws {
    // Given
    fixture.journal.seed(leftRow("m-1"))
    fixture.journal.seed(leftRow("m-2", state: .done))
    fixture.journal.seed(leftRow("m-3"))
    let (manager, events) = recordingManager()

    // When
    await manager.replayInbox()

    // Then
    #expect(events.events == ["m-1", "m-3"])
  }

  @Test("a replay whose handler throws counts the failure and sends no ACK")
  func replayFailureIsCounted() async throws {
    // Given
    fixture.journal.seed(leftRow("m-1", attempts: 1))
    let (manager, _) = failingManager(OSAllocatedUnfairLock(initialState: true))

    // When
    await manager.replayInbox()

    // Then - the replay's own attempt stays spent
    #expect(fixture.journal.state(of: "m-1") == .pending)
    #expect(fixture.journal.row(of: "m-1")?.attempts == 2)
    #expect(ackPacks == 0)
  }

  @Test("a replay of a row whose attempts are all spent dead-letters it without a handler run")
  func replayOfASpentRow() async throws {
    // Given - the process died inside the handlers on every allowed run
    fixture.journal.seed(leftRow("m-1", attempts: Self.maxAttempts))
    let (manager, events) = recordingManager()

    // When
    await manager.replayInbox()

    // Then
    #expect(events.events.isEmpty)
    #expect(fixture.journal.state(of: "m-1") == .dead)
  }

  @Test("a replay with no handler registered leaves every row alone")
  func replayWithNoHandlers() async throws {
    // Given
    fixture.journal.seed(leftRow("m-1"))
    let manager = fixture.manager()

    // When
    await manager.replayInbox()

    // Then
    #expect(fixture.journal.claims.isEmpty)
    #expect(fixture.journal.row(of: "m-1")?.attempts == 1)
  }

  @Test("a replay that finds nothing pending runs nothing")
  func replayOfAnEmptyJournal() async throws {
    let (manager, events) = recordingManager()

    await manager.replayInbox()

    #expect(events.events.isEmpty)
    #expect(fixture.journal.claims.isEmpty)
  }
}
