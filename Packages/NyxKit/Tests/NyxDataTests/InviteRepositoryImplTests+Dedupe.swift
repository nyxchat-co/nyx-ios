import Foundation
import NyxFoundation
import NyxProtocol
import NyxTestSupport
import Testing

@testable import NyxData
@testable import NyxDomain

/// The tests of `InviteRepositoryImplTests` on the open recognition slot of a QR code and on a
/// `contact-merge` that came before the accept finished.
extension InviteRepositoryImplTests {
  @Test("a new QR code drops the open slot of the QR code shown before it")
  func newQrCodeDropsTheShownOnesSlot() async throws {
    let repository = harness.repository()

    _ = await repository.generateInviteLink(contactName: "Sara")
    let first = try #require(harness.slotDirectory.openSlots.keys.first)
    _ = await repository.generateInviteLink(contactName: "Sara")

    #expect(harness.slotDirectory.dropped == [first])
    #expect(harness.slotDirectory.openSlots.count == 1)
    #expect(harness.slotDirectory.openSlots[first] == nil)
  }

  @Test("a contact-merge is kept on the record of the accept it names, and on no other")
  func mergeIsKeptOnItsAccept() async throws {
    harness.store[Fixture.nonce] = Fixture.recordWithAccept()
    harness.store.index((Fixture.nonce, Fixture.now))
    let repository = harness.repository()

    #expect(
      await !repository.parkMerge(
        ourDid: Fixture.myDid, peerDid: "did:peer:2.Other", oldChatId: "old", mends: true))
    #expect(
      await !repository.parkMerge(
        ourDid: "did:peer:2.Other", peerDid: Fixture.contactDid, oldChatId: "old", mends: true))
    #expect(
      await repository.parkMerge(
        ourDid: Fixture.myDid, peerDid: Fixture.contactDid, oldChatId: "old", mends: true))

    let record = try JSONObject(parsing: try #require(harness.store[Fixture.nonce]))
    #expect(record.optString("merge_into") == "old")
    #expect(record.optBoolean("merge_mends", fallback: false))
  }

  @Test("an accept folds the chat into the one a merge named before it was active")
  func acceptFoldsTheParkedMerge() async throws {
    var record = try JSONObject(parsing: Fixture.storedRecord())
    record.put("merge_into", "old-chat")
    record.put("merge_mends", true)
    harness.store[Fixture.nonce] = record.serialized() ?? ""

    let result = try await harness.repository().acceptInvitation(Fixture.acceptRequest())

    #expect(result == .success(conversationId: "old-chat"))
    #expect(
      harness.contactVerification.calls.contains { call in
        if case .foldInto(_, "old-chat", mends: true) = call { true } else { false }
      })
  }
}
