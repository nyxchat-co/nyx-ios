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

/// The tests of `InviteRepositoryImplTests` on acceptInvitation validation gate.
extension InviteRepositoryImplTests {
  // MARK: - acceptInvitation validation gate

  @Test("should accept and burn the nonce when the invitation matches a pending connection")
  func acceptsAndBurnsTheNonce() async throws {
    // Given
    harness.store[Fixture.nonce] = Fixture.storedRecord()

    // When
    let result = try await harness.repository().acceptInvitation(Fixture.acceptRequest())

    // Then
    guard case .success = result else {
      Issue.record("Expected success but was \(result)")
      return
    }
    #expect(harness.createdConversations.count == 1)
    // The nonce is burned so the same QR cannot be replayed against us
    #expect(harness.naviaRemoved())
  }

  /// The body of the INVITE-ACCEPT the repository packed.
  func acceptBody() throws -> JSONObject {
    let packed = try #require(harness.naviaPacks.first)
    let message = try JSONObject(parsing: packed.plaintext)
    return try #require(message.optJSONObject("body"))
  }

  @Test(
    "should say shown in the INVITE-ACCEPT and verify the row when the code never left the screen")
  func saysShownForACodeThatNeverLeft() async throws {
    harness.store[Fixture.nonce] = Fixture.storedRecord()

    let result = try await harness.repository().acceptInvitation(Fixture.acceptRequest())

    guard case .success(let conversationId) = result else {
      Issue.record("Expected success but was \(result)")
      return
    }
    let body = try acceptBody()
    #expect(InviteVerificationBody.parseShown(.object(body)))
    #expect(
      harness.contactVerification.calls == [.activateShownInvite(conversationId: conversationId)])
    #expect(harness.plainStatusUpdates == 0)
  }

  @Test("should say nothing of shown and verify nothing once the code was exported")
  func saysNothingOfShownForAnExportedCode() async throws {
    harness.store[Fixture.nonce] = Fixture.storedRecord(exported: true)

    let result = try await harness.repository().acceptInvitation(Fixture.acceptRequest())

    guard case .success = result else {
      Issue.record("Expected success but was \(result)")
      return
    }
    let body = try acceptBody()
    #expect(!body.has("shown"))
    #expect(harness.contactVerification.calls.isEmpty)
    #expect(harness.plainStatusUpdates == 1)
  }

  @Test("should keep the exported flag when it records the accept")
  func keepsTheExportedFlagWhenRecordingTheAccept() async throws {
    harness.store[Fixture.nonce] = Fixture.storedRecord(exported: true)
    let recorded = OSAllocatedUnfairLock<JSONObject?>(initialState: nil)
    let store = harness.store
    harness.socket.stub { stubs in
      stubs.sendRoutedAndConfirm = { _, _ in
        recorded.withLock { $0 = store.recorded() }
        return .timedOut
      }
    }

    _ = try await harness.repository().acceptInvitation(Fixture.acceptRequest())

    #expect(recorded.withLock { $0 }?.optBoolean("exported") == true)
  }

  @Test("should mark a code exported before it leaves, and keep the rest of the record")
  func marksACodeExported() async throws {
    harness.store[Fixture.nonce] = Fixture.storedRecord()

    let first = await harness.repository().markExported(nonce: Fixture.nonce)
    let again = await harness.repository().markExported(nonce: Fixture.nonce)

    #expect(first && again)
    #expect(harness.store.recorded()?.optBoolean("exported") == true)
    #expect(harness.store.recorded()?.optString("my_pairwise_did") == Fixture.myDid)
  }

  @Test(
    "should leave a record whose accept is recorded as it is when the code is exported afterwards")
  func leavesAnAnsweredRecordAlone() async throws {
    harness.store[Fixture.nonce] = Fixture.recordWithAccept()

    let marked = await harness.repository().markExported(nonce: Fixture.nonce)

    #expect(marked)
    #expect(harness.store.recorded()?.has("exported") == false)
  }

  @Test("should let a code with no record go out, and refuse one whose record cannot be read")
  func marksExportedWhenThereIsNoRecordOrItFailsToRead() async throws {
    #expect(await harness.repository().markExported(nonce: Fixture.nonce))

    harness.store[Fixture.nonce] = Fixture.storedRecord()
    harness.store.failNextReadOf = Fixture.nonce

    #expect(await !harness.repository().markExported(nonce: Fixture.nonce))
    #expect(harness.store.recorded()?.has("exported") == false)
  }

  @Test("should drop the stored scan of a code when its pending connection is deleted")
  func dropsTheStoredScansOfADeletedCode() async throws {
    harness.store[Fixture.nonce] = Fixture.storedRecord()
    _ = try await harness.db.pendingInvitations.insert(
      PendingInvitationRecord(
        inviteId: Fixture.nonce, senderDid: Fixture.contactDid, senderName: "Bojana",
        receiverDid: Fixture.myDid, receivedAt: now))

    _ = await harness.repository().deletePendingConnection(nonce: Fixture.nonce)

    #expect(
      try await harness.db.pendingInvitations.get(
        inviteId: Fixture.nonce, senderDid: Fixture.contactDid) == nil)
  }

  @Test("should refuse to accept an invitation whose nonce we never issued")
  func refusesAnUnknownNonce() async throws {
    // When
    let result = try await harness.repository().acceptInvitation(Fixture.acceptRequest())

    // Then nothing irreversible happens, and the reason is typed so the UI can localize it
    #expect(result == .rejected(reason: .unknownNonce))
    #expect(harness.createdConversations.isEmpty)
    #expect(harness.sentMessages.isEmpty)
    #expect(harness.confirmedSends.isEmpty)
  }

  @Test("should refuse to accept an invitation addressed to a DID we did not publish")
  func refusesAnUnpublishedDid() async throws {
    // Given
    harness.store[Fixture.nonce] = Fixture.storedRecord(
      pairwiseDid: "did:peer:2.EzSomeOtherPairwiseDid")

    // When
    let result = try await harness.repository().acceptInvitation(Fixture.acceptRequest())

    // Then
    #expect(result == .rejected(reason: .didMismatch))
    #expect(harness.createdConversations.isEmpty)
    #expect(harness.sentMessages.isEmpty)
    #expect(harness.confirmedSends.isEmpty)
  }

  @Test("should refuse to accept an invitation against an expired pending connection")
  func refusesAnExpiredPendingConnection() async throws {
    // Given
    harness.store[Fixture.nonce] = Fixture.storedRecord(
      createdAt: now - Fixture.pendingTtlMs - 1_000)

    // When
    let result = try await harness.repository().acceptInvitation(Fixture.acceptRequest())

    // Then
    #expect(result == .rejected(reason: .expired))
    #expect(harness.createdConversations.isEmpty)
  }

  private func store(_ inviteId: String, receivedAt: Int64) async throws {
    _ = try await harness.repository().storePendingInvitation(
      ConnectionInvitation(
        inviteId: inviteId, senderName: "Bojana", senderDid: Fixture.contactDid,
        receiverDid: Fixture.myDid, message: "", timestamp: receivedAt))
  }

  private func listedInvitations() async throws -> [String] {
    var invitations = harness.repository().observePendingInvitations().makeAsyncIterator()
    return try #require(try await invitations.next()).map(\.inviteId)
  }

  @Test("should still accept a request that waited two days for an answer")
  func acceptsARequestLeftForTwoDays() async throws {
    // Given - it came to a link made three days ago
    let day: Int64 = 24 * 60 * 60 * 1_000
    harness.store[Fixture.nonce] = Fixture.storedRecord(createdAt: now - 3 * day)
    try await store(Fixture.nonce, receivedAt: now - 2 * day)

    // When
    let listed = try await listedInvitations()
    let result = try await harness.repository().acceptInvitation(Fixture.acceptRequest())

    // Then
    #expect(listed == [Fixture.nonce])
    if case .success = result {} else { Issue.record("Expected success but was \(result)") }
  }

  @Test("should drop a request once its pending connection has ended")
  func dropsARequestWithItsRecord() async throws {
    // Given - one request whose record is past its time, one whose record is gone, one still live
    for inviteId in ["expired", "gone", Fixture.nonce] {
      try await store(inviteId, receivedAt: now)
    }
    harness.store["expired"] = Fixture.storedRecord(
      createdAt: now - Fixture.pendingTtlMs - 1, nonce: "expired")
    harness.store[Fixture.nonce] = Fixture.storedRecord()

    // When / Then
    #expect(try await listedInvitations() == [Fixture.nonce])
  }

  @Test("should leave the nonce intact when conversation creation fails")
  func keepsTheNonceWhenCreationFails() async throws {
    // Given conversation creation is the retryable step
    harness.store[Fixture.nonce] = Fixture.storedRecord()
    harness.messageRepository.stub {
      $0.createConversation = { _ in throw TestFailure("db unavailable") }
    }

    // When
    let result = try await harness.repository().acceptInvitation(Fixture.acceptRequest())

    // Then burning the nonce here would strand the user with an invitation they can never
    // accept, so the record must survive for the retry
    // Named by type only: the failure's text can quote a DID
    #expect(result == .failed(message: "Failed to accept the invitation: TestFailure"))
    #expect(!harness.naviaRemoved())
    // and the conversation is written before the send, so nothing went out without it
    #expect(harness.confirmedSends.isEmpty)
  }

  @Test("should propagate cancellation from conversation creation and keep the nonce")
  func propagatesCancellationFromCreation() async throws {
    // Given the caller is cancelled while the conversation is being written
    harness.store[Fixture.nonce] = Fixture.storedRecord()
    harness.messageRepository.stub { $0.createConversation = { _ in throw CancellationError() } }

    // When
    let repository = harness.repository()
    let ended = await outcome { try await repository.acceptInvitation(Fixture.acceptRequest()) }

    // Then a cancellation is not a failure to report: it propagates, and the nonce survives so
    // the invitation can still be accepted. Swift's CancellationError has no message to compare.
    #expect(ended.failureError is CancellationError, "Expected a cancellation, was \(ended)")
    #expect(!harness.naviaRemoved())
  }

  @Test("should announce the profile display name in the INVITE-ACCEPT")
  func announcesTheProfileName() async throws {
    // Given
    harness.store[Fixture.nonce] = Fixture.storedRecord()

    // When
    _ = try await harness.repository().acceptInvitation(Fixture.acceptRequest())

    // Then the name comes from the stored profile, the same one Settings shows
    let packed = try #require(
      harness.naviaPacks.first {
        $0.sender == Fixture.myDid && $0.recipient == Fixture.contactDid
      })
    let body = try #require(try JSONObject(parsing: packed.plaintext).optJSONObject("body"))
    #expect(body.optString("ime") == "Sara")
    #expect(body.optString("nonce") == Fixture.nonce)
  }

  @Test("should fail before sending anything when there is no user profile")
  func failsWithoutAProfile() async throws {
    // Given onboarding never completed, so there is no name to announce
    harness.store[Fixture.nonce] = Fixture.storedRecord()
    harness.userRepository.stub { $0.getCurrentUser = { nil } }

    // When
    let result = try await harness.repository().acceptInvitation(Fixture.acceptRequest())

    // Then the nonce survives, so the invitation can still be accepted once a profile exists
    #expect(result == .failed(message: "No user profile found"))
    #expect(harness.sentMessages.isEmpty)
    #expect(harness.confirmedSends.isEmpty)
    #expect(harness.createdConversations.isEmpty)
    #expect(!harness.naviaRemoved())
  }

  @Test("should fail when reading the user profile throws")
  func failsWhenTheProfileReadThrows() async throws {
    // Given
    harness.store[Fixture.nonce] = Fixture.storedRecord()
    harness.userRepository.stub { $0.getCurrentUser = { throw TestFailure("prefs unreadable") } }

    // When
    let result = try await harness.repository().acceptInvitation(Fixture.acceptRequest())

    // Then
    #expect(result == .failed(message: "Failed to accept the invitation: TestFailure"))
    #expect(harness.sentMessages.isEmpty)
    #expect(harness.confirmedSends.isEmpty)
    #expect(harness.createdConversations.isEmpty)
  }

  @Test("should store the person we just paired with as a contact")
  func storesTheNewContact() async throws {
    // Given
    harness.store[Fixture.nonce] = Fixture.storedRecord()

    // When
    let result = try await harness.repository().acceptInvitation(Fixture.acceptRequest())

    // Then the contact is filed under the conversation that was just created, so the Contacts tab
    // and the chat point at the same thing
    guard case .success(let conversationId) = result else {
      Issue.record("Expected success but was \(result)")
      return
    }
    #expect(
      harness.contactUpserts == [
        .upsertDirectContact(
          conversationId: conversationId, peerDid: Fixture.contactDid, displayName: "Bojana")
      ])
    #expect(try await harness.db.contacts.getContactById(conversationId)?.did == Fixture.contactDid)
  }

  @Test("should still accept the invitation when the contact cannot be stored")
  func acceptsWhenTheContactCannotBeStored() async throws {
    // Given the INVITE-ACCEPT is already confirmed by the mediator by this point
    harness.store[Fixture.nonce] = Fixture.storedRecord()
    harness.contactRepository.stub {
      $0.upsertDirectContact = { _, _, _ in throw TestFailure("database locked") }
    }

    // When
    let result = try await harness.repository().acceptInvitation(Fixture.acceptRequest())

    // Then a missing contact row is a cosmetic loss; telling the user to retry is not
    guard case .success = result else {
      Issue.record("Expected success but was \(result)")
      return
    }
    #expect(harness.naviaRemoved())
  }

  @Test("should accept a nonce once when two accepts of it run side by side")
  func acceptsANonceOnceSideBySide() async throws {
    // Given the mediator's confirmation of the first accept is held until the second one waits
    // for the accept lock, so the second runs while the first is mid-way. The lookup of a
    // committed accept answers none, as Android's mock does: the second meets only the burned
    // nonce.
    harness.store[Fixture.nonce] = Fixture.storedRecord()
    harness.messageRepository.stub { $0.findConversationByParticipantDid = { _ in nil } }
    let repository = harness.repository()
    harness.socket.stub { stubs in
      stubs.sendRoutedAndConfirm = { _, _ in
        await waitUntil { repository.acceptLockWaiterCount == 1 }
        return .acked
      }
    }

    // When the user's accept and a second one for the same invitation overlap
    async let first = repository.acceptInvitation(Fixture.acceptRequest())
    async let second = repository.acceptInvitation(Fixture.acceptRequest())
    let results = try await [first, second]

    // Then one goes through and the other finds the nonce already burned
    #expect(
      results.count { if case .success = $0 { true } else { false } } == 1,
      "Expected one success in \(results)")
    #expect(
      results.contains(.rejected(reason: .unknownNonce)),
      "Expected one unknownNonce rejection in \(results)")
    // and exactly one INVITE-ACCEPT is packed and sent, and one conversation created
    #expect(harness.naviaPacks.count == 1)
    #expect(harness.confirmedSends.count == 1)
    #expect(harness.createdConversations.count == 1)
  }
}
