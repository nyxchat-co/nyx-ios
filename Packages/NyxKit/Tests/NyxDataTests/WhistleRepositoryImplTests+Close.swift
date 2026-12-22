import Foundation
import GRDB
import NyxDomain
import NyxNavia
import NyxNetwork
import NyxProtocol
import NyxTestSupport
import Testing
import os

@testable import NyxData
@testable import NyxFoundation
@testable import NyxPersistence

/// The tests of `WhistleRepositoryImplTests` on close: the DID the user read is the DID we encrypt for, a thread DID must not already be spoken for, only a per-thread DID can close a thread, and sweeping and listing receive DIDs.
extension WhistleRepositoryImplTests {
  // MARK: Close

  @Test("should close the conversation when the organisation closes the thread")
  func closesOnOrganisationClose() async throws {
    // Given an active whistle whose organisation participant is the thread DID
    try await givenActiveThread()

    // When
    _ = try await repository.handleWhistleClose(
      messageJson: WhistleRepositoryImplFixture.closeJson(
        note: WhistleRepositoryImplFixture.closeNote))

    // Then history stays readable; only sending is disabled
    #expect(try await conversation(WhistleRepositoryImplFixture.conversationId).status == .closed)
    // ...and the whistle DID gets its closing advertise (docs/protocols/push.md, "Advertise
    // attributes and hints")
    #expect(wire.retired == [WhistleRepositoryImplFixture.whistleDid])
    let stored = try await storedMessages()
    #expect(stored.count == 1)
    // The wire id is the message's identity; its local id is the device's own
    #expect(stored.first?.wireId == WhistleRepositoryImplFixture.closeId)
    #expect(stored.first?.wireSenderId == WhistleRepositoryImplFixture.threadDid)
    #expect(stored.first?.content == WhistleRepositoryImplFixture.closeNote)
    #expect(stored.first?.senderId == WhistleRepositoryImplFixture.threadDid)
  }

  @Test("should stamp the close note with the time the mediator took the close")
  func stampsCloseNoteWithMediatorTime() async throws {
    // Given an active thread and a close the mediator took an hour ago
    try await givenActiveThread()
    let sentAt = WhistleRepositoryImplFixture.now - 60 * 60 * 1_000

    // When
    _ = try await repository.handleWhistleClose(
      messageJson: Self.withReceivedAt(
        WhistleRepositoryImplFixture.closeJson(note: WhistleRepositoryImplFixture.closeNote), sentAt
      ))

    // Then
    #expect(try await storedMessages().map(\.timestamp) == [sentAt])
  }

  @Test("should refuse a close from a thread DID that arrived without the ratchet")
  func refusesBareCloseFromThreadDid() async throws {
    // Given an active whistle, and a close from its thread DID the transport marked bare
    let row = try await givenActiveThread()

    // When
    let result = try await repository.handleWhistleClose(
      messageJson: Self.withChannel(
        WhistleRepositoryImplFixture.closeJson(note: WhistleRepositoryImplFixture.closeNote),
        InboundChannel.bare))

    // Then only the opener DID may close bare: the thread stays open and no note is stored
    #expect(result == .unchanged)
    try await expectUntouched(row)
    #expect(try await storedMessages().isEmpty)
    #expect(wire.retired.isEmpty)
  }

  @Test("should take a close from a thread DID that arrived inside the ratchet")
  func takesRatchetCloseFromThreadDid() async throws {
    // Given
    try await givenActiveThread()

    // When
    let result = try await repository.handleWhistleClose(
      messageJson: Self.withChannel(
        WhistleRepositoryImplFixture.closeJson(note: WhistleRepositoryImplFixture.closeNote),
        InboundChannel.ratchet))

    // Then
    #expect(result == .applied(isMuted: false, isHidden: false))
    #expect(try await conversation(WhistleRepositoryImplFixture.conversationId).status == .closed)
    #expect(try await storedMessages().map(\.content) == [WhistleRepositoryImplFixture.closeNote])
  }

  @Test("should close without a system line when the organisation sent no note")
  func closesWithoutNote() async throws {
    // Given
    try await givenActiveThread()

    // When
    _ = try await repository.handleWhistleClose(
      messageJson: WhistleRepositoryImplFixture.closeJson(note: nil))

    // Then
    #expect(try await conversation(WhistleRepositoryImplFixture.conversationId).status == .closed)
    #expect(try await storedMessages().isEmpty)
  }

  @Test("should ignore a close for a thread it does not know")
  func ignoresUnknownThreadClose() async throws {
    // Given no whistle at all

    // When
    let result = try await repository.handleWhistleClose(
      messageJson: WhistleRepositoryImplFixture.closeJson())

    // Then
    #expect(result == .unchanged)
    #expect(wire.retired.isEmpty)
  }

  @Test("should ignore a close for a thread that is already closed")
  func ignoresClosedThreadClose() async throws {
    // Given
    let row = try await givenActiveThread(status: .closed)

    // When
    _ = try await repository.handleWhistleClose(
      messageJson: WhistleRepositoryImplFixture.closeJson(
        note: WhistleRepositoryImplFixture.closeNote))

    // Then
    try await expectUntouched(row)
    #expect(try await storedMessages().isEmpty)
  }

  @Test("should report a close that ended the thread")
  func reportsAppliedClose() async throws {
    // Given
    try await givenActiveThread()

    // Then
    #expect(
      try await repository.handleWhistleClose(
        messageJson: WhistleRepositoryImplFixture.closeJson(
          note: WhistleRepositoryImplFixture.closeNote))
        == .applied(isMuted: false, isHidden: false))
  }

  @Test("should report that the thread a close ended is muted")
  func reportsMutedClose() async throws {
    // Given the source muted the active thread
    try await givenActiveThread(isMuted: true)

    // When
    let result = try await repository.handleWhistleClose(
      messageJson: WhistleRepositoryImplFixture.closeJson(
        note: WhistleRepositoryImplFixture.closeNote))

    // Then closed all the same, and the inbound handler keeps it silent
    #expect(result == .applied(isMuted: true, isHidden: false))
    #expect(try await conversation(WhistleRepositoryImplFixture.conversationId).status == .closed)
  }

  @Test("should report a close for an unknown or closed thread as without effect")
  func reportsUnchangedClose() async throws {
    // Given
    try await givenActiveThread(status: .closed)

    // Then
    #expect(
      try await repository.handleWhistleClose(
        messageJson: WhistleRepositoryImplFixture.closeJson(
          note: WhistleRepositoryImplFixture.closeNote))
        == .unchanged)
    #expect(try await repository.handleWhistleClose(messageJson: "{not json") == .unchanged)
  }

  @Test("should ignore a close whose id falls outside section 2")
  func ignoresCloseOutOfRangeId() async throws {
    // Given an active thread, and closes that reach the handler past the dispatch gate with ids
    // the gateway never sends (`docs/protocols/whistles.md`, "Transport: one socket over Tor per
    // whistle")
    let row = try await givenActiveThread()

    // When
    for id in WhistleRepositoryImplFixture.outOfRangeIds {
      _ = try await repository.handleWhistleClose(
        messageJson: WhistleRepositoryImplFixture.closeJson(
          note: WhistleRepositoryImplFixture.closeNote, id: id))
    }

    // Then each counts as a close with no id: the thread stays open and no note is stored
    try await expectUntouched(row)
    #expect(try await storedMessages().isEmpty)
  }

  @Test("should store the close note under an id of 128 printable ASCII characters")
  func storesCloseNoteUnderLongestId() async throws {
    // Given the longest id section 2 allows
    try await givenActiveThread()
    let longest = String(repeating: "~", count: 128)

    // When
    _ = try await repository.handleWhistleClose(
      messageJson: WhistleRepositoryImplFixture.closeJson(
        note: WhistleRepositoryImplFixture.closeNote, id: longest))

    // Then
    #expect(try await conversation(WhistleRepositoryImplFixture.conversationId).status == .closed)
    #expect(try await storedMessages().map(\.wireId) == [longest])
  }

  @Test("should send a close and mark the conversation closed")
  func sendsClose() async throws {
    // Given
    try await givenActiveThread()

    // When
    let result = await repository.closeWhistle(
      conversationId: WhistleRepositoryImplFixture.conversationId, reason: .sourceLeft)

    // Then
    #expect(result.successValue != nil)
    #expect(!wire.sent.isEmpty)
    #expect(try await conversation(WhistleRepositoryImplFixture.conversationId).status == .closed)
    #expect(wire.retired == [WhistleRepositoryImplFixture.whistleDid])

    let envelope = try JSONObject(parsing: try capturedPackedEnvelope())
    #expect(envelope.optString("type") == "https://didcomm.org/navia-whistle/1.0/close")
    #expect(envelope.optString("from") == WhistleRepositoryImplFixture.whistleDid)
    #expect(envelope.optJSONArray("to")?.optString(0) == WhistleRepositoryImplFixture.threadDid)
    #expect(envelope.optJSONObject("body")?.optString("reason") == "source_left")
  }

  @Test("should omit thread id and note from a source-side close")
  func omitsThreadIdAndNote() async throws {
    // Given
    try await givenActiveThread()

    // When
    _ = await repository.closeWhistle(
      conversationId: WhistleRepositoryImplFixture.conversationId, reason: .sourceLeft)

    // Then the source never stores a thread id and has no note to send
    let body = try JSONObject(parsing: try capturedPackedEnvelope()).optJSONObject("body")
    #expect(body?.keys == ["reason"])
  }

  @Test("should leave the whistle active when the close cannot be sent")
  func leavesActiveWhenCloseFails() async throws {
    // Given
    let row = try await givenActiveThread()
    wire.answer = .failed(reason: "socket dropped")

    // When
    let result = await repository.closeWhistle(
      conversationId: WhistleRepositoryImplFixture.conversationId, reason: .sourceLeft)

    // Then telling the user it is closed when the organisation was never informed would be a lie,
    // and would disable the only control that could retry
    #expect(result.appError?.kind == .networkError)
    try await expectUntouched(row)
    #expect(wire.retired.isEmpty)
  }

  @Test("should treat closing an already closed whistle as a no-op")
  func closingClosedIsNoOp() async throws {
    // Given
    try await givenActiveThread(status: .closed)

    // When
    let result = await repository.closeWhistle(
      conversationId: WhistleRepositoryImplFixture.conversationId, reason: .sourceLeft)

    // Then
    #expect(result.successValue != nil)
    #expect(wire.sent.isEmpty)
  }

  @Test("should refuse to close a conversation that is not a whistle")
  func refusesClosingNonWhistle() async throws {
    // Given
    try await storage.conversations.insertConversation(
      WhistleRepositoryImplFixture.pendingEntity(status: .active, type: .direct))

    // When
    let result = await repository.closeWhistle(
      conversationId: WhistleRepositoryImplFixture.conversationId, reason: .sourceLeft)

    // Then
    #expect(result.appError?.kind == .validationError)
    #expect(wire.sent.isEmpty)
  }

  @Test("should wake the link and send the close on it once it is up")
  func sendsCloseOnTheLink() async throws {
    // Given an accepted whistle whose link is up
    try await givenActiveThread()

    // When
    let result = await repository.closeWhistle(
      conversationId: WhistleRepositoryImplFixture.conversationId, reason: .sourceLeft)

    // Then the close went from the whistle DID to the thread DID on the whistle's own link, and
    // the link is retired
    #expect(result.successValue != nil)
    #expect(wire.sent.map(\.whistleDid) == [WhistleRepositoryImplFixture.whistleDid])
    #expect(wire.sent.map(\.to) == [WhistleRepositoryImplFixture.threadDid])
    #expect(wire.calls.contains(.wake(WhistleRepositoryImplFixture.whistleDid)))
    #expect(try await conversation(WhistleRepositoryImplFixture.conversationId).status == .closed)
  }

  @Test("should leave the whistle active when its link does not come up before the close")
  func leavesActiveWhenLinkDoesNotComeUp() async throws {
    // Given a link that is still down when the bounded wait runs out
    let row = try await givenActiveThread()
    wire.carry(WhistleRepositoryImplFixture.whistleDid, up: false)

    // When
    let result = await repository.closeWhistle(
      conversationId: WhistleRepositoryImplFixture.conversationId, reason: .sourceLeft)

    // Then the same outcome as a failed send: an error to retry from and an ACTIVE whistle
    #expect(result.appError?.kind == .networkError)
    #expect(wire.sent.isEmpty)
    try await expectUntouched(row)
  }

  // MARK: H4: the DID the user read is the DID we encrypt for

  @Test("should refuse to open when the entry changed its DID since the user read it")
  func refusesSwappedDid() async throws {
    // Given a fresh fetch that verifies but carries a different opener DID than the entry the user
    // actually saw and decided to trust
    var swapped = WhistleRepositoryImplFixture.organization()
    swapped.did = "did:peer:2.Ez6LSswapped"
    answerOrganization(.success(swapped))

    // When
    let result = await open()

    // Then the first message, the one most likely to name names, is never encrypted for a
    // recipient the user did not choose, and nothing at all is created
    #expect(result.appError?.kind == .directoryEntryChanged)
    #expect(navia.calls.isEmpty)
    #expect(wire.retired.isEmpty)
    #expect(wire.sent.isEmpty)
    #expect(try capturedConversations().isEmpty)
  }

  @Test("should check the DID before the active flag")
  func checksDidBeforeActive() async throws {
    // Given an entry that both swapped its DID and went inactive
    var swapped = WhistleRepositoryImplFixture.organization(active: false)
    swapped.did = "did:peer:2.Ez6LSswapped"
    answerOrganization(.success(swapped))

    // When
    let result = await open()

    // Then the substituted DID is the more serious of the two and is what the user is told
    #expect(result.appError?.kind == .directoryEntryChanged)
  }

  @Test("should open when the fresh entry still carries the DID the user read")
  func opensWithSameDid() async throws {
    // When
    let result = await open()

    // Then
    #expect(result.successValue != nil)
    #expect(
      try JSONObject(parsing: try capturedPackedEnvelope()).optJSONArray("to")?.optString(0)
        == WhistleRepositoryImplFixture.openerDid)
  }

  // MARK: a thread DID must not already be spoken for

  @Test("should drop an accept whose thread DID is already a direct contact")
  func dropsDirectContactDid() async throws {
    // Given a pending whistle, and an accept arriving from a DID that already identifies a contact
    // on this device
    let row = try await givenPending()
    try await storage.conversations.insertConversation(WhistleRepositoryImplFixture.directRow())

    // When
    _ = try await repository.handleWhistleAccept(
      messageJson: WhistleRepositoryImplFixture.acceptJson())

    // Then rebinding would have diverted that contact's messages into the whistle, because
    // inbound routing is by sender DID alone
    try await expectUntouched(row)
    #expect(try await storedMessages().isEmpty)
  }

  @Test("should drop an accept whose thread DID is already a known group member")
  func dropsGroupMemberDid() async throws {
    // Given a DID that is in the member table but not yet on any conversation's participants
    let row = try await givenPending()
    _ = try await storage.groupMembers.insertMember(
      GroupMemberRecord(
        groupId: "group-1", groupDid: WhistleRepositoryImplFixture.threadDid, displayName: "Ana",
        addedAt: 0))

    // When
    _ = try await repository.handleWhistleAccept(
      messageJson: WhistleRepositoryImplFixture.acceptJson())

    // Then
    try await expectUntouched(row)
  }

  @Test("should accept when the thread DID collides only with the whistle being accepted")
  func acceptsOwnRowCollision() async throws {
    // Given the whistle's own row coming back as a candidate, which it legitimately does: here it
    // already names the thread DID, as a rebind that landed without its activation leaves it
    try await givenPending()
    try await storage.conversations.insertConversation(
      WhistleRepositoryImplFixture.pendingEntity(peerDid: WhistleRepositoryImplFixture.threadDid))

    // When
    _ = try await repository.handleWhistleAccept(
      messageJson: WhistleRepositoryImplFixture.acceptJson())

    // Then its own row is not a collision with itself
    #expect(try await conversation(WhistleRepositoryImplFixture.conversationId).status == .active)
  }

  // MARK: H3: only a per-thread DID can close a thread

  @Test("should close nothing when a close arrives from the shared opener DID")
  func closesNothingFromOpenerDid() async throws {
    // Given two whistles to the same organisation, both still PENDING and therefore both carrying
    // that organisation's public opener DID as their participant. The routing query leaves PENDING
    // whistles out, which is what makes this safe.
    let first = WhistleRepositoryImplFixture.pendingEntity(
      conversationId: WhistleRepositoryImplFixture.conversationId,
      whistleDid: WhistleRepositoryImplFixture.whistleDid)
    let second = WhistleRepositoryImplFixture.pendingEntity(
      conversationId: WhistleRepositoryImplFixture.secondConversationId,
      whistleDid: WhistleRepositoryImplFixture.secondWhistleDid)
    try await storage.insert(first, second)

    // When a close from the opener DID, with a well-formed body, names a whistle that is neither
    // of them
    _ = try await repository.handleWhistleClose(
      messageJson: WhistleRepositoryImplFixture.openerCloseJson(
        to: "did:peer:2.Ez6LSstranger", note: "Closing your report."))

    // Then neither whistle is closed: a DID anyone can look up must not be able to shut a
    // conversation, and with two pending it could not even name which one
    try await expectUntouched(first)
    try await expectUntouched(second)
    #expect(try await storedMessages().isEmpty)
  }

  @Test("should close nothing when a close names a whistle that is still pending")
  func closesNothingForPending() async throws {
    // Given a close whose sender resolves only to a PENDING whistle
    let row = WhistleRepositoryImplFixture.pendingEntity(
      peerDid: WhistleRepositoryImplFixture.threadDid, status: .pending)
    try await storage.conversations.insertConversation(row)

    // When
    _ = try await repository.handleWhistleClose(
      messageJson: WhistleRepositoryImplFixture.closeJson())

    // Then
    try await expectUntouched(row)
  }

  @Test("should ignore a close from a DID that belongs to a direct conversation")
  func ignoresCloseFromDirectDid() async throws {
    // Given a contact's pairwise DID, which the routing query does match
    let directRow = WhistleRepositoryImplFixture.directRow()
    try await storage.conversations.insertConversation(directRow)

    // When
    _ = try await repository.handleWhistleClose(
      messageJson: WhistleRepositoryImplFixture.closeJson())

    // Then a contact cannot close a chat by sending a whistle message into it
    try await expectUntouched(directRow)
  }

  // MARK: sweeping and listing receive DIDs

  @Test("should sweep expired pending whistles when an accept arrives")
  func sweepsOnAccept() async throws {
    // Given an index holding one record older than the seven-day TTL
    givenPendingIndex((WhistleRepositoryImplFixture.expiredNonce, 0))

    // When
    _ = try await repository.handleWhistleAccept(
      messageJson: WhistleRepositoryImplFixture.acceptJson(nonce: "unknown-nonce"))

    // Then the sweep does not wait for the user to open another whistle: each record holds a
    // pairwise DID, and a source may open exactly one whistle ever
    #expect(
      navia.calls.contains(
        .removeSecureData(
          category: "pending_whistles", key: WhistleRepositoryImplFixture.expiredNonce)))
  }

  @Test("should sweep expired pending whistles when a close arrives")
  func sweepsOnClose() async throws {
    // Given
    givenPendingIndex((WhistleRepositoryImplFixture.expiredNonce, 0))

    // When
    _ = try await repository.handleWhistleClose(
      messageJson: WhistleRepositoryImplFixture.closeJson())

    // Then
    #expect(
      navia.calls.contains(
        .removeSecureData(
          category: "pending_whistles", key: WhistleRepositoryImplFixture.expiredNonce)))
  }

  @Test("should list the DID of every whistle that is not closed")
  func listsNotClosed() async throws {
    // Given one active and one closed whistle
    try await storage.insert(
      WhistleRepositoryImplFixture.pendingEntity(
        whistleDid: WhistleRepositoryImplFixture.whistleDid, status: .active),
      WhistleRepositoryImplFixture.pendingEntity(
        conversationId: WhistleRepositoryImplFixture.secondConversationId,
        whistleDid: WhistleRepositoryImplFixture.secondWhistleDid,
        status: .closed))

    // When
    let dids = try await repository.linkedWhistles().map(\.whistleDid)

    // Then only the live one needs a route back; nothing more will ever arrive on the closed one.
    // Listing advertises nothing: the re-advertise use case owns that.
    #expect(dids == [WhistleRepositoryImplFixture.whistleDid])
    #expect(wire.retired.isEmpty)
  }

  @Test("should list the DID of a whistle that is still waiting for its accept")
  func listsPending() async throws {
    // Given a pending record
    givenPendingIndex((WhistleRepositoryImplFixture.nonce, clock.currentTimeMillis))
    try await givenPending()

    // When
    let dids = try await repository.linkedWhistles().map(\.whistleDid)

    // Then this is the window where losing the route costs the most: the accept would be dropped
    // by the mediator and the whistle would stay PENDING forever
    #expect(dids == [WhistleRepositoryImplFixture.whistleDid])
    #expect(wire.retired.isEmpty)
  }

  @Test("should list each DID once when a whistle appears in both sources")
  func listsOnce() async throws {
    // Given a whistle that has a conversation row and a pending record that has not been burned
    // yet
    givenPendingIndex((WhistleRepositoryImplFixture.nonce, clock.currentTimeMillis))
    try await givenPending()

    // When
    let dids = try await repository.linkedWhistles().map(\.whistleDid)

    // Then
    #expect(dids == [WhistleRepositoryImplFixture.whistleDid])
  }

  @Test("should list pending whistle DIDs before active ones")
  func listsPendingFirst() async throws {
    // Given a pending record for one whistle and an active conversation for another
    givenPendingIndex((WhistleRepositoryImplFixture.nonce, clock.currentTimeMillis))
    try await givenPending(
      whistleDid: WhistleRepositoryImplFixture.secondWhistleDid,
      conversationId: WhistleRepositoryImplFixture.secondConversationId)
    try await storage.conversations.insertConversation(
      WhistleRepositoryImplFixture.pendingEntity(
        whistleDid: WhistleRepositoryImplFixture.whistleDid, status: .active))

    // When
    let dids = try await repository.linkedWhistles().map(\.whistleDid)

    // Then the pending one comes first: its accept is the delivery that cannot be retried
    #expect(
      dids == [
        WhistleRepositoryImplFixture.secondWhistleDid, WhistleRepositoryImplFixture.whistleDid,
      ])
  }

  @Test("should sweep expired pending whistles before listing DIDs")
  func sweepsBeforeListing() async throws {
    // Given an index holding one live and one expired record
    givenPendingIndex(
      (WhistleRepositoryImplFixture.nonce, clock.currentTimeMillis),
      (WhistleRepositoryImplFixture.expiredNonce, 0))
    try await givenPending()

    // When
    let dids = try await repository.linkedWhistles().map(\.whistleDid)

    // Then the expired record is gone and only the live whistle is listed
    #expect(
      navia.calls.contains(
        .removeSecureData(
          category: "pending_whistles", key: WhistleRepositoryImplFixture.expiredNonce)))
    #expect(
      !navia.calls.contains(
        .removeSecureData(category: "pending_whistles", key: WhistleRepositoryImplFixture.nonce)))
    #expect(dids == [WhistleRepositoryImplFixture.whistleDid])
  }

  @Test("should list no DIDs when there are no whistles")
  func listsNone() async throws {
    // When
    let dids = try await repository.linkedWhistles().map(\.whistleDid)

    // Then
    #expect(dids.isEmpty)
    #expect(wire.retired.isEmpty)
  }
}
