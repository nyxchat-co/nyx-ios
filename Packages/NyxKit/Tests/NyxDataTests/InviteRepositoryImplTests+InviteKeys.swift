import Foundation
import NyxFoundation
import NyxNavia
import NyxProtocol
import NyxTestSupport
import Testing

@testable import NyxData
@testable import NyxDomain

/// The ML-KEM key of an invite code (navia's `docs/protocol.md`): the inviter stores it with
/// the mediator before the code is shown, the scanner fetches it and checks it against the code's
/// `kh` before anything is sent. nyx-android's `InviteRepositoryImplTest` cases for the same.
extension InviteRepositoryImplTests {
  private var bundle: PeerBundle { FakeNaviaRepository.testBundle }

  private func failure(of generated: AppResult<String>) -> InviteKeyUnavailableError? {
    if case .error(let error) = generated { return error.cause as? InviteKeyUnavailableError }
    return nil
  }

  private var startedSessions: [PeerBundle] {
    harness.navia.calls.compactMap { call in
      if case .startRatchetSession(_, _, let bundle) = call { return bundle }
      return nil
    }
  }

  // MARK: - The inviter

  @Test("should refuse before any DID is made when the mediator does not list prekey/1")
  func refusesBeforeTheDidWhenNotListed() async throws {
    harness.keyDirectory.answer(listed: false)

    let generated = await harness.repository().generateInviteLink(contactName: "Sara")

    #expect(failure(of: generated) == InviteKeyUnavailableError(permanent: true))
    #expect(harness.didGenerations.isEmpty)
    #expect(harness.advertiser.advertises.isEmpty)
    #expect(harness.keyDirectory.published.isEmpty)
  }

  @Test(
    "should show no code and store no record when the mediator refuses the key",
    arguments: [true, false])
  func refusesTheCodeWhenTheKeyIsNotStored(permanent: Bool) async throws {
    harness.keyDirectory.answer(publish: .failed(permanent: permanent))

    let generated = await harness.repository().generateInviteLink(contactName: "Sara")

    // At most the DID is left: no pending record, and the whole generation is not repeated
    #expect(failure(of: generated) == InviteKeyUnavailableError(permanent: permanent))
    #expect(harness.store.indexedNonces.isEmpty)
    #expect(harness.keyDirectory.published.count == 1)
  }

  // MARK: - The scanner

  @Test("should start the session from the fetched key once its hash is the code's kh")
  func startsFromTheFetchedKey() async throws {
    let keys = bundle.inviteKeys()

    let result = await harness.repository().sendInviteMessage(
      myDid: Fixture.myDid, contactDid: Fixture.contactDid, nonce: Fixture.nonce,
      contactName: "Sara", keys: keys)

    #expect(result.succeeded, "Expected success but was \(result)")
    #expect(harness.keyDirectory.fetched == [Fixture.contactDid])
    #expect(startedSessions == [bundle])
  }

  @Test("should send no INVITE for a key that is missing, is not the code's, or is not 1184 bytes")
  func sendsNothingForAWrongKey() async throws {
    var flipped = bundle.kem
    flipped[0] ^= 1
    let refused: [(String, KeyResult<Data>, Bool)] = [
      ("another key", .ok(flipped), true),
      ("a short key", .ok(bundle.kem.prefix(1183)), true),
      ("gone", .failed(permanent: true), true),
      ("no answer", .failed(permanent: false), false),
    ]

    for (name, answer, permanent) in refused {
      harness.keyDirectory.answer(fetch: answer)
      let result = await harness.repository().sendInviteMessage(
        myDid: Fixture.myDid, contactDid: Fixture.contactDid, nonce: Fixture.nonce,
        contactName: "Sara", keys: bundle.inviteKeys())

      #expect(
        result.failureError as? InviteKeyUnavailableError
          == InviteKeyUnavailableError(permanent: permanent), "\(name)")
    }
    #expect(startedSessions.isEmpty)
    #expect(harness.naviaPacks.isEmpty)
    #expect(harness.confirmedSends.isEmpty)
  }

  @Test("should call a key the engine refuses a code that is no longer valid")
  func theEngineRefusesTheKey() async throws {
    harness.navia.stub {
      $0.startRatchetSession = { _, _, _ in .error(.validationError(message: "refused")) }
    }

    let result = await harness.repository().sendInviteMessage(
      myDid: Fixture.myDid, contactDid: Fixture.contactDid, nonce: Fixture.nonce,
      contactName: "Sara", keys: bundle.inviteKeys())

    #expect(
      result.failureError as? InviteKeyUnavailableError
        == InviteKeyUnavailableError(permanent: true))
    #expect(harness.naviaPacks.isEmpty)
  }
}
