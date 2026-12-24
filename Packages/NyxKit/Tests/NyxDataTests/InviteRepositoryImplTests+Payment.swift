import NyxDomain
import NyxFoundation
import NyxProtocol
import NyxTestSupport
import Testing
import os

@testable import NyxData

/// The marks a subscriber pays for so that a free account can answer its invites.
extension InviteRepositoryImplTests {
  @Test("a new QR code and a new word code ask for their marks, until the last moment of each")
  func newInvitesAskForTheirMarks() async throws {
    let minted = OSAllocatedUnfairLock(initialState: [Fixture.myDid, Fixture.secondPairwiseDid])
    harness.navia.stub { stubs in
      stubs.generateDID = { serviceEndpoint, _ in
        .success(
          serviceEndpoint == MediatorPlaintext.typeAuth
            ? Fixture.serverDid : minted.withLock { $0.removeFirst() })
      }
    }
    let funding = FakePayFunding()
    let repository = harness.repository(payFunding: funding)

    _ = try await repository.generateInviteLink(contactName: "Sara")
    _ = try await repository.createInviteCode()
    await waitUntil { funding.askedInvites.count == 2 }

    let key = AppConstants.Invite.inviteKeyTTL.wholeMilliseconds
    let day = AppConstants.Invite.pendingConnectionTTL.wholeMilliseconds
    let window = AppConstants.Invite.codeRequestWindow.wholeMilliseconds
    #expect(
      funding.askedInvites.max { $0.count < $1.count } == [
        OpenInvite(did: Fixture.myDid, until: now + key, made: now),
        OpenInvite(did: Fixture.secondPairwiseDid, until: now + day + window, made: now),
      ])
  }

  @Test("an invite nobody can open any more is not marked")
  func expiredInviteIsNotMarked() async throws {
    let old = now - AppConstants.Invite.inviteKeyTTL.wholeMilliseconds - 1
    harness.store[Fixture.nonce] = Fixture.storedRecord(createdAt: old)
    harness.store[Fixture.secondNonce] = Fixture.storedRecord(
      pairwiseDid: Fixture.secondPairwiseDid, nonce: Fixture.secondNonce)
    harness.store.index((Fixture.nonce, old), (Fixture.secondNonce, now))
    let funding = FakePayFunding()

    await harness.repository(payFunding: funding).markOpenInvites()

    #expect(funding.askedInvites.map { $0.map(\.did) } == [[Fixture.secondPairwiseDid]])
  }

  @Test("an INVITE-ACCEPT refused for payment is paid for and sent once more")
  func refusedAcceptIsPaidFor() async throws {
    harness.store[Fixture.nonce] = Fixture.storedRecord()
    let scanner = PayMark(did: Fixture.contactDid, kind: .in)
    harness.navia.stub { stubs in
      stubs.packRouted = { _, _, _ in
        .success(RoutedFrame(frame: "packed-jwe", ackId: "ack", payRequired: [scanner]))
      }
    }
    let refusals = OSAllocatedUnfairLock(initialState: 1)
    harness.socket.stub { stubs in
      stubs.sendRoutedAndConfirm = { _, _ in
        refusals.withLock { left in
          defer { left -= 1 }
          return left > 0 ? .nacked(code: .paymentRequired, retryAfterSeconds: nil) : .acked
        }
      }
    }
    let funding = FakePayFunding()

    let result = try await harness.repository(payFunding: funding)
      .acceptInvitation(Fixture.acceptRequest())

    guard case .success = result else {
      Issue.record("Expected success but was \(result)")
      return
    }
    #expect(harness.confirmedSends.count == 2)
    #expect(funding.asked == [[scanner]])
    #expect(funding.keptInvites == [Fixture.myDid])
  }

  @Test("an INVITE-ACCEPT paid for and then refused because the requester is gone ends the accept")
  func paidAcceptToARequesterThatIsGone() async throws {
    harness.store[Fixture.nonce] = Fixture.storedRecord()
    harness.store.index((Fixture.nonce, now))
    harness.navia.stub { stubs in
      stubs.packRouted = { _, _, _ in
        .success(
          RoutedFrame(
            frame: "packed-jwe", ackId: "ack",
            payRequired: [PayMark(did: Fixture.contactDid, kind: .in)]))
      }
    }
    let codes = OSAllocatedUnfairLock(initialState: [NackCode.paymentRequired, .gone])
    harness.socket.stub { stubs in
      stubs.sendRoutedAndConfirm = { _, _ in
        .nacked(code: codes.withLock { $0.removeFirst() }, retryAfterSeconds: nil)
      }
    }

    let result = try await harness.repository(payFunding: FakePayFunding())
      .acceptInvitation(Fixture.acceptRequest())

    #expect(result == .rejected(reason: .requesterGone))
    #expect(harness.store.recorded() == nil)
    #expect(try await harness.conversations().isEmpty)
  }

  @Test("an invite whose accept is still being finished is marked until that accept runs out")
  func inviteWithALiveAcceptIsMarked() async throws {
    let old = now - AppConstants.Invite.pendingRequestTTL.wholeMilliseconds - 1
    harness.store[Fixture.nonce] = Fixture.recordWithAccept(createdAt: old, acceptedAt: now)
    harness.store.index((Fixture.nonce, old))
    let funding = FakePayFunding()

    await harness.repository(payFunding: funding).markOpenInvites()

    let accept = AppConstants.Invite.unconfirmedAcceptTTL.wholeMilliseconds
    #expect(funding.askedInvites.map { $0.map(\.until) } == [[now + accept]])
  }
}
