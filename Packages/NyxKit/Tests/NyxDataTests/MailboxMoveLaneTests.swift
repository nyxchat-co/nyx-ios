import Foundation
import NyxDomain
import NyxPersistence
import NyxProtocol
import NyxTestSupport
import Testing

@testable import NyxAttachments
@testable import NyxData

/// A chat that moves to a mailbox leaves the main lane at the move: until the peer answers on the
/// new DID its items stay on the old one, and from then on nothing of it goes the main way.
@Suite(.timeLimit(.minutes(1)))
struct MailboxMoveLaneTests {
  static let chat = "chat-1"
  static let oldDid = "did:peer:2.EzOld"
  static let newDid = "did:peer:2.EzNew"
  static let peer = "did:peer:2.EzPeer"

  let db: TestDatabase

  init() async throws {
    db = try TestDatabase()
    try await db.insert(
      conversationRecord(
        id: Self.chat,
        participants: [
          participant(Self.oldDid, "", isCurrentUser: true),
          participant(Self.peer, "Ana", isCurrentUser: false),
        ]))
    try await db.store(message("m-1", in: Self.chat, from: Self.oldDid))
  }

  private var mailboxes: MailboxStore { MailboxStore(database: db.database) }

  private var transfers: TransferStore {
    TransferStore(
      attachmentStore: AttachmentStore(database: db.database), messageStore: db.messages,
      mailboxStore: mailboxes, deviceStore: nil,
      transaction: GRDBTransactionRunner(database: db.database), atMaximum: { false })
  }

  @Test("a queued message changes lane when its chat moves, and not before the peer answered")
  func queuedItemsFollowTheMove() async throws {
    #expect(try await transfers.laneOf("m-1") == .main)

    try await mailboxes.insert(
      MailboxRecord(did: Self.newDid, wakeKey: Data(repeating: 1, count: 32)))
    try await mailboxes.bindRotation(did: Self.newDid, conversation: Self.chat, oldDid: Self.oldDid)
    // The rebind is out, but the chat still speaks from the old DID
    #expect(try await transfers.laneOf("m-1") == .main)

    try await mailboxes.confirmRotation(did: Self.newDid, closeOldAt: 1, confirmedAt: 1)
    #expect(try await transfers.laneOf("m-1") == .whistle)
  }
}
