import Foundation
import NyxDomain
import NyxFoundation
import NyxProtocol
import Testing

@testable import NyxData

/// One-time word codes: nyx-android's `InviteRepositoryImplTest` cases for `createInviteCode` and
/// `revokeInviteCode`.
extension InviteRepositoryImplTests {
  private func made(_ result: AppResult<InviteCode>) -> InviteCode? {
    if case .success(let code) = result { return code }
    return nil
  }

  @Test("a code puts one slot, stores a code record and publishes no prekey")
  func codePutsOneSlot() async throws {
    let code = try #require(made(await harness.repository().createInviteCode()))

    #expect(code.words.count == 8)
    #expect(harness.slotDirectory.slots.count == 1)
    #expect(harness.slotDirectory.slots.values.first?.count == 4134)
    #expect(harness.keyDirectory.publishedDids.isEmpty)
    let stored = try #require(
      try await harness.repository().findPendingConnection(nonce: code.nonce))
    #expect(stored.isCode)
    #expect(stored.slotId == harness.slotDirectory.slots.keys.first)
  }

  @Test("a refused put makes no code and keeps no record")
  func refusedPut() async throws {
    harness.slotDirectory.answerPut(.failed(permanent: false))

    let code = made(await harness.repository().createInviteCode())

    #expect(code == nil)
    #expect(harness.slotDirectory.slots.isEmpty)
  }

  @Test("revoking a code drops its slot and removes its record")
  func revoking() async throws {
    let repository = harness.repository()
    let code = try #require(made(await repository.createInviteCode()))

    #expect(await repository.revokeInviteCode(nonce: code.nonce))

    #expect(harness.slotDirectory.dropped.count == 1)
    #expect(try await repository.findPendingConnection(nonce: code.nonce) == nil)
  }

  @Test("a refresh revokes the code shown last, by its recorded id, and no other")
  func revokesTheShownCode() async throws {
    let repository = harness.repository()
    let first = try #require(made(await repository.createInviteCode()))
    let second = try #require(made(await repository.createInviteCode()))

    #expect(await repository.revokeShownInviteCode())

    #expect(harness.slotDirectory.dropped.count == 1)
    #expect(try await repository.findPendingConnection(nonce: second.nonce) == nil)
    #expect(try await repository.findPendingConnection(nonce: first.nonce) != nil)
    #expect(await repository.revokeShownInviteCode())
    #expect(harness.slotDirectory.dropped.count == 1)
  }

  @Test("at the cap the oldest code nobody requested is revoked for the new one")
  func capRevokesTheOldest() async throws {
    let repository = harness.repository()
    let oldest = try #require(made(await repository.createInviteCode()))
    for _ in 1..<AppConstants.Invite.maxLiveCodes {
      _ = try #require(made(await repository.createInviteCode()))
    }
    #expect(harness.slotDirectory.slots.count == AppConstants.Invite.maxLiveCodes)

    _ = try #require(made(await repository.createInviteCode()))

    #expect(harness.slotDirectory.slots.count == AppConstants.Invite.maxLiveCodes)
    #expect(try await repository.findPendingConnection(nonce: oldest.nonce) == nil)
  }

  @Test("a code somebody requested still counts toward the cap, so the oldest free one goes")
  func capCountsRequestedCodes() async throws {
    let repository = harness.repository()
    let oldest = try #require(made(await repository.createInviteCode()))
    var newest = oldest
    for _ in 1..<AppConstants.Invite.maxLiveCodes {
      newest = try #require(made(await repository.createInviteCode()))
    }
    _ = try await repository.recordCodeRequest(
      nonce: newest.nonce, senderDid: "did:peer:2.EzFirst", note: nil)

    _ = try #require(made(await repository.createInviteCode()))

    #expect(harness.slotDirectory.slots.count == AppConstants.Invite.maxLiveCodes)
    #expect(try await repository.findPendingConnection(nonce: oldest.nonce) == nil)
    #expect(try await repository.findPendingConnection(nonce: newest.nonce) != nil)
  }

  @Test("at the cap with every code requested nothing is revoked, and the limit is named")
  func capWithNothingToRevoke() async throws {
    let repository = harness.repository()
    for number in 0..<AppConstants.Invite.maxLiveCodes {
      let code = try #require(made(await repository.createInviteCode()))
      _ = try await repository.recordCodeRequest(
        nonce: code.nonce, senderDid: "did:peer:2.Ez\(number)", note: nil)
    }

    let result = await repository.createInviteCode()

    guard case .error(let error) = result else {
      Issue.record("a code was made")
      return
    }
    #expect(error.cause is InviteCodeLimitError)
    #expect(harness.slotDirectory.slots.count == AppConstants.Invite.maxLiveCodes)
    #expect(harness.slotDirectory.dropped.isEmpty)
  }

  @Test("a drop the mediator did not take is asked for again on the next code")
  func failedDropIsRetried() async throws {
    let repository = harness.repository()
    let code = try #require(made(await repository.createInviteCode()))
    harness.slotDirectory.answerDrop(.failed(permanent: false))

    #expect(await repository.revokeInviteCode(nonce: code.nonce) == false)
    #expect(harness.slotDirectory.slots.count == 1)
    harness.slotDirectory.answerDrop(.ok(()))
    _ = try #require(made(await repository.createInviteCode()))

    #expect(harness.slotDirectory.dropped.count == 1)
    #expect(harness.slotDirectory.slots.count == 1)
  }

  @Test("the first sender to request a code wins it, and only that one")
  func firstRequesterWins() async throws {
    let repository = harness.repository()
    let code = try #require(made(await repository.createInviteCode()))

    let first = try await repository.recordCodeRequest(
      nonce: code.nonce, senderDid: "did:peer:2.EzFirst", note: nil)
    let again = try await repository.recordCodeRequest(
      nonce: code.nonce, senderDid: "did:peer:2.EzFirst", note: nil)
    let other = try await repository.recordCodeRequest(
      nonce: code.nonce, senderDid: "did:peer:2.EzOther", note: nil)

    #expect(first && again && !other)
  }

  @Test("a code request the store cannot read or write is thrown, not refused")
  func requestMeetsAStoreFault() async throws {
    let repository = harness.repository()
    let code = try #require(made(await repository.createInviteCode()))
    func request() async throws -> Bool {
      try await repository.recordCodeRequest(
        nonce: code.nonce, senderDid: "did:peer:2.EzFirst", note: nil)
    }

    harness.store.failNextReadOf = code.nonce
    await #expect(throws: AppError.self) { try await request() }
    harness.navia.stub {
      $0.updateSecureData = { _, _, _ in .error(.databaseError(message: "store busy")) }
    }
    await #expect(throws: AppError.self) { try await request() }
    let store = harness.store
    harness.navia.stub {
      $0.updateSecureData = { _, key, value in
        store[key] = value
        return .success(())
      }
    }

    #expect(try await request())
  }

  @Test("an accept for a code another sender requested, or that was declined, is refused")
  func acceptChecksTheRequester() async throws {
    var record = JSONObject()
    record.put("my_pairwise_did", Fixture.myDid)
    record.put("my_server_did", Fixture.serverDid)
    record.put("nonce", Fixture.nonce)
    record.put("contact_name", "")
    record.put("timestamp", Fixture.now)
    record.put("kind", "code")
    record.put("expires_at", Fixture.now + 86_400_000)
    record.put("requested_by", "did:peer:2.EzSomeoneElse")
    harness.store[Fixture.nonce] = record.serialized() ?? ""

    let result = try await harness.repository().acceptInvitation(Fixture.acceptRequest())

    #expect(result == .rejected(reason: .codeAnotherRequest))
    #expect(harness.confirmedSends.isEmpty)
  }
}
