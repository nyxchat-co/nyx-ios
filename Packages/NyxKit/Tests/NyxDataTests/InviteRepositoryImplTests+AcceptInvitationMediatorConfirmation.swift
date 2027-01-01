import Foundation
@preconcurrency import Navia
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

/// The tests of `InviteRepositoryImplTests` on acceptInvitation mediator confirmation.
extension InviteRepositoryImplTests {
  // MARK: - acceptInvitation mediator confirmation

  @Test("should hand the INVITE-ACCEPT to a confirmed send, never a fire-and-forget one")
  func handsTheInviteAcceptToAConfirmedSend() async throws {
    // Given
    harness.store[Fixture.nonce] = Fixture.storedRecord()

    // When
    let result = try await harness.repository().acceptInvitation(Fixture.acceptRequest())

    // Then the packed INVITE-ACCEPT goes out through the send the mediator confirms
    guard case .success = result else {
      Issue.record("Expected success but was \(result)")
      return
    }
    #expect(harness.confirmedSends == ["packed-jwe"])
    #expect(harness.sentMessages.isEmpty)
  }

  @Test("should record the accept before the INVITE-ACCEPT goes out")
  func recordsTheAcceptBeforeTheSend() async throws {
    // Given
    harness.store[Fixture.nonce] = Fixture.storedRecord()
    let recordedAtSend = Captured<String>()
    let rowsAtSend = Captured<[Conversation]>()
    let harness = harness
    harness.socket.stub { stubs in
      stubs.sendRoutedAndConfirm = { _, _ in
        if let record = harness.store[Fixture.nonce] { recordedAtSend.set(record) }
        rowsAtSend.set(try await harness.conversations())
        return .timedOut
      }
    }

    // When
    _ = try await harness.repository().acceptInvitation(Fixture.acceptRequest())

    // Then by the time it is on the wire, the sender is on the pending connection
    let recorded = try JSONObject(parsing: try #require(recordedAtSend.value))
    #expect(recorded.optString("accepted_sender_did") == Fixture.contactDid)
    #expect(recorded.optString("accepted_sender_name") == "Bojana")
    #expect(recorded.optString("my_pairwise_did") == Fixture.myDid)
    // with the time it was recorded, which the time left to finish it counts from
    let acceptedAt = recorded.optLong("accepted_at", fallback: 0)
    #expect(
      (0...60_000).contains(now - acceptedAt), "Expected a recent accepted_at, was \(acceptedAt)")
    // and a hidden PENDING conversation with the sender exists to file its early messages
    let rows = try #require(rowsAtSend.value)
    #expect(rows.count == 1)
    let row = try #require(rows.first)
    #expect(row.status == .pending)
    #expect(row.participants.filter { !$0.isCurrentUser }.map(\.userId) == [Fixture.contactDid])
    #expect(row.participants.filter(\.isCurrentUser).map(\.userId) == [Fixture.myDid])
  }

  @Test("should activate the hidden conversation once the mediator confirms the INVITE-ACCEPT")
  func activatesTheHiddenConversationOnConfirmation() async throws {
    // Given
    harness.store[Fixture.nonce] = Fixture.storedRecord()

    // When
    let result = try await harness.repository().acceptInvitation(Fixture.acceptRequest())

    // Then the row recorded before the send is the one that goes ACTIVE, and the nonce burns
    guard case .success(let conversationId) = result else {
      Issue.record("Expected success but was \(result)")
      return
    }
    #expect(try await harness.conversation(conversationId)?.status == .active)
    #expect(try await harness.conversations().count == 1)
    #expect(harness.store.recorded() == nil, "Expected the nonce to be burned")
  }

  @Test(
    "should hand the new contact's ring tokens on once the accept is confirmed and the chat active")
  func givesRingTokensOnceActive() async throws {
    // Given
    harness.store[Fixture.nonce] = Fixture.storedRecord()
    let harness = harness
    let rings = ActivatedConversations { harness.contactUpserts.count }

    // When
    let result = try await harness.repository(newContactRings: rings).acceptInvitation(
      Fixture.acceptRequest())

    // Then the chat is told with its contact already stored
    guard case .success(let conversationId) = result else {
      Issue.record("Expected success but was \(result)")
      return
    }
    #expect(rings.ids == [conversationId])
    #expect(rings.contactsThen == [1])
  }

  @Test(
    "should commit nothing and keep the nonce when the mediator does not confirm the INVITE-ACCEPT",
    arguments: [AckResult.timedOut, .notConnected, .failed(reason: "WebSocket disconnected")])
  func commitsNothingWhenUnconfirmed(outcome: AckResult) async throws {
    // Given the INVITE-ACCEPT may have been queued on a socket that then dropped
    harness.store[Fixture.nonce] = Fixture.storedRecord()
    harness.socket.stub { $0.sendRoutedAndConfirm = { _, _ in outcome } }

    // When
    let result = try await harness.repository().acceptInvitation(Fixture.acceptRequest())

    // Then no ACTIVE conversation, no contact, and the invitation stays acceptable
    #expect(result == .failed(message: "INVITE-ACCEPT not confirmed by the mediator"))
    #expect(try await harness.conversations().allSatisfy { $0.status == .pending })
    #expect(harness.statusUpdates == 0)
    #expect(harness.contactUpserts.isEmpty)
    #expect(!harness.naviaRemoved())
    // and the accept stays recorded, for a retry or the next connect
    #expect(harness.store.recorded()?.optString("accepted_sender_did") == Fixture.contactDid)
  }

  @Test("should end an accept whose requester the mediator does not know any more")
  func endsAnAcceptToARequesterThatIsGone() async throws {
    // Given the requester's app closed its DID while the request waited
    harness.store[Fixture.nonce] = Fixture.storedRecord()
    harness.store.index((Fixture.nonce, now))
    harness.socket.stub {
      $0.sendRoutedAndConfirm = { _, _ in .nacked(code: .gone, retryAfterSeconds: nil) }
    }
    let repository = harness.repository()
    _ = try await repository.storePendingInvitation(request(from: Fixture.contactDid))
    let cues = repository.unconfirmedAccepts

    // When
    let result = try await repository.acceptInvitation(Fixture.acceptRequest())

    // Then nothing is left that could send it again
    #expect(result == .rejected(reason: .requesterGone))
    #expect(!(await holdsCue(cues)))
    #expect(harness.store.recorded() == nil)
    #expect(harness.store.indexedNonces.isEmpty)
    #expect(try await harness.conversations().isEmpty)
    #expect(try await harness.db.pendingInvitations.getAll().isEmpty)
    #expect(harness.advertiser.advertisedLater == [Fixture.myDid])
  }

  @Test("should answer the second scan of a code after the first one's requester is gone")
  func answersTheSecondScanAfterTheFirstIsGone() async throws {
    // Given the requester deleted the waiting chat and scanned the code again
    harness.store[Fixture.nonce] = Fixture.storedRecord()
    let gone = Replies(true, false)
    harness.socket.stub {
      $0.sendRoutedAndConfirm = { _, _ in
        gone.next() ? .nacked(code: .gone, retryAfterSeconds: nil) : .acked
      }
    }
    let repository = harness.repository()
    for sender in [Fixture.contactDid, Fixture.secondScannerDid] {
      _ = try await repository.storePendingInvitation(request(from: sender))
    }

    // When
    let first = try await repository.acceptInvitation(Fixture.acceptRequest())
    let waiting = try await harness.db.pendingInvitations.getAll().map(\.senderDid)
    let second = try await repository.acceptInvitation(
      AcceptInvitationRequest(
        inviteId: Fixture.nonce, senderDid: Fixture.secondScannerDid, senderName: "Bojana",
        receiverDid: Fixture.myDid))

    // Then
    #expect(first == .rejected(reason: .requesterGone))
    #expect(waiting == [Fixture.secondScannerDid])
    guard case .success = second else {
      Issue.record("Expected success but was \(second)")
      return
    }
    #expect(try await harness.conversations().count == 1)
  }

  private func request(from senderDid: String) -> ConnectionInvitation {
    ConnectionInvitation(
      inviteId: Fixture.nonce, senderName: "Bojana", senderDid: senderDid,
      receiverDid: Fixture.myDid, timestamp: now)
  }

  @Test("should send nothing when the accept cannot be recorded")
  func sendsNothingWhenTheAcceptCannotBeRecorded() async throws {
    // Given the secure store refuses the update
    harness.store[Fixture.nonce] = Fixture.storedRecord()
    harness.navia.stub {
      $0.updateSecureData = { _, _, _ in .error(.databaseError(message: "store locked")) }
    }

    // When
    let result = try await harness.repository().acceptInvitation(Fixture.acceptRequest())

    // Then an accept that went out unrecorded could never be finished
    #expect(result == .failed(message: "Could not record the accept"))
    #expect(harness.confirmedSends.isEmpty)
    #expect(!harness.naviaRemoved())
    // and no hidden conversation is left behind that no record points at
    #expect(harness.createdConversations.isEmpty)
  }

  @Test("should create the hidden conversation on the next attempt when it was never written")
  func createsTheHiddenConversationOnTheNextAttempt() async throws {
    // Given the accept was recorded, but the process died before its conversation was written
    harness.store[Fixture.nonce] = Fixture.recordWithAccept()
    harness.store.index((Fixture.nonce, now))
    let activated = CommittedConversations()

    // When the outbox resumes it
    let committed = try await harness.repository().resumeUnconfirmedAccepts {
      activated.append($0)
    }

    // Then the row is written then, and the accept commits on it
    #expect(committed == 1)
    let rows = try await harness.conversations()
    let row = try #require(rows.first)
    #expect(rows.count == 1)
    #expect(row.status == .active)
    #expect(activated.all == [row.id])
    #expect(row.participants.filter { !$0.isCurrentUser }.map(\.userId) == [Fixture.contactDid])
    #expect(harness.store.recorded() == nil, "Expected the nonce to be burned")
  }

  @Test("should accept on a retry after the first INVITE-ACCEPT went unconfirmed")
  func acceptsOnARetryAfterAnUnconfirmedOne() async throws {
    // Given the first confirmation times out, the second arrives
    harness.store[Fixture.nonce] = Fixture.storedRecord()
    let replies = Replies<AckResult>(.timedOut, .acked)
    harness.socket.stub { $0.sendRoutedAndConfirm = { _, _ in replies.next() } }
    let repository = harness.repository()

    // When the user taps Accept again after the error
    let first = try await repository.acceptInvitation(Fixture.acceptRequest())
    let second = try await repository.acceptInvitation(Fixture.acceptRequest())

    // Then the retry goes through against the nonce the first attempt kept
    #expect(first == .failed(message: "INVITE-ACCEPT not confirmed by the mediator"))
    guard case .success(let conversationId) = second else {
      Issue.record("Expected success but was \(second)")
      return
    }
    #expect(harness.confirmedSends.count == 2)
    // on the conversation the first attempt recorded, not a second one
    #expect(harness.createdConversations.count == 1)
    #expect(try await harness.conversations().map(\.id) == [conversationId])
    #expect(try await harness.conversation(conversationId)?.status == .active)
    #expect(harness.store.recorded() == nil, "Expected the nonce to be burned")
  }

  @Test("should refuse an accept for another scan of the code once one is recorded")
  func refusesAnotherScanOnceOneIsRecorded() async throws {
    // Given the same QR code scanned twice; the first scan's accept went out unconfirmed
    harness.store[Fixture.nonce] = Fixture.storedRecord(
      acceptedSenderDid: Fixture.firstScanDid, acceptedSenderName: "Bojana")

    // When the second scan's invitation is accepted
    let result = try await harness.repository().acceptInvitation(Fixture.acceptRequest())

    // Then the first may already be live on the scanner, so the second is never answered
    #expect(result == .rejected(reason: .anotherScanAccepted))
    #expect(harness.confirmedSends.isEmpty)
    #expect(harness.createdConversations.isEmpty)
    #expect(!harness.naviaUpdated)
  }

  @Test("should land on the existing conversation when the accept was committed meanwhile")
  func landsOnTheConversationCommittedMeanwhile() async throws {
    // Given the outbox committed the accept while the modal still showed the invitation
    try await harness.insertDirectConversation("conversation-1", .active)

    // When the user taps Accept again
    let result = try await harness.repository().acceptInvitation(Fixture.acceptRequest())

    // Then it is the same accept, not an invitation that is no longer valid
    #expect(result == .success(conversationId: "conversation-1"))
    #expect(harness.confirmedSends.isEmpty)
  }

  @Test(
    "should burn the nonce without a second send when the accept went ACTIVE before the process died"
  )
  func burnsTheNonceOfAnAcceptAlreadyActive() async throws {
    // Given the accept is still recorded, but its conversation already went ACTIVE
    harness.store[Fixture.nonce] = Fixture.storedRecord(acceptedSenderDid: Fixture.contactDid)
    try await harness.insertDirectConversation("conversation-1", .active)

    // When
    let rings = ActivatedConversations()
    let result = try await harness.repository(newContactRings: rings).acceptInvitation(
      Fixture.acceptRequest())
    #expect(rings.ids == ["conversation-1"])

    // Then no second row, no second INVITE-ACCEPT, and the nonce is burned
    #expect(result == .success(conversationId: "conversation-1"))
    #expect(harness.confirmedSends.isEmpty)
    #expect(harness.createdConversations.isEmpty)
    #expect(harness.store.recorded() == nil, "Expected the nonce to be burned")
    // and the contact is stored again, since the process may have died before it was
    #expect(
      harness.contactUpserts == [
        .upsertDirectContact(
          conversationId: "conversation-1", peerDid: Fixture.contactDid, displayName: "Bojana")
      ])
  }

  @Test("should wait out a reconnect window before sending the INVITE-ACCEPT")
  func waitsOutAReconnectWindow() async throws {
    // Given the socket is re-authenticating when the user taps Accept
    harness.store[Fixture.nonce] = Fixture.storedRecord()
    harness.socket.connected = false
    let socketBack = TestGate()
    harness.socket.stub { stubs in
      stubs.awaitConnected = { timeoutMs in
        // The grace before anything is packed passes: the socket is back by then
        if timeoutMs == Fixture.networkActionGraceMs { return true }
        try await socketBack.wait()
        return true
      }
    }
    let repository = harness.repository()

    // When
    let accept = Task { try await repository.acceptInvitation(Fixture.acceptRequest()) }
    let socket = harness.socket
    #expect(
      await waitUntil {
        socket.calls.contains(.awaitConnected(timeoutMs: Fixture.sendWaitForAuthMs))
      })

    // Then it waits the whole send budget for the socket, and sends nothing meanwhile
    #expect(harness.confirmedSends.isEmpty)

    // and once the socket authenticates, the INVITE-ACCEPT goes out and the accept completes
    socketBack.open()
    let result = try await accept.value
    guard case .success = result else {
      Issue.record("Expected success but was \(result)")
      return
    }
    #expect(harness.confirmedSends.count == 1)
  }

  @Test("should fail without sending or committing when the socket stays down")
  func failsWhenTheSocketStaysDown() async throws {
    // Given an authenticated socket at the grace, gone by the time the send wants it
    harness.store[Fixture.nonce] = Fixture.storedRecord()
    harness.socket.stub {
      $0.awaitConnected = { timeoutMs in timeoutMs == Fixture.networkActionGraceMs }
    }

    // When
    let result = try await harness.repository().acceptInvitation(Fixture.acceptRequest())

    // Then nothing may have gone out, so nothing is recorded either
    #expect(result == .failed(message: "WebSocket not connected"))
    #expect(harness.confirmedSends.isEmpty)
    #expect(harness.sentMessages.isEmpty)
    #expect(harness.createdConversations.isEmpty)
    #expect(!harness.naviaUpdated)
    #expect(!harness.naviaRemoved())
  }

  @Test("should say it needs a connection, before packing anything, when the socket is down")
  func needsConnectionBeforePacking() async throws {
    // Given no authenticated socket within the grace
    harness.store[Fixture.nonce] = Fixture.storedRecord()
    harness.socket.stub { $0.awaitConnected = { _ in false } }

    // When
    let result = try await harness.repository().acceptInvitation(Fixture.acceptRequest())

    // Then the invitation stays acceptable: nothing packed, sent or recorded
    #expect(result == .needsConnection)
    #expect(harness.socket.calls == [.awaitConnected(timeoutMs: Fixture.networkActionGraceMs)])
    #expect(harness.sentMessages.isEmpty)
    #expect(harness.createdConversations.isEmpty)
    #expect(harness.store.recorded() != nil, "Expected the nonce to be kept")
  }

  @Test("should dial the main socket for an answer that waited while the socket was let go")
  func dialsForAnAnswerThatWaited() async throws {
    // Given
    harness.store[Fixture.nonce] = Fixture.storedRecord()
    let up = OSAllocatedUnfairLock(initialState: false)
    harness.socket.stub { $0.awaitConnected = { _ in up.withLock { $0 } } }
    let repository = harness.repository(bringUpMainSocket: { up.withLock { $0 = true } })

    // When
    let result = try await repository.acceptInvitation(Fixture.acceptRequest())

    // Then
    guard case .success = result else {
      Issue.record("Expected success but was \(result)")
      return
    }
    #expect(harness.confirmedSends.count == 1)
  }

  @Test(
    "should propagate cancellation while the INVITE-ACCEPT awaits the mediator and keep the nonce")
  func propagatesCancellationWhileAwaitingTheMediator() async throws {
    // Given the modal's task is cancelled during the wait
    harness.store[Fixture.nonce] = Fixture.storedRecord()
    harness.socket.stub { $0.sendRoutedAndConfirm = { _, _ in throw CancellationError() } }

    // When
    let repository = harness.repository()
    let ended = await outcome { try await repository.acceptInvitation(Fixture.acceptRequest()) }

    // Then
    #expect(ended.failureError is CancellationError, "Expected a cancellation, was \(ended)")
    #expect(harness.statusUpdates == 0)
    #expect(!harness.naviaRemoved())
  }

  @Test("should log an unconfirmed INVITE-ACCEPT as fixed text with no DID in it")
  func logsAnUnconfirmedAcceptAsFixedText() async throws {
    // Given the failure reason could quote anything, so it stays out of the log
    harness.store[Fixture.nonce] = Fixture.storedRecord()
    harness.socket.stub {
      $0.sendRoutedAndConfirm = { _, _ in .failed(reason: "WebSocket disconnected") }
    }

    // When
    _ = try await harness.repository().acceptInvitation(Fixture.acceptRequest())

    // Then a warning writes in release builds as well
    #expect(
      harness.flowLogs.messages(at: .warning) == [
        "INVITE-ACCEPT not confirmed by the mediator (connection lost) - kept for a retry"
      ])
  }

  @Test(
    "should fail a refused pack by the error's type, with no Navia text or DID in the result or the log"
  )
  func failsARefusedPackByType() async throws {
    // Given Navia refuses the pack with text that quotes a DID and its own detail
    harness.store[Fixture.nonce] = Fixture.storedRecord()
    harness.navia.stub {
      $0.packRouted = { _, _, _ in
        .error(
          .cryptoError(
            message: "Message encryption failed: askar unknown recipient \(Fixture.contactDid)"))
      }
    }

    // When
    let result = try await harness.repository().acceptInvitation(Fixture.acceptRequest())

    // Then the result names the type only, and so does every log line
    #expect(result == .failed(message: "Failed to pack the INVITE-ACCEPT: CryptoError"))
    let lines = harness.logs.messages + harness.flowLogs.messages
    #expect(!lines.isEmpty)
    #expect(
      lines.allSatisfy { !$0.contains("askar") && !$0.contains(Fixture.contactDid) }, "\(lines)")
    #expect(harness.confirmedSends.isEmpty)
  }

  @Test("should log a failed accept by the failure's type, with no DID")
  func logsAFailedAcceptByType() async throws {
    // Given the send throws with text that quotes a DID
    harness.store[Fixture.nonce] = Fixture.storedRecord()
    harness.socket.stub {
      $0.sendRoutedAndConfirm = { _, _ in
        throw TestFailure("socket closed sending to \(Fixture.contactDid)")
      }
    }

    // When
    _ = try await harness.repository().acceptInvitation(Fixture.acceptRequest())

    // Then it is logged by type only
    let errors = harness.flowLogs.messages(at: .error)
    #expect(errors.contains("Failed to accept invitation (TestFailure)"), "\(errors)")
    #expect(errors.allSatisfy { !$0.contains("did:") }, "\(errors)")
  }

  @Test(
    "should keep a Navia error's text out of the logs on a resume whose record read and pack fail")
  func keepsNaviaTextOutOfTheLogsOnAResume() async throws {
    // Given on the resume, Navia refuses the record read once, and then the pack
    harness.store[Fixture.nonce] = Fixture.storedRecord(
      acceptedSenderDid: Fixture.contactDid, acceptedSenderName: "Bojana")
    try await harness.insertDirectConversation("conversation-1", .pending)
    harness.store.index((Fixture.nonce, now))
    harness.store.failNextReadOf = Fixture.nonce
    harness.inviteNavia.answerPack { _, _, _ in
      throw DidCommError.DatabaseError(
        message: "Database error: askar no key for \(Fixture.contactDid)")
    }
    let repository = harness.repository()

    // When
    _ = try await repository.resumeUnconfirmedAccepts { _ in }
    _ = try await repository.resumeUnconfirmedAccepts { _ in }

    // Then each failure is logged by type, never by Navia's text
    let lines = harness.logs.messages + harness.flowLogs.messages
    #expect(
      lines.contains("Could not read pending connection (GeneralError)"), "\(lines)")
    #expect(lines.contains("Failed to pack INVITE-ACCEPT (GeneralError)"), "\(lines)")
    #expect(
      lines.allSatisfy { !$0.contains("askar") && !$0.contains(Fixture.contactDid) }, "\(lines)")
    #expect(harness.confirmedSends.isEmpty)
  }
}

private final class ActivatedConversations: NewContactRings {
  private let recorded = OSAllocatedUnfairLock(initialState: [String]())

  private let stored = OSAllocatedUnfairLock(initialState: [Int]())
  private let contacts: @Sendable () -> Int

  init(contacts: @escaping @Sendable () -> Int = { 0 }) { self.contacts = contacts }

  var ids: [String] { recorded.withLock { $0 } }

  /// How many contacts were stored each time a chat was told.
  var contactsThen: [Int] { stored.withLock { $0 } }

  func contactActive(conversationId: String) async {
    let count = contacts()
    stored.withLock { $0.append(count) }
    recorded.withLock { $0.append(conversationId) }
  }
}
