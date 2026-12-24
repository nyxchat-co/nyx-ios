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

/// `InviteRepositoryImpl`: the port of nyx-android's `InviteRepositoryImplTest`, case by case, and
/// iOS's own cases: a cancellation `NaviaRepositoryImpl` answers as an error caused by it, where
/// Android's throws it, and the server DID's Keychain failures.
///
/// Two contracts are pinned here:
///  1. AUTH is not fire-and-forget. The scanner registers a fresh pairwise DID and must wait for
///     the mediator's ACK before the INVITE goes out, otherwise the INVITE can reach the mediator
///     before the reply path exists.
///  2. `to` is serialized as a JSON array. A list written as a string makes navia-server fail the
///     whole unpack with "Message is not a valid JWE, JWS or JWM": it never sees a valid AUTH.
///
/// The pairwise DIDs of unexpired offers are also pinned, since the reconnect re-advertise reads
/// them: expiry is checked on the index and on the record, and the listing writes nothing.
///
/// Where Android mocks the message and contact repositories, `InviteHarness` records the calls and
/// passes them on to the real repositories over a real database, so the conversation rows the
/// assertions read are real ones. Android's `System.currentTimeMillis()` is the harness's wall
/// clock; its `runCurrent()` and `advanceTimeBy` are waits on observable state and `VirtualTime`.
@Suite(.timeLimit(.minutes(1)))
struct InviteRepositoryImplTests {
  typealias Fixture = InviteFixture

  let harness: InviteHarness

  init() throws {
    harness = try InviteHarness()
  }

  var now: Int64 { Fixture.now }

  // MARK: - The scanner's advertise

  @Test("should succeed when the advertise of the scanner's DID is answered")
  func succeedsWhenTheAdvertiseIsAnswered() async throws {
    // When
    let result = await harness.repository().sendAuthMessage(
      myDid: Fixture.myDid, contactDid: Fixture.contactDid)

    // Then
    #expect(result.succeeded, "Expected success but was \(result)")
  }

  @Test("should fail rather than proceed when the advertise of the scanner's DID is not answered")
  func failsWhenTheAdvertiseIsNotAnswered() async throws {
    // Given
    harness.advertiser.answer(.error(.networkError(message: "Timeout waiting for server ACK")))

    // When
    let result = await harness.repository().sendAuthMessage(
      myDid: Fixture.myDid, contactDid: Fixture.contactDid)

    // Then the INVITE cannot go out before the reply path exists
    #expect(!result.succeeded)
    #expect(result.failureMessage == "Timeout waiting for server ACK")
  }

  @Test("should wait the AUTH ACK timeout when the scanner advertises its pairwise DID")
  func waitsTheAuthAckTimeoutForTheScanner() async throws {
    // When
    _ = await harness.repository().sendAuthMessage(
      myDid: Fixture.myDid, contactDid: Fixture.contactDid)

    // Then the 30 s AUTH wait, shared with every other advertise
    #expect(harness.advertiser.advertises.map(\.did) == [Fixture.myDid])
    #expect(harness.advertiser.advertises.first?.timeout == AppConstants.Mediator.authAckTimeout)
    #expect(AppConstants.Mediator.authAckTimeout.wholeMilliseconds == 30_000)
  }

  @Test("should wait the AUTH ACK timeout when generating an invite link")
  func waitsTheAuthAckTimeoutForAnInvite() async throws {
    // When
    let generated = await harness.repository().generateInviteLink(contactName: "Sara")

    // Then
    #expect(generated.value != nil, "Expected success but was \(generated)")
    #expect(harness.advertiser.advertises.map(\.did) == [Fixture.myDid])
    #expect(harness.advertiser.advertises.first?.timeout == AppConstants.Mediator.authAckTimeout)
  }

  @Test("should mint the pairwise DID with the configured mediator origin as its service endpoint")
  func mintsThePairwiseDidWithTheMediatorOrigin() async throws {
    // When
    let generated = await harness.repository().generateInviteLink(contactName: "Sara")

    // Then the origin comes from the build's mediator URL, routed through the fixed mediator DID
    #expect(generated.value != nil, "Expected success but was \(generated)")
    #expect(
      harness.didGenerations.contains(
        .generateDID(
          serviceEndpoint: "https://mediator.example.org",
          routingKeys: [MessageHarness.mediatorDid])))
  }

  @Test("should mint no pairwise DID and send nothing when the mediator origin is not configured")
  func mintsNoPairwiseDidWithoutAnOrigin() async throws {
    // When
    let generated = await harness.repository(mediatorOrigin: MediatorOriginConfig(origin: nil))
      .generateInviteLink(contactName: "Sara")

    // Then
    guard case .error = generated else {
      Issue.record("Expected an error but was \(generated)")
      return
    }
    // Only the server DID is minted, with no routing key; no pairwise DID is
    #expect(
      harness.didGenerations == [
        .generateDID(serviceEndpoint: MediatorPlaintext.typeAuth, routingKeys: [])
      ])
    #expect(harness.advertiser.advertises.isEmpty)
  }

  // MARK: - JSON array `to`

  @Test("should serialize the INVITE recipient as a JSON array")
  func serializesTheInviteRecipientAsAnArray() async throws {
    // When
    _ = await harness.repository().sendInviteMessage(
      myDid: Fixture.myDid, contactDid: Fixture.contactDid, nonce: Fixture.nonce,
      contactName: "Sara", keys: FakeNaviaRepository.testBundle.inviteKeys())

    // Then
    let packed = try #require(harness.naviaPacks.first)
    let message = try JSONObject(parsing: packed.plaintext)
    let to = try #require(message.optJSONArray("to"), "`to` must be a JSON array")
    #expect(to.optString(0) == Fixture.contactDid)
    #expect(message.optJSONObject("body")?.optString("nonce") == Fixture.nonce)
  }

  @Test("should not report Connection lost when the invite frame is refused as too large")
  func reportsTheRefusalOfATooLargeFrame() async throws {
    // Given a connected socket that refuses the frame for its size; the connection stays up
    let refused = FrameTooLargeError(frameBytes: 786_433, limitBytes: 786_432)
    harness.socket.stub { $0.sendRouted = { _ in throw refused } }

    // When
    let result = await harness.repository().sendInviteMessage(
      myDid: Fixture.myDid, contactDid: Fixture.contactDid, nonce: Fixture.nonce,
      contactName: "Sara", keys: FakeNaviaRepository.testBundle.inviteKeys())

    // Then the failure is the refusal itself, not the lost connection a send on a closed socket
    // is reported as
    #expect(!result.succeeded)
    #expect(result.failureError as? FrameTooLargeError == refused)
  }

  @Test("should hand an INVITE written but not confirmed to its caller as SendUnconfirmedError")
  func handsAnUnconfirmedInviteOn() async throws {
    // Given a connected socket whose answer to the written frame never comes
    harness.socket.stub {
      $0.sendRouted = { _ in
        throw SendUnconfirmedError(reason: "The mediator did not answer in time")
      }
    }

    // When
    let result = await harness.repository().sendInviteMessage(
      myDid: Fixture.myDid, contactDid: Fixture.contactDid, nonce: Fixture.nonce,
      contactName: "Sara", keys: FakeNaviaRepository.testBundle.inviteKeys())

    // Then the caller can tell it from a frame that never left
    #expect(result.failureError is SendUnconfirmedError)
  }

  @Test("should hand the mediator's refusal of an INVITE to its caller as it came")
  func handsARefusedInviteOn() async throws {
    let nacked = MediatorNackedError(code: .forbidden, retryAfterSeconds: nil)
    harness.socket.stub { $0.sendRouted = { _ in throw nacked } }

    let result = await harness.repository().sendInviteMessage(
      myDid: Fixture.myDid, contactDid: Fixture.contactDid, nonce: Fixture.nonce,
      contactName: "Sara", keys: FakeNaviaRepository.testBundle.inviteKeys())

    #expect(result.failureError as? MediatorNackedError == nacked)
  }

  // MARK: - Advertise attributes

  @Test("should advertise a new invite's DID as class connection")
  func advertisesANewInviteAsConnection() async throws {
    let advertiser = FakeMediatorAdvertising()

    _ = await harness.repository(advertiser: advertiser).generateInviteLink(contactName: "Sara")

    #expect(
      advertiser.advertises.contains(
        FakeMediatorAdvertising.Advertise(
          did: Fixture.myDid, request: .opening(.connection),
          timeout: AppConstants.Mediator.authAckTimeout)))
  }

  @Test("should advertise the scanner's PENDING DIRECT DID as class connection")
  func advertisesTheScannersDidAsConnection() async throws {
    let advertiser = FakeMediatorAdvertising()

    _ = await harness.repository(advertiser: advertiser).sendAuthMessage(
      myDid: Fixture.myDid, contactDid: Fixture.contactDid)

    #expect(
      advertiser.advertises == [
        FakeMediatorAdvertising.Advertise(
          did: Fixture.myDid, request: .opening(.connection),
          timeout: AppConstants.Mediator.authAckTimeout)
      ])
  }

  @Test("should send the INVITE as one frame, with nothing ahead of it")
  func sendsTheInviteAlone() async throws {
    _ = await harness.repository().sendInviteMessage(
      myDid: Fixture.myDid, contactDid: Fixture.contactDid, nonce: Fixture.nonce,
      contactName: "Sara", keys: FakeNaviaRepository.testBundle.inviteKeys())

    #expect(harness.sentMessages == ["packed-jwe"])
  }

  @Test("should report an unconfirmed INVITE when the mediator does not ACK it")
  func reportsAnUnconfirmedInvite() async throws {
    harness.socket.stub { $0.sendRouted = { _ in throw SendUnconfirmedError(reason: "no ack") } }

    let result = await harness.repository().sendInviteMessage(
      myDid: Fixture.myDid, contactDid: Fixture.contactDid, nonce: Fixture.nonce,
      contactName: "Sara", keys: FakeNaviaRepository.testBundle.inviteKeys())

    #expect(result.failureError is SendUnconfirmedError)
  }

  @Test("should report a lost connection when the INVITE was never written")
  func reportsALostConnectionForAnInviteNeverWritten() async throws {
    harness.socket.stub { $0.sendRouted = { _ in throw WebSocketSendError.notConnected } }

    let result = await harness.repository().sendInviteMessage(
      myDid: Fixture.myDid, contactDid: Fixture.contactDid, nonce: Fixture.nonce,
      contactName: "Sara", keys: FakeNaviaRepository.testBundle.inviteKeys())

    #expect(result.failureMessage == "Connection lost. Please try again.")
  }

  @Test("should send the INVITE-ACCEPT as one confirmed send, with nothing ahead of it")
  func sendsTheInviteAcceptAlone() async throws {
    harness.store[Fixture.nonce] = Fixture.storedRecord()

    let result = try await harness.repository().acceptInvitation(Fixture.acceptRequest())

    guard case .success = result else {
      Issue.record("Expected success but was \(result)")
      return
    }
    #expect(harness.confirmedSends == ["packed-jwe"])
    #expect(harness.sentMessages.isEmpty)
  }

  @Test("should re-advertise the DID of every offer the sweep removes")
  func readvertisesEveryOfferTheSweepRemoves() async throws {
    // Given an expired offer nobody accepted, with its own DID
    let generatedAt = now - Fixture.pendingTtlMs - 60_000
    harness.store[Fixture.nonce] = Fixture.storedRecord(
      pairwiseDid: Fixture.secondPairwiseDid, createdAt: generatedAt)
    harness.store.index((Fixture.nonce, generatedAt))
    let advertiser = FakeMediatorAdvertising()

    // When the next invite sweeps it
    _ = await harness.repository(advertiser: advertiser).generateInviteLink(contactName: "Sara")

    // Then its DID is advertised as it now stands: with nothing receiving on it, the closing
    // advertise
    #expect(!harness.store.contains(Fixture.nonce))
    #expect(advertiser.advertisedLater.contains(Fixture.secondPairwiseDid))
  }

  @Test("should close the mailbox of an expired offer, and only a mailbox")
  func closesTheMailboxOfAnExpiredOffer() async throws {
    let generatedAt = now - Fixture.pendingTtlMs - 60_000
    harness.store[Fixture.nonce] = Fixture.storedRecord(
      pairwiseDid: Fixture.secondPairwiseDid, createdAt: generatedAt)
    harness.store.index((Fixture.nonce, generatedAt))
    let closer = FakeMailboxCloser()
    closer.open(Fixture.secondPairwiseDid)

    try await harness.repository(mailboxCloser: closer).sweepExpiredInvites()

    for _ in 0..<200 where closer.closed.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
    #expect(closer.closed.map { $0.ourDid } == [Fixture.secondPairwiseDid])
    #expect(closer.closed.first?.peerDids == [])
  }

  @Test("should close the DID of every expired offer when a connection's pass sweeps")
  func closesEveryExpiredOfferOnAConnectionsPass() async throws {
    // Given an expired offer nobody accepted, next to one still pending, and no invite to come
    let generatedAt = now - Fixture.pendingTtlMs - 60_000
    harness.store[Fixture.nonce] = Fixture.storedRecord(
      pairwiseDid: Fixture.secondPairwiseDid, createdAt: generatedAt)
    harness.store[Fixture.secondNonce] = Fixture.storedRecord(
      createdAt: now, nonce: Fixture.secondNonce)
    harness.store.index((Fixture.nonce, generatedAt), (Fixture.secondNonce, now))
    let advertiser = FakeMediatorAdvertising()

    // When the re-advertise pass of a connection sweeps
    try await harness.repository(advertiser: advertiser).sweepExpiredInvites()

    // Then the expired offer goes and its DID gets the closing advertise; the live one stays
    #expect(!harness.store.contains(Fixture.nonce))
    #expect(harness.store.indexedNonces == [Fixture.secondNonce])
    #expect(advertiser.advertisedLater.contains(Fixture.secondPairwiseDid))
    #expect(!advertiser.advertisedLater.contains(Fixture.myDid))
  }

  @Test("should drop an invite nobody answered once a later connection brought what waited for it")
  func dropsAnUnansweredInvite() async throws {
    // Given one record of each kind past its time to be answered, and one still in it
    let tooOld = now - AppConstants.Invite.inviteKeyTTL.wholeMilliseconds - 1
    for nonce in ["unanswered", "requested"] {
      harness.store[nonce] = Fixture.storedRecord(createdAt: tooOld, nonce: nonce)
    }
    harness.store["accepted"] = Fixture.recordWithAccept(
      createdAt: tooOld, recordNonce: "accepted")
    harness.store["elsewhere"] = Fixture.storedRecord(
      pairwiseDid: Fixture.secondPairwiseDid, createdAt: tooOld, nonce: "elsewhere")
    var code = try JSONObject(
      parsing: Fixture.storedRecord(
        pairwiseDid: Fixture.secondPairwiseDid, createdAt: tooOld, nonce: "code"))
    code.put("kind", "code")
    code.put("expires_at", now)
    harness.store["code"] = try #require(code.serialized())
    harness.store["open"] = Fixture.storedRecord(createdAt: tooOld + 1, nonce: "open")
    harness.store.index(
      ("unanswered", tooOld), ("requested", tooOld), ("accepted", tooOld), ("elsewhere", tooOld),
      ("code", tooOld), ("open", tooOld + 1))
    let closer = FakeMailboxCloser()
    closer.open(Fixture.myDid)
    let repository = harness.repository(mailboxCloser: closer)
    _ = try await repository.storePendingInvitation(
      ConnectionInvitation(
        inviteId: "requested", senderName: "Bojana", senderDid: Fixture.contactDid,
        receiverDid: Fixture.myDid, message: "", timestamp: now))

    // Then only those that have had their time and hold no accept wait
    #expect(
      try await repository.waitingInviteDids() == [
        Fixture.myDid, Fixture.myDid, Fixture.secondPairwiseDid, Fixture.secondPairwiseDid,
      ])

    // When
    let dropped = try await repository.dropUnansweredInvites(since: now) { $0 == Fixture.myDid }

    // Then
    #expect(dropped == [Fixture.myDid])
    #expect(harness.store.indexedNonces == ["requested", "accepted", "elsewhere", "code", "open"])
    #expect(!harness.store.contains("unanswered"))
    #expect(await waitUntil { closer.closed.map { $0.ourDid } == [Fixture.myDid] })
  }

  // MARK: - The scanner's own row

  /// A DIRECT conversation of `status`, last stamped `age` ago, as a scan of a QR code wrote it.
  private func insertScan(_ id: String, _ status: ConversationStatus, age: Int64) async throws {
    try await harness.db.insert(
      conversationRecord(
        id: id, status: status,
        participants: [
          participant(Fixture.contactDid, "Bojana", isCurrentUser: false),
          participant(Fixture.myDid, "Sara", isCurrentUser: true),
        ],
        timestamp: now - age))
  }

  private func scanIds() async throws -> Set<String> {
    Set(try await harness.conversations().map(\.id))
  }

  @Test("should keep a pending direct row however long it has waited, and sweep the offers")
  func sweepKeepsEveryPendingRow() async throws {
    // Given - a scanner's row and an unconfirmed accept's hidden row, both PENDING for far longer
    // than the invitation's lifetime (an INVITE-ACCEPT may still be queued at the mediator, and
    // the other side's messages are filed in the hidden row), and an expired offer
    let aYear: Int64 = 365 * 24 * 60 * 60 * 1000
    try await insertScan("scan-queued-accept", .pending, age: Fixture.pendingTtlMs + aYear)
    try await insertScan("scan-unconfirmed-accept", .pending, age: aYear)
    let generatedAt = now - Fixture.pendingTtlMs - 60_000
    harness.store[Fixture.nonce] = Fixture.storedRecord(
      pairwiseDid: Fixture.secondPairwiseDid, createdAt: generatedAt)
    harness.store.index((Fixture.nonce, generatedAt))

    // When
    try await harness.repository().sweepExpiredInvites()

    // Then - the rows stay, so a late accept still finds its row, and the offer is swept
    #expect(try await scanIds() == ["scan-queued-accept", "scan-unconfirmed-accept"])
    #expect(!harness.store.contains(Fixture.nonce))
  }

  @Test("should leave an expired offer for a connected sweep when the invite is made offline")
  func leavesAnExpiredOfferWhenOffline() async throws {
    // Given an expired offer nobody accepted, and a socket that is down
    let generatedAt = now - Fixture.pendingTtlMs - 60_000
    harness.socket.connected = false
    harness.store[Fixture.nonce] = Fixture.storedRecord(
      pairwiseDid: Fixture.secondPairwiseDid, createdAt: generatedAt)
    harness.store.index((Fixture.nonce, generatedAt))
    let advertiser = FakeMediatorAdvertising()

    // When the user tries to make an invite
    let generated = await harness.repository(advertiser: advertiser).generateInviteLink(
      contactName: "Sara")

    // Then nothing is swept: the closing advertise could not go out, and a sweep would lose the
    // DID it needs; the next connection's pass sweeps it instead
    #expect(generated.value == nil)
    #expect(harness.store.contains(Fixture.nonce))
    #expect(harness.store.indexedNonces == [Fixture.nonce])
    #expect(advertiser.advertisedLater.isEmpty)
  }

  @Test("should re-advertise the DID of a pending connection it deletes")
  func readvertisesADeletedPendingConnection() async throws {
    harness.store[Fixture.nonce] = Fixture.storedRecord(pairwiseDid: Fixture.secondPairwiseDid)
    let advertiser = FakeMediatorAdvertising()

    let deleted = await harness.repository(advertiser: advertiser).deletePendingConnection(
      nonce: Fixture.nonce)

    #expect(deleted.succeeded)
    #expect(advertiser.advertisedLater == [Fixture.secondPairwiseDid])
  }

  // MARK: - Pending connections

  @Test("should read back a stored pending connection")
  func readsBackAStoredPendingConnection() async throws {
    // Given
    harness.store[Fixture.nonce] = Fixture.storedRecord(
      createdAt: 1_700_000_000_000, contactName: "Sara")

    // When
    let pending = try await harness.repository().findPendingConnection(nonce: Fixture.nonce)

    // Then
    let found = try #require(pending)
    #expect(found.myPairwiseDid == Fixture.myDid)
    #expect(found.nonce == Fixture.nonce)
    #expect(found.contactName == "Sara")
    #expect(found.createdAt == 1_700_000_000_000)
    #expect(found.matchesInvitedDid(Fixture.myDid))
    #expect(!found.matchesInvitedDid(Fixture.contactDid))
  }

  @Test("should return null when no pending connection is stored for the nonce")
  func returnsNilWhenNothingIsStored() async throws {
    #expect(try await harness.repository().findPendingConnection(nonce: Fixture.nonce) == nil)
  }

  @Test("should return null when the stored pending connection is unreadable")
  func returnsNilForAnUnreadableRecord() async throws {
    // Given
    harness.store[Fixture.nonce] = "not json"

    // When / Then
    #expect(try await harness.repository().findPendingConnection(nonce: Fixture.nonce) == nil)
  }

  @Test("should return null without hitting storage for a blank nonce")
  func returnsNilForABlankNonce() async throws {
    // When / Then
    #expect(try await harness.repository().findPendingConnection(nonce: "") == nil)
    #expect(
      !harness.navia.calls.contains { call in
        if case .getSecureData = call { return true }
        return false
      })
  }
}
