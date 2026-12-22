import GRDB
import NyxTestSupport
import Testing

@testable import NyxPersistence

/// `PendingInvitationStore` on a real SQLCipher database: nyx-android's `PendingInvitationDao`.
/// An incoming connection INVITE is a row keyed by its nonce and its sender, so two scans of one
/// QR code from different senders are two rows, and a repeat of one is ignored.
@Suite(.timeLimit(.minutes(1)))
struct PendingInvitationStoreTests {
  private let storage: StoreDatabase
  private let invitations: PendingInvitationStore

  init() throws {
    storage = try StoreDatabase()
    invitations = storage.pendingInvitations
  }

  private func invitation(
    _ inviteId: String = "nonce-1", sender: String = "did:peer:2.Alice", receivedAt: Int64 = 1_000
  ) -> PendingInvitationRecord {
    PendingInvitationRecord(
      inviteId: inviteId, senderDid: sender, senderName: "Alice", receiverDid: "did:peer:2.Me",
      receivedAt: receivedAt)
  }

  @Test("an invitation stored twice is one row, and the first keeps its place")
  func storedOnce() async throws {
    let first = try await invitations.insert(invitation(receivedAt: 1_000))
    let repeated = try await invitations.insert(invitation(receivedAt: 9_000))

    #expect(first != -1)
    #expect(repeated == -1)
    #expect(
      try await invitations.get(inviteId: "nonce-1", senderDid: "did:peer:2.Alice")?.receivedAt
        == 1_000)
  }

  @Test("one nonce scanned by two senders is two invitations")
  func keyedByNonceAndSender() async throws {
    _ = try await invitations.insert(invitation(sender: "did:peer:2.Alice"))
    _ = try await invitations.insert(invitation(sender: "did:peer:2.Mallory"))

    var iterator = invitations.observeAll().makeAsyncIterator()
    let rows = try #require(try await iterator.next())

    #expect(rows.count == 2)
  }

  @Test("deleting one answer leaves the other sender's invitation of the same nonce")
  func deleteIsPerSender() async throws {
    _ = try await invitations.insert(invitation(sender: "did:peer:2.Alice"))
    _ = try await invitations.insert(invitation(sender: "did:peer:2.Mallory"))

    let deleted = try await invitations.delete(inviteId: "nonce-1", senderDid: "did:peer:2.Alice")

    #expect(deleted == 1)
    #expect(try await invitations.get(inviteId: "nonce-1", senderDid: "did:peer:2.Mallory") != nil)
  }

  @Test("an accepted nonce removes every scan of it")
  func deleteByInviteId() async throws {
    _ = try await invitations.insert(invitation("nonce-1", sender: "did:peer:2.Alice"))
    _ = try await invitations.insert(invitation("nonce-1", sender: "did:peer:2.Mallory"))
    _ = try await invitations.insert(invitation("nonce-2", sender: "did:peer:2.Alice"))

    #expect(try await invitations.deleteByInviteId("nonce-1") == 2)
    #expect(try await invitations.get(inviteId: "nonce-2", senderDid: "did:peer:2.Alice") != nil)
  }

  @Test("the invitations come oldest first, read again on each change")
  func observedOldestFirst() async throws {
    _ = try await invitations.insert(invitation("nonce-1", receivedAt: 1_000))
    _ = try await invitations.insert(invitation("nonce-2", receivedAt: 500))

    var iterator = invitations.observeAll().makeAsyncIterator()
    let first = try #require(try await iterator.next())
    #expect(first.map(\.inviteId) == ["nonce-2", "nonce-1"])

    _ = try await invitations.delete(inviteId: "nonce-2", senderDid: "did:peer:2.Alice")
    let second = try #require(try await iterator.next())
    #expect(second.map(\.inviteId) == ["nonce-1"])
  }

  @Test("the prune drops invitations received strictly before the cutoff")
  func pruneBeforeCutoff() async throws {
    _ = try await invitations.insert(invitation("old", receivedAt: 100))
    _ = try await invitations.insert(invitation("edge", receivedAt: 200))

    #expect(try await invitations.deleteReceivedBefore(200) == 1)
    #expect(try await invitations.get(inviteId: "edge", senderDid: "did:peer:2.Alice") != nil)
  }
}
