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

/// The tests of `InviteRepositoryImplTests` on cancellation; server DID; qR round trip; receive DIDs on offer.
extension InviteRepositoryImplTests {
  // MARK: - Cancellation

  /// A `NaviaRepository` call an accept makes after its pending connection is read, answered as
  /// `NaviaRepositoryImpl` answers a cancelled caller.
  enum CancelledAcceptCall: CaseIterable, Sendable {
    /// STEP 3: the pack of the INVITE-ACCEPT
    case pack
    /// STEP 4: the update that records the accept
    case recordAccept
    /// STEP 8: the removal that burns the nonce
    case burnNonce

    /// Whether the cancellation lands before the INVITE-ACCEPT goes out.
    var landsBeforeTheSend: Bool { self != .burnNonce }

    /// Makes this call answer as cancelled on `harness`.
    func arm(_ harness: InviteHarness) {
      harness.navia.stub { stubs in
        switch self {
        case .pack:
          stubs.packRouted = { _, _, _ in .error(Fixture.cancelledCall("Failed to pack message")) }
        case .recordAccept:
          stubs.updateSecureData = { _, _, _ in
            .error(Fixture.cancelledDataCall("Failed to update data"))
          }
        case .burnNonce:
          stubs.removeSecureData = { _, _ in
            .error(Fixture.cancelledDataCall("Failed to remove data"))
          }
        }
      }
    }
  }

  /// A `NaviaRepository` call `generateInviteLink` makes, answered as `NaviaRepositoryImpl`
  /// answers a cancelled caller.
  enum CancelledInviteCall: CaseIterable, Sendable {
    /// STEP 1: the server DID, minted on the first invite
    case serverDid
    /// STEP 3: the pairwise DID
    case pairwiseDid
    /// STEP 6: the store of the pending connection
    case storeRecord
    /// The update of the pending index
    case updateIndex
    /// The insert of the pending index, after an update that finds no index, as on the first
    /// invite against the real store
    case insertIndex

    /// Makes this call answer as cancelled on `harness`.
    func arm(_ harness: InviteHarness) {
      let store = harness.store
      harness.navia.stub { stubs in
        switch self {
        case .serverDid:
          stubs.generateDID = { serviceEndpoint, _ in
            serviceEndpoint == MediatorPlaintext.typeAuth
              ? .error(Fixture.cancelledCall("Failed to generate DID")) : .success(Fixture.myDid)
          }
        case .pairwiseDid:
          stubs.generateDID = { serviceEndpoint, _ in
            serviceEndpoint == MediatorPlaintext.typeAuth
              ? .success(Fixture.serverDid)
              : .error(Fixture.cancelledCall("Failed to generate DID"))
          }
        case .storeRecord:
          stubs.storeSecureData = { _, _, _ in
            .error(Fixture.cancelledDataCall("Failed to store data"))
          }
        case .updateIndex:
          stubs.updateSecureData = { _, _, _ in
            .error(Fixture.cancelledDataCall("Failed to update data"))
          }
        case .insertIndex:
          stubs.updateSecureData = { _, _, _ in
            .error(.databaseError(message: "Navia database error: Item not found"))
          }
          stubs.storeSecureData = { _, key, value in
            if key == Fixture.indexKey {
              return .error(Fixture.cancelledDataCall("Failed to store data"))
            }
            store[key] = value
            return .success(())
          }
        }
      }
    }
  }

  @Test("should propagate a cancellation Navia reports while the pending connection is read")
  func propagatesACancellationReadingThePendingConnection() async throws {
    // Given the accept prompt is closed while Navia reads the pending connection, which
    // NaviaRepository answers as an error caused by the cancellation
    harness.store[Fixture.nonce] = Fixture.storedRecord()
    harness.navia.stub {
      $0.getSecureData = { _, _ in .error(Fixture.cancelledDataCall("Failed to retrieve data")) }
    }

    // When
    let repository = harness.repository()
    let ended = await outcome { try await repository.acceptInvitation(Fixture.acceptRequest()) }

    // Then the cancellation propagates: the failed read is not taken for a nonce we never issued
    // and rejected
    #expect(ended.failureError is CancellationError, "Expected a cancellation, was \(ended)")
    #expect(harness.naviaPacks.isEmpty)
    #expect(harness.createdConversations.isEmpty)
    #expect(harness.confirmedSends.isEmpty)
    #expect(harness.store.contains(Fixture.nonce))
  }

  @Test(
    "should propagate a cancellation Navia reports at a later step of an accept",
    arguments: CancelledAcceptCall.allCases)
  func propagatesACancellationAtALaterStep(call: CancelledAcceptCall) async throws {
    // Given the accept prompt is closed while Navia runs one of the accept's calls
    harness.store[Fixture.nonce] = Fixture.storedRecord()
    call.arm(harness)

    // When
    let repository = harness.repository()
    let ended = await outcome { try await repository.acceptInvitation(Fixture.acceptRequest()) }

    // Then the cancellation propagates, rather than ending the accept as a failure to retry or
    // as a success
    #expect(ended.failureError is CancellationError, "Expected a cancellation, was \(ended)")
    if call.landsBeforeTheSend {
      #expect(harness.confirmedSends.isEmpty)
    }
  }

  @Test(
    "should answer a cancellation Navia reports while making an invite as the error's cause",
    arguments: CancelledInviteCall.allCases)
  func answersACancelledInviteCallAsTheCause(call: CancelledInviteCall) async throws {
    // Given the invite screen is closed while Navia runs one of the invite's calls
    call.arm(harness)

    // When
    let generated = await harness.repository().generateInviteLink(contactName: "Sara")

    // Then the error carries the cancellation, which tells it from a failure, and is not logged
    // as one; no offer is indexed for a QR code never handed out, and none is left stored
    guard case .error(let error) = generated else {
      Issue.record("Expected an error but was \(generated)")
      return
    }
    #expect(error.cause is CancellationError, "Expected a cancellation cause, was \(error)")
    #expect(harness.store.indexedNonces.isEmpty)
    #expect(harness.store.recordKeys.isEmpty)
    #expect(harness.logs.messages(at: .error).isEmpty)
    if call == .updateIndex || call == .insertIndex {
      // Precondition: the record was stored before the index write was cancelled, and then
      // removed
      let stored = harness.navia.calls.compactMap { call -> String? in
        guard case .storeSecureData(_, let key, _) = call, key != Fixture.indexKey else {
          return nil
        }
        return key
      }
      #expect(stored.count == 1)
      #expect(
        harness.navia.calls.contains(
          .removeSecureData(category: Fixture.category, key: stored.first ?? "")))
    }
  }

  @Test("should leave no pending connection behind when the caller is cancelled mid index write")
  func leavesNothingBehindWhenCancelledDuringTheIndexWrite() async throws {
    // Given the invite screen closes while the pending index is written, the record already
    // stored; Navia answers every call of a cancelled caller as cancelled, as
    // NaviaRepositoryImpl checks for cancellation before and after each operation
    let gate = TestGate()
    let storedAtTheIndexWrite = Captured<[String]>()
    let store = harness.store
    harness.navia.stub { stubs in
      stubs.updateSecureData = { _, key, value in
        storedAtTheIndexWrite.set(store.recordKeys)
        try? await gate.wait()
        if Task.isCancelled { return .error(Fixture.cancelledDataCall("Failed to update data")) }
        store[key] = value
        return .success(())
      }
      stubs.removeSecureData = { _, key in
        if Task.isCancelled { return .error(Fixture.cancelledDataCall("Failed to remove data")) }
        store[key] = nil
        return .success(())
      }
    }
    let repository = harness.repository()
    let generating = Task { await repository.generateInviteLink(contactName: "Sara") }
    #expect(await waitUntil { storedAtTheIndexWrite.value != nil })

    // When
    generating.cancel()
    let generated = await generating.value

    // Then the cancellation is the error's cause, and neither the record nor an index entry is
    // left for a QR code never handed out
    guard case .error(let error) = generated else {
      Issue.record("Expected an error but was \(generated)")
      return
    }
    #expect(error.cause is CancellationError, "Expected a cancellation cause, was \(error)")
    #expect(storedAtTheIndexWrite.value?.count == 1)
    #expect(harness.store.recordKeys.isEmpty)
    #expect(harness.store.indexedNonces.isEmpty)
    #expect(harness.logs.messages(at: .error).isEmpty)
    #expect(harness.logs.messages(at: .warning).isEmpty)
  }

  @Test("should answer a cancellation Navia reports while packing the INVITE as the failure")
  func answersACancelledInvitePackAsTheFailure() async throws {
    // Given the scan is cancelled while Navia packs the INVITE
    harness.navia.stub {
      $0.packRouted = { _, _, _ in .error(Fixture.cancelledCall("Failed to pack message")) }
    }

    // When
    let result = await harness.repository().sendInviteMessage(
      myDid: Fixture.myDid, contactDid: Fixture.contactDid, nonce: Fixture.nonce,
      contactName: "Sara", keys: FakeNaviaRepository.testBundle.inviteKeys())

    // Then the failure is the cancellation, which SendInviteMessageUseCase throws on, not a
    // failed pack the scan would go on from
    #expect(result.failureError is CancellationError, "Expected a cancellation, was \(result)")
    #expect(harness.sentMessages.isEmpty)
  }

  @Test("should answer a cancellation while the AUTH awaits its ACK as the failure")
  func answersACancelledAuthAsTheFailure() async throws {
    // Given the scan is cancelled while the advertise of our pairwise DID waits for its ACK
    harness.advertiser.fail(with: CancellationError())

    // When
    let result = await harness.repository().sendAuthMessage(
      myDid: Fixture.myDid, contactDid: Fixture.contactDid)

    // Then the failure is the cancellation, which SendAuthMessageUseCase throws on
    #expect(result.failureError is CancellationError, "Expected a cancellation, was \(result)")
    #expect(harness.advertiser.advertises.count == 1)
  }

  @Test("should answer a cancellation Navia reports while deleting an offer as the failure")
  func answersACancelledDeleteAsTheFailure() async throws {
    // Given the caller is cancelled while Navia removes the pending connection
    harness.store[Fixture.nonce] = Fixture.storedRecord(pairwiseDid: Fixture.secondPairwiseDid)
    harness.store.index((Fixture.nonce, now))
    harness.navia.stub {
      $0.removeSecureData = { _, _ in .error(Fixture.cancelledDataCall("Failed to remove data")) }
    }
    let advertiser = FakeMediatorAdvertising()

    // When
    let deleted = await harness.repository(advertiser: advertiser).deletePendingConnection(
      nonce: Fixture.nonce)

    // Then the failure is the cancellation; the offer stays indexed, and its DID is not
    // advertised as deleted
    #expect(deleted.failureError is CancellationError, "Expected a cancellation, was \(deleted)")
    #expect(harness.store.indexedNonces == [Fixture.nonce])
    #expect(advertiser.advertisedLater.isEmpty)
  }

  // MARK: - Server DID

  @Test("should end the invite rather than mint a server DID when the account cannot be read")
  func endsTheInviteWhenTheServerDidCannotBeRead() async throws {
    // Given an account that will not hand over the server DID it may hold, as with the data keys
    // not open
    try await harness.breakAccountReads()

    // When
    let generated = await harness.repository().generateInviteLink(contactName: "Sara")

    // Then no DID is minted: a second server DID would be another socket identity at the mediator
    guard case .error(let error) = generated else {
      Issue.record("Expected an error but was \(generated)")
      return
    }
    #expect(error.kind == .generalError)
    #expect(error.message == "Failed to get server DID")
    #expect(harness.didGenerations.isEmpty)
    #expect(harness.advertiser.advertises.isEmpty)
    #expect(harness.store.indexedNonces.isEmpty)
    #expect(harness.logs.messages(at: .error) == ["Failed to read server DID (DatabaseError)"])
  }

  @Test("should reuse the stored server DID")
  func reusesTheStoredServerDid() async throws {
    // Given the server DID an earlier invite stored
    try await harness.db.account.setMediatorDid(Fixture.serverDid)

    // When
    let generated = await harness.repository().generateInviteLink(contactName: "Sara")

    // Then only the pairwise DID is minted, and the offer is recorded against the stored DID
    let payload = try #require(generated.value, "Expected success but was \(generated)")
    #expect(
      harness.didGenerations == [
        .generateDID(
          serviceEndpoint: InviteFixture.mediatorOrigin,
          routingKeys: [MessageHarness.mediatorDid])
      ])
    let nonce = try JSONObject(parsing: payload).optString("nonce")
    let record = try JSONObject(parsing: try #require(harness.store[nonce]))
    #expect(record.optString("my_server_did") == Fixture.serverDid)
    #expect(try await harness.db.account.get()?.mediatorDid == Fixture.serverDid)
  }

  @Test("should still use a new server DID the account refuses to save")
  func usesANewServerDidTheAccountRefusesToSave() async throws {
    // Given no server DID yet, and an account that refuses to store one
    try await harness.refuseAccountWrites()
    harness.navia.stub {
      $0.generateDID = { serviceEndpoint, _ in
        .success(serviceEndpoint == MediatorPlaintext.typeAuth ? Fixture.serverDid : Fixture.myDid)
      }
    }

    // When
    let generated = await harness.repository().generateInviteLink(contactName: "Sara")

    // Then the invite is made on the server DID just minted, and the failed save is logged by its
    // type
    let payload = try #require(generated.value, "Expected success but was \(generated)")
    #expect(
      harness.didGenerations.first
        == .generateDID(serviceEndpoint: MediatorPlaintext.typeAuth, routingKeys: []))
    let nonce = try JSONObject(parsing: payload).optString("nonce")
    let record = try JSONObject(parsing: try #require(harness.store[nonce]))
    #expect(record.optString("my_server_did") == Fixture.serverDid)
    #expect(try await harness.db.account.get() == nil)
    #expect(harness.logs.messages(at: .error) == ["Failed to save server DID (DatabaseError)"])
  }

  // MARK: - QR round trip

  @Test("should mint a QR payload its own scanner accepts")
  func mintsAPayloadItsOwnScannerAccepts() async throws {
    // Given a display name longer than the scanner's limit
    let longName = String(repeating: "N", count: 120)

    // When
    let generated = await harness.repository().generateInviteLink(contactName: longName)

    // Then the generator must never mint a code its own scanner would reject
    let payload = try #require(generated.value, "Expected success but was \(generated)")
    let scanner = QrScanRepositoryImpl(
      authorizationStatus: { .notDetermined }, hasCamera: { false })
    let validation = await scanner.validateConnectionCode(payload)
    guard case .success(let valid) = validation else {
      Issue.record("Expected a validation result, was \(validation)")
      return
    }
    #expect(valid, "Scanner rejected our own QR payload: \(payload)")

    // and the name is capped rather than the whole payload being refused
    #expect(try JSONObject(parsing: payload).optString("name").utf16.count == 64)
  }

  @Test("should put the keys of the pairwise DID's Olm account in the QR payload")
  func qrPayloadCarriesTheBundle() async throws {
    // When
    let generated = await harness.repository().generateInviteLink(contactName: "Sara")

    // Then the scanner can start the session from the payload alone
    let payload = try #require(generated.value, "Expected success but was \(generated)")
    let keys = try #require(InviteKeys.decode(code: payload))
    #expect(keys == FakeNaviaRepository.testBundle.inviteKeys())
    let did = try JSONObject(parsing: payload).optString("did")
    // The ML-KEM key is stored for the DID of the code, which carries its fingerprint only
    #expect(harness.keyDirectory.publishedDids == [did])
    #expect(harness.keyDirectory.published == [FakeNaviaRepository.testBundle.kem])
    #expect(!payload.contains(Base64Url.encode(FakeNaviaRepository.testBundle.kem)))
    #expect(
      harness.navia.calls.contains { call in
        if case .mintRatchetBundle(let minted) = call { minted == did } else { false }
      })
  }

  @Test("should not hand out a QR payload when the bundle cannot be minted")
  func noQrPayloadWithoutABundle() async throws {
    // Given
    harness.navia.stub { $0.mintRatchetBundle = { _ in .error(.generalError(message: "no")) } }

    // When
    let generated = await harness.repository().generateInviteLink(contactName: "Sara")

    // Then
    #expect(generated.value == nil)
  }

  @Test("should keep an expired offer whose accept can still be finished when sweeping")
  func keepsAnExpiredOfferWithALiveAccept() async throws {
    // Given two expired offers: one with an accept still being finished, one nobody accepted
    let generatedAt = now - Fixture.pendingTtlMs - 60_000
    harness.store[Fixture.nonce] = Fixture.recordWithAccept(
      createdAt: generatedAt, acceptedAt: now - 120_000)
    harness.store[Fixture.secondNonce] = Fixture.storedRecord(
      createdAt: generatedAt, nonce: Fixture.secondNonce)
    harness.store.index((Fixture.nonce, generatedAt), (Fixture.secondNonce, generatedAt))

    // When the next invite sweeps
    let generated = await harness.repository().generateInviteLink(contactName: "Sara")

    // Then only the offer nobody accepted goes; the accept keeps its record for the outbox
    #expect(generated.value != nil, "Expected success but was \(generated)")
    #expect(harness.store.contains(Fixture.nonce), "Expected the accepted record to be kept")
    #expect(
      !harness.store.contains(Fixture.secondNonce), "Expected the unaccepted record to be swept")
    #expect(harness.store.indexedNonces.contains(Fixture.nonce))
    #expect(!harness.store.indexedNonces.contains(Fixture.secondNonce))
  }

  @Test("should keep an expired offer whose record could not be read when sweeping")
  func keepsAnExpiredOfferWhoseReadFailed() async throws {
    // Given two expired offers: one with an accept still being finished, whose record the store
    // fails to read this once, and one nobody accepted
    let generatedAt = now - Fixture.pendingTtlMs - 60_000
    harness.store[Fixture.nonce] = Fixture.recordWithAccept(
      createdAt: generatedAt, acceptedAt: now - 120_000)
    harness.store[Fixture.secondNonce] = Fixture.storedRecord(
      createdAt: generatedAt, nonce: Fixture.secondNonce)
    harness.store.index((Fixture.nonce, generatedAt), (Fixture.secondNonce, generatedAt))
    harness.store.failNextReadOf = Fixture.nonce

    // When the next invite sweeps
    let generated = await harness.repository().generateInviteLink(contactName: "Sara")

    // Then a record the sweep could not read may hold a live accept, so it stays, with its index
    // entry, for the outbox and a later sweep; the offer nobody accepted still goes
    #expect(generated.value != nil, "Expected success but was \(generated)")
    #expect(harness.store.failNextReadOf == nil, "Expected the sweep to hit the failed read")
    #expect(harness.store.contains(Fixture.nonce), "Expected the unread record to be kept")
    #expect(harness.store.indexedNonces.contains(Fixture.nonce))
    #expect(
      !harness.store.contains(Fixture.secondNonce), "Expected the unaccepted record to be swept")
    #expect(!harness.store.indexedNonces.contains(Fixture.secondNonce))
  }

  @Test("should skip the sweep while an accept is in flight")
  func skipsTheSweepWhileAnAcceptIsInFlight() async throws {
    // Given an accept waiting on the mediator, and an expired offer nobody accepted
    let generatedAt = now - Fixture.pendingTtlMs - 60_000
    harness.store[Fixture.nonce] = Fixture.storedRecord()
    harness.store[Fixture.secondNonce] = Fixture.storedRecord(
      createdAt: generatedAt, nonce: Fixture.secondNonce)
    harness.store.index((Fixture.nonce, now), (Fixture.secondNonce, generatedAt))
    let confirmation = TestGate()
    harness.socket.stub { stubs in
      stubs.sendRoutedAndConfirm = { _, _ in
        try await confirmation.wait()
        return .acked
      }
    }
    let repository = harness.repository()
    let accept = Task { try await repository.acceptInvitation(Fixture.acceptRequest()) }
    let harness = harness
    #expect(await waitUntil { harness.confirmedSends.count == 1 })

    // When the user generates another invite meanwhile
    let generated = await repository.generateInviteLink(contactName: "Sara")

    // Then the invite is made, but nothing is swept under the accept, which reads and writes
    // records the sweep could otherwise delete between its read and its delete
    #expect(generated.value != nil, "Expected success but was \(generated)")
    #expect(harness.store.contains(Fixture.secondNonce))
    confirmation.open()
    let result = try await accept.value
    guard case .success = result else {
      Issue.record("Expected success but was \(result)")
      return
    }
  }

  @Test("should keep a new offer in the index when a nonce is burned at the same time")
  func keepsANewOfferWhenANonceIsBurned() async throws {
    // Given an offer about to be burned, whose index write is held, while a new offer is made
    harness.store[Fixture.nonce] = Fixture.storedRecord()
    harness.store.index((Fixture.nonce, now))
    let repository = harness.repository()
    let offerDone = Captured<Bool>()
    // The first index write holds until the other index change waits for the index lock, or has
    // finished: without the lock the new offer reads the index, writes it, and the burn then
    // overwrites that write
    harness.store.beforeNextIndexUpdate {
      await waitUntil { offerDone.value == true || repository.indexLockWaiterCount > 0 }
    }

    // When
    async let burn = repository.deletePendingConnection(nonce: Fixture.nonce)
    async let offer = { () async -> AppResult<String> in
      let generated = await repository.generateInviteLink(contactName: "Sara")
      offerDone.set(true)
      return generated
    }()
    _ = await burn
    let generated = await offer

    // Then the burned nonce is gone from the index, and the new one is in it
    let payload = try #require(generated.value, "Expected success but was \(generated)")
    let newNonce = try JSONObject(parsing: payload).optString("nonce")
    #expect(harness.store.indexedNonces == [newNonce])
  }

  @Test("should delete the pending connection so a nonce cannot be replayed")
  func deletesThePendingConnection() async throws {
    // Given
    harness.store[Fixture.nonce] = Fixture.storedRecord()

    // When
    let result = await harness.repository().deletePendingConnection(nonce: Fixture.nonce)

    // Then
    #expect(result.succeeded)
    #expect(harness.naviaRemoved())
  }

  // MARK: - Receive DIDs on offer

  /// A stored pending connection under `recordNonce`.
  func givenPendingRecord(_ recordNonce: String, pairwiseDid: String, createdAt: Int64) {
    harness.store[recordNonce] = Fixture.storedRecord(
      pairwiseDid: pairwiseDid, createdAt: createdAt, nonce: recordNonce, contactName: "Sara")
  }

  @Test("should list the pairwise DID of every pending invite that has not expired")
  func listsEveryUnexpiredInviteDid() async throws {
    // Given two QR codes on offer
    harness.store.index((Fixture.nonce, now), (Fixture.secondNonce, now))
    givenPendingRecord(Fixture.nonce, pairwiseDid: Fixture.myDid, createdAt: now)
    givenPendingRecord(Fixture.secondNonce, pairwiseDid: Fixture.secondPairwiseDid, createdAt: now)

    // When
    let dids = try await harness.repository().pendingInviteDids()

    // Then a scanner may still answer either one, so both need a route
    #expect(dids == [Fixture.myDid, Fixture.secondPairwiseDid])
  }

  @Test("should leave an expired pending invite out of the listed DIDs")
  func leavesAnExpiredInviteOut() async throws {
    // Given an index entry that looks fresh over a record that is past the TTL
    let expiredAt = now - Fixture.pendingTtlMs - 60_000
    harness.store.index((Fixture.nonce, now), (Fixture.secondNonce, now))
    givenPendingRecord(Fixture.nonce, pairwiseDid: Fixture.myDid, createdAt: expiredAt)
    givenPendingRecord(Fixture.secondNonce, pairwiseDid: Fixture.secondPairwiseDid, createdAt: now)

    // When
    let dids = try await harness.repository().pendingInviteDids()

    // Then the record's own timestamp decides: an INVITE against it would be refused anyway
    #expect(dids == [Fixture.secondPairwiseDid])
  }

  @Test("should not read the record of an entry whose index timestamp has expired")
  func readsNoRecordOfAnExpiredEntry() async throws {
    // Given an index entry past the TTL that nothing has swept yet
    harness.store.index((Fixture.nonce, 0), (Fixture.secondNonce, now))
    givenPendingRecord(Fixture.secondNonce, pairwiseDid: Fixture.secondPairwiseDid, createdAt: now)

    // When
    let dids = try await harness.repository().pendingInviteDids()

    // Then the expired entry costs no secure-store read on the reconnect path
    #expect(dids == [Fixture.secondPairwiseDid])
    #expect(
      !harness.navia.calls.contains(
        .getSecureData(category: Fixture.category, key: Fixture.nonce)))
  }

  @Test("should list the pairwise DID of an accept still being finished after its QR code expired")
  func listsTheDidOfAnAcceptStillBeingFinished() async throws {
    // Given an expired offer whose recorded accept can still be finished
    let generatedAt = now - Fixture.pendingTtlMs - 60_000
    harness.store.index((Fixture.nonce, generatedAt))
    harness.store[Fixture.nonce] = Fixture.recordWithAccept(
      createdAt: generatedAt, acceptedAt: now - 120_000)

    // When
    let dids = try await harness.repository().pendingInviteDids()

    // Then its scanner may already be writing to that DID, so it keeps a route
    #expect(dids == [Fixture.myDid])
  }

  @Test("should fail instead of leaving an invite out when its record cannot be read")
  func strictListFailsOnAFailedRead() async throws {
    // Given a live invite whose record read fails once
    harness.store.index((Fixture.nonce, now))
    givenPendingRecord(Fixture.nonce, pairwiseDid: Fixture.myDid, createdAt: now)
    harness.store.failNextReadOf = Fixture.nonce

    // When / Then the lenient list drops it, and the strict one says it does not know
    await #expect(throws: (any Error).self) {
      try await harness.repository().pendingInviteDidsOrThrow()
    }
    #expect(try await harness.repository().pendingInviteDidsOrThrow() == [Fixture.myDid])
  }

  @Test("should list no DIDs when no invite is pending")
  func listsNoDidsWhenNothingIsPending() async throws {
    // When / Then
    #expect(try await harness.repository().pendingInviteDids().isEmpty)
  }

  @Test("should list DIDs without rewriting the pending index")
  func listsDidsWithoutRewritingTheIndex() async throws {
    // Given an index holding one expired and one live entry
    harness.store.index((Fixture.nonce, 0), (Fixture.secondNonce, now))
    givenPendingRecord(Fixture.secondNonce, pairwiseDid: Fixture.secondPairwiseDid, createdAt: now)

    // When
    _ = try await harness.repository().pendingInviteDids()

    // Then nothing is written: only a sweep rewrites the index
    #expect(
      !harness.navia.calls.contains { call in
        switch call {
        case .updateSecureData, .storeSecureData, .removeSecureData: true
        default: false
        }
      })
  }
}
