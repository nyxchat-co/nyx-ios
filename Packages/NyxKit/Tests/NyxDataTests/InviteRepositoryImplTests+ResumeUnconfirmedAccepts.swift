import Foundation
import NyxFoundation
import NyxNavia
import NyxNetwork
import NyxPersistence
import NyxProtocol
import NyxTestSupport
import Testing
import os

@testable import NyxData
@testable import NyxDomain

/// The tests of `InviteRepositoryImplTests` on resumeUnconfirmedAccepts.
extension InviteRepositoryImplTests {
  // MARK: - resumeUnconfirmedAccepts

  @Test("should send again and commit an accept that was recorded but never confirmed")
  func sendsAgainAndCommitsAnUnconfirmedAccept() async throws {
    // Given an accept left unconfirmed, its hidden conversation, and the modal long gone
    harness.store[Fixture.nonce] = Fixture.storedRecord(
      acceptedSenderDid: Fixture.contactDid, acceptedSenderName: "Bojana")
    try await harness.insertDirectConversation("conversation-1", .pending)
    harness.store.index((Fixture.nonce, now))
    let activated = CommittedConversations()

    // When the connection authenticates again
    let committed = try await harness.repository().resumeUnconfirmedAccepts {
      activated.append($0)
    }

    // Then the same accept goes out again, packed on the open Navia, and commits on the row it
    // recorded, which is reported as active
    #expect(committed == 1)
    #expect(activated.all == ["conversation-1"])
    #expect(
      harness.openNaviaPacks.contains { $0.from == Fixture.myDid && $0.to == Fixture.contactDid })
    #expect(harness.naviaPacks.isEmpty)
    #expect(harness.confirmedSends.count == 1)
    #expect(harness.createdConversations.isEmpty)
    #expect(try await harness.conversation("conversation-1")?.status == .active)
    #expect(
      harness.contactUpserts == [
        .upsertDirectContact(
          conversationId: "conversation-1", peerDid: Fixture.contactDid, displayName: "Bojana")
      ])
    #expect(harness.store.recorded() == nil, "Expected the nonce to be burned")
  }

  @Test("should finish only the accepts sent from the mailbox whose link came up")
  func resumesOneMailboxAlone() async throws {
    // Given an unconfirmed accept from each of two mailboxes, with the main socket down
    harness.store[Fixture.nonce] = Fixture.recordWithAccept()
    harness.store[Fixture.secondNonce] = Fixture.storedRecord(
      pairwiseDid: Fixture.secondPairwiseDid, nonce: Fixture.secondNonce,
      acceptedSenderDid: Fixture.contactDid, acceptedSenderName: "Bojana", acceptedAt: now)
    harness.store.index((Fixture.nonce, now), (Fixture.secondNonce, now))
    harness.socket.connected = false
    let wire = harness.messages.whistleWire
    for did in [Fixture.myDid, Fixture.secondPairwiseDid] { wire.carry(did, up: true) }
    let flows = MailboxFlows(
      receiveDids: MintedMailboxes(), anonymity: AlwaysOn(), wire: wire)

    // When
    let committed = try await harness.repository(mailboxes: flows).resumeUnconfirmedAccepts(
      from: Fixture.myDid
    ) { _ in }

    // Then
    #expect(committed == 1)
    #expect(Set(wire.sent.map(\.whistleDid)) == [Fixture.myDid])
    #expect(harness.confirmedSends.isEmpty)
    #expect(harness.store.contains(Fixture.secondNonce))
  }

  @Test("should keep an accept the mediator still does not confirm for the next connect")
  func keepsAnAcceptStillUnconfirmed() async throws {
    // Given
    harness.store[Fixture.nonce] = Fixture.storedRecord(acceptedSenderDid: Fixture.contactDid)
    harness.store.index((Fixture.nonce, now))
    harness.socket.stub { $0.sendRoutedAndConfirm = { _, _ in .timedOut } }
    let activated = CommittedConversations()

    // When
    let committed = try await harness.repository().resumeUnconfirmedAccepts {
      activated.append($0)
    }

    // Then
    #expect(committed == 0)
    #expect(activated.all.isEmpty)
    #expect(harness.store.recorded()?.optString("accepted_sender_did") == Fixture.contactDid)
  }

  @Test(
    "should end a recorded accept to a requester that is gone, or open the chat it wrote in",
    arguments: [false, true])
  func endsARecordedAcceptToARequesterThatIsGone(wrote: Bool) async throws {
    // Given
    harness.store[Fixture.nonce] = Fixture.recordWithAccept()
    harness.store.index((Fixture.nonce, now))
    try await harness.insertDirectConversation("conversation-1", .pending)
    if wrote {
      try await harness.db.store(message("early-1", in: "conversation-1", from: Fixture.contactDid))
    }
    harness.socket.stub {
      $0.sendRoutedAndConfirm = { _, _ in .nacked(code: .gone, retryAfterSeconds: nil) }
    }
    let activated = CommittedConversations()

    // When
    _ = try await harness.repository().resumeUnconfirmedAccepts { activated.append($0) }

    // Then
    #expect(activated.all == (wrote ? ["conversation-1"] : []))
    #expect(try await harness.conversations().map(\.status) == (wrote ? [.active] : []))
    #expect(harness.store.recorded() == nil)
  }

  @Test("should report a committed accept before a cancellation at the next one can lose it")
  func reportsACommittedAcceptBeforeACancellation() async throws {
    // Given two unconfirmed accepts, and the connection drops while the second one waits for the
    // mediator
    harness.store[Fixture.nonce] = Fixture.recordWithAccept()
    try await harness.insertDirectConversation("conversation-1", .pending)
    harness.store[Fixture.secondNonce] = Fixture.storedRecord(
      pairwiseDid: Fixture.secondPairwiseDid, nonce: Fixture.secondNonce,
      acceptedSenderDid: Fixture.secondScannerDid, acceptedSenderName: "Ana", acceptedAt: now)
    harness.store.index((Fixture.nonce, now), (Fixture.secondNonce, now))
    let cancelled = Replies(false, true)
    harness.socket.stub { stubs in
      stubs.sendRoutedAndConfirm = { _, _ in
        if cancelled.next() { throw CancellationError() }
        return .acked
      }
    }
    let activated = CommittedConversations()

    // When
    let repository = harness.repository()
    let ended = await outcome {
      try await repository.resumeUnconfirmedAccepts { activated.append($0) }
    }

    // Then the pass ends with the cancellation, and the first accept was already reported
    #expect(ended.failureError is CancellationError, "Expected a cancellation, was \(ended)")
    #expect(activated.all == ["conversation-1"])
    #expect(try await harness.conversation("conversation-1")?.status == .active)
  }

  @Test("should leave offers nobody accepted alone")
  func leavesUnacceptedOffersAlone() async throws {
    // Given an offered QR code with no accept recorded
    harness.store[Fixture.nonce] = Fixture.storedRecord()
    harness.store.index((Fixture.nonce, now))

    // When
    let committed = try await harness.repository().resumeUnconfirmedAccepts { _ in }

    // Then nothing is sent
    #expect(committed == 0)
    #expect(harness.openNaviaPacks.isEmpty)
    #expect(harness.naviaPacks.isEmpty)
    #expect(harness.confirmedSends.isEmpty)
  }

  @Test("should still finish a recorded accept after its QR code expired")
  func finishesARecordedAcceptAfterTheCodeExpired() async throws {
    // Given the QR code was scanned late in its life, the accept went unconfirmed, and the device
    // was not connected again before the QR code's TTL ran out. The scanner has been live since
    // the INVITE-ACCEPT reached it.
    let generatedAt = now - Fixture.pendingTtlMs - 60 * 60 * 1_000
    let acceptedAt = generatedAt + Fixture.pendingTtlMs - 60_000
    harness.store[Fixture.nonce] = Fixture.recordWithAccept(
      createdAt: generatedAt, acceptedAt: acceptedAt)
    try await harness.insertDirectConversation("conversation-1", .pending)
    harness.store.index((Fixture.nonce, generatedAt))

    // When the connection authenticates again
    let committed = try await harness.repository().resumeUnconfirmedAccepts { _ in }

    // Then the accept still goes out and commits, so the scanner's messages show
    #expect(committed == 1)
    #expect(harness.confirmedSends.count == 1)
    #expect(try await harness.conversation("conversation-1")?.status == .active)
    #expect(harness.store.recorded() == nil, "Expected the nonce to be burned")
  }

  @Test("should accept the recorded sender again after the QR code expired")
  func acceptsTheRecordedSenderAfterTheCodeExpired() async throws {
    // Given the same late accept, retried from the modal after the QR code's TTL
    let generatedAt = now - Fixture.pendingTtlMs - 60_000
    harness.store[Fixture.nonce] = Fixture.recordWithAccept(
      createdAt: generatedAt, acceptedAt: now - 120_000)

    // When
    let result = try await harness.repository().acceptInvitation(Fixture.acceptRequest())

    // Then it is the same accept, not a new use of an expired code
    guard case .success = result else {
      Issue.record("Expected success but was \(result)")
      return
    }
    #expect(harness.store.recorded() == nil, "Expected the nonce to be burned")
  }

  @Test("should still refuse any other sender once the QR code expired")
  func refusesAnyOtherSenderAfterTheCodeExpired() async throws {
    // Given an expired code whose accept is recorded for someone else
    let generatedAt = now - Fixture.pendingTtlMs - 60_000
    harness.store[Fixture.nonce] = Fixture.storedRecord(
      createdAt: generatedAt, acceptedSenderDid: Fixture.firstScanDid,
      acceptedSenderName: "Bojana", acceptedAt: now)

    // When
    let result = try await harness.repository().acceptInvitation(Fixture.acceptRequest())

    // Then the TTL still bounds every sender but the recorded one
    #expect(result == .rejected(reason: .expired))
    #expect(harness.confirmedSends.isEmpty)
  }

  @Test("should give up on a recorded accept once its own time runs out")
  func givesUpOnARecordedAcceptPastItsTime() async throws {
    // Given an accept recorded longer ago than it is given to be finished
    let acceptedAt = now - Fixture.unconfirmedAcceptTtlMs - 60_000
    let generatedAt = acceptedAt - 60_000
    harness.store[Fixture.nonce] = Fixture.recordWithAccept(
      createdAt: generatedAt, acceptedAt: acceptedAt)
    harness.store.index((Fixture.nonce, generatedAt))
    let repository = harness.repository()

    // When
    let committed = try await repository.resumeUnconfirmedAccepts { _ in }
    let retried = try await repository.acceptInvitation(Fixture.acceptRequest())

    // Then nothing is sent, from the outbox or from a retry
    #expect(committed == 0)
    #expect(retried == .rejected(reason: .expired))
    #expect(harness.confirmedSends.isEmpty)
  }

  @Test("should not read the store to resume accepts while the socket is down")
  func readsNothingWhileTheSocketIsDown() async throws {
    // Given the app lock is disconnecting the socket
    harness.store[Fixture.nonce] = Fixture.storedRecord()
    harness.socket.connected = false

    // When
    let committed = try await harness.repository().resumeUnconfirmedAccepts { _ in }

    // Then nothing could be confirmed, and a store read could reopen Navia behind the lock
    #expect(committed == 0)
    #expect(harness.navia.calls.isEmpty)
    #expect(harness.inviteNavia.calls.isEmpty)
  }

  @Test("should resume an accept through Navia's IfOpen operations only")
  func resumesThroughTheIfOpenOperationsOnly() async throws {
    // Given an unconfirmed accept, its hidden conversation and its index entry
    harness.store[Fixture.nonce] = Fixture.recordWithAccept()
    try await harness.insertDirectConversation("conversation-1", .pending)
    harness.store.index((Fixture.nonce, now))

    // When the outbox resumes it in the background
    let committed = try await harness.repository().resumeUnconfirmedAccepts { _ in }

    // Then it is sent and committed
    #expect(committed == 1)
    #expect(try await harness.conversation("conversation-1")?.status == .active)
    #expect(harness.store.recorded() == nil, "Expected the nonce to be burned")
    #expect(harness.store.indexedNonces.isEmpty)
    // and the index, the record, the pack and the burn all went through the operations that never
    // open Navia: `InviteNavia` has no other kind, so Android's checks of `get`, `insert`,
    // `update` and `remove` hold by construction
    #expect(
      harness.openNaviaPacks.contains { $0.from == Fixture.myDid && $0.to == Fixture.contactDid })
    #expect(
      harness.inviteNavia.calls.contains(
        .removeIfOpen(category: Fixture.category, key: Fixture.nonce)))
    #expect(harness.navia.calls.isEmpty)
  }

  @Test("should leave a recorded accept untouched while Navia is closed")
  func leavesARecordedAcceptWhileNaviaIsClosed() async throws {
    // Given an unconfirmed accept, and the app lock has closed Navia under a connection that is
    // still up
    let record = Fixture.recordWithAccept()
    harness.store[Fixture.nonce] = record
    try await harness.insertDirectConversation("conversation-1", .pending)
    harness.store.index((Fixture.nonce, now))
    harness.store.naviaOpen = false
    let repository = harness.repository()
    let cues = repository.unconfirmedAccepts

    // When the outbox runs
    let committed = try await repository.resumeUnconfirmedAccepts { _ in }

    // Then nothing is sent, written or retried, and Navia was never asked to open
    #expect(committed == 0)
    #expect(harness.confirmedSends.isEmpty)
    #expect(harness.store[Fixture.nonce] == record)
    #expect(harness.store.indexedNonces == [Fixture.nonce])
    #expect(try await harness.conversation("conversation-1")?.status == .pending)
    #expect(harness.createdConversations.isEmpty)
    #expect(harness.contactUpserts.isEmpty)
    #expect(!(await holdsCue(cues)), "Expected no retry cue")
    #expect(harness.navia.calls.isEmpty)

    // And once Navia is open again, the next pass finishes the accept
    harness.store.naviaOpen = true
    #expect(try await repository.resumeUnconfirmedAccepts { _ in } == 1)
    #expect(harness.store.recorded() == nil, "Expected the nonce to be burned")
  }

  @Test(
    "should send nothing and keep the record when Navia closes before the INVITE-ACCEPT is packed")
  func sendsNothingWhenNaviaClosesBeforeThePack() async throws {
    // Given Navia closes between the record read and the pack
    let record = Fixture.recordWithAccept()
    harness.store[Fixture.nonce] = record
    harness.store.index((Fixture.nonce, now))
    harness.inviteNavia.answerPack { _, _, _ in throw NaviaClosedError() }
    let repository = harness.repository()
    let cues = repository.unconfirmedAccepts

    // When
    let committed = try await repository.resumeUnconfirmedAccepts { _ in }

    // Then the pass stops before anything is written or sent
    #expect(committed == 0)
    #expect(harness.confirmedSends.isEmpty)
    #expect(harness.createdConversations.isEmpty)
    #expect(harness.store[Fixture.nonce] == record)
    #expect(!(await holdsCue(cues)), "Expected no retry cue")
    #expect(harness.navia.calls.isEmpty)
  }

  @Test("should finish without a second send when Navia closed before the nonce was burned")
  func finishesWithoutASecondSendAfterNaviaClosed() async throws {
    // Given the app lock closes Navia while the mediator's confirmation is on its way
    harness.store[Fixture.nonce] = Fixture.recordWithAccept()
    try await harness.insertDirectConversation("conversation-1", .pending)
    harness.store.index((Fixture.nonce, now))
    let store = harness.store
    harness.socket.stub { stubs in
      stubs.sendRoutedAndConfirm = { _, _ in
        store.naviaOpen = false
        return .acked
      }
    }
    let repository = harness.repository()
    let cues = repository.unconfirmedAccepts
    let activated = CommittedConversations()

    // When
    let first = try await repository.resumeUnconfirmedAccepts { activated.append($0) }

    // Then the conversation is live, the record and its nonce are kept, and no retry is cued
    #expect(first == 0)
    #expect(activated.all.isEmpty)
    #expect(try await harness.conversation("conversation-1")?.status == .active)
    #expect(harness.store.recorded()?.optString("accepted_sender_did") == Fixture.contactDid)
    #expect(!(await holdsCue(cues)), "Expected no retry cue")

    // When Navia is open again on the next connection
    harness.store.naviaOpen = true
    let second = try await repository.resumeUnconfirmedAccepts { activated.append($0) }

    // Then the accept is finished without the INVITE-ACCEPT going out again, and reported
    #expect(second == 1)
    #expect(activated.all == ["conversation-1"])
    #expect(harness.confirmedSends.count == 1)
    #expect(harness.store.recorded() == nil, "Expected the nonce to be burned")
    #expect(harness.navia.calls.isEmpty)
  }

  @Test("should signal an accept the mediator did not confirm")
  func signalsAnUnconfirmedAccept() async throws {
    // Given
    harness.store[Fixture.nonce] = Fixture.storedRecord()
    harness.socket.stub { $0.sendRoutedAndConfirm = { _, _ in .timedOut } }
    let repository = harness.repository()
    let cues = repository.unconfirmedAccepts

    // When
    _ = try await repository.acceptInvitation(Fixture.acceptRequest())

    // Then the outbox is asked to try again without waiting for a reconnect
    #expect(await holdsCue(cues))
  }

  @Test("should finish an unconfirmed accept while the socket stays connected")
  func finishesAnUnconfirmedAcceptWhileConnected() async throws {
    // Given the outbox running on an authenticated connection that stays up
    harness.store[Fixture.nonce] = Fixture.storedRecord()
    harness.store.index((Fixture.nonce, now))
    let replies = Replies<AckResult>(.timedOut, .acked)
    harness.socket.stub { $0.sendRoutedAndConfirm = { _, _ in replies.next() } }

    try await assertAcceptRetriedWhileConnected(
      expectedFailure: "INVITE-ACCEPT not confirmed by the mediator")
  }

  @Test(
    "should finish a confirmed accept whose conversation was not activated while the socket stays connected"
  )
  func finishesAnAcceptNotActivatedWhileConnected() async throws {
    try await assertConfirmedAcceptRetriedWhileConnected(
      expectedFailure: "Could not activate the conversation"
    ) { false }
  }

  @Test(
    "should finish a confirmed accept whose activation threw while the socket stays connected")
  func finishesAnAcceptWhoseActivationThrewWhileConnected() async throws {
    try await assertConfirmedAcceptRetriedWhileConnected(
      expectedFailure: "Failed to accept the invitation: TestFailure"
    ) {
      throw TestFailure("database is locked")
    }
  }

  /// The mediator confirms the INVITE-ACCEPT, so the scanner is live on it, but the first
  /// activation of its conversation fails as `failActivation` does. No reconnect comes: the
  /// outbox has to send it again after the retry delay, and commit it on the same row.
  func assertConfirmedAcceptRetriedWhileConnected(
    expectedFailure: String, failActivation: @escaping @Sendable () throws -> Bool,
    sourceLocation: SourceLocation = #_sourceLocation
  ) async throws {
    // Given the outbox running on an authenticated connection that stays up
    harness.store[Fixture.nonce] = Fixture.storedRecord()
    harness.store.index((Fixture.nonce, now))
    harness.failNextStatusUpdate(failActivation)

    try await assertAcceptRetriedWhileConnected(
      expectedFailure: expectedFailure, sourceLocation: sourceLocation)
  }

  /// Runs the resume of unconfirmed accepts as the app does on a connection that stays up, makes
  /// the user's accept, which fails with `expectedFailure`, then checks that the resume sends it
  /// again after the retry delay, not before, and commits it on the row the first attempt
  /// recorded.
  func assertAcceptRetriedWhileConnected(
    expectedFailure: String, sourceLocation: SourceLocation = #_sourceLocation
  ) async throws {
    let repository = harness.repository()
    let time = VirtualTime()
    let resume = ResumeUnconfirmedInviteAcceptsUseCase(
      inviteRepository: repository,
      sleep: { try await time.sleep(for: $0) }, log: harness.logs.log(.contacts))
    let outbox = Task { try await resume.resumeUntilCancelled() }
    defer { outbox.cancel() }
    // Its first pass, at once, reads the offer, which holds no accept yet
    let inviteNavia = harness.inviteNavia
    #expect(
      await waitUntil {
        repository.unconfirmedAcceptReaderCount == 1
          && inviteNavia.calls.contains(.getIfOpen(category: Fixture.category, key: Fixture.nonce))
      }, sourceLocation: sourceLocation)

    // When the user's accept fails behind a decode backlog, and they dismiss the modal
    let result = try await repository.acceptInvitation(Fixture.acceptRequest())
    #expect(result == .failed(message: expectedFailure), sourceLocation: sourceLocation)

    // Then no reconnect comes, but after the retry delay the accept goes out again
    #expect(await waitUntil { time.sleeperCount == 1 }, sourceLocation: sourceLocation)
    time.advance(by: AppConstants.Invite.unconfirmedAcceptRetryDelay - .milliseconds(1))
    #expect(time.sleeperCount == 1, sourceLocation: sourceLocation)
    #expect(harness.confirmedSends.count == 1, sourceLocation: sourceLocation)
    time.advance(by: .milliseconds(2))
    #expect(await waitUntil { harness.confirmedSends.count == 2 }, sourceLocation: sourceLocation)
    var rows = try await harness.conversations()
    for _ in 0..<1_000 where rows.first?.status != .active || harness.store.recorded() != nil {
      try await Task.sleep(for: .milliseconds(1))
      rows = try await harness.conversations()
    }
    // and commits on the row the first attempt recorded
    #expect(rows.count == 1, sourceLocation: sourceLocation)
    let row = try #require(rows.first, sourceLocation: sourceLocation)
    #expect(row.status == .active, sourceLocation: sourceLocation)
    #expect(
      harness.store.recorded() == nil, "Expected the nonce to be burned",
      sourceLocation: sourceLocation)
    outbox.cancel()
    _ = await outbox.result
  }
}
