import Foundation
import NyxDomain
import NyxPersistence
import NyxProtocol
import NyxTestSupport
import Testing

@testable import NyxData

/// Which socket a pay mark goes on: a mailbox's, the main one for a chat that runs there, and no
/// socket at all for a DID nothing of ours names, so a mark never falls back to the main socket.
@Suite(.timeLimit(.minutes(1)))
struct MailboxMarkSocketTests {
  static let mailboxChat = "chat-mailbox"
  static let mainChat = "chat-main"
  static let mailbox = "did:peer:2.EzMailbox"
  static let mailboxPeer = "did:peer:2.EzMailboxPeer"
  static let mainOurs = "did:peer:2.EzMainOurs"
  static let mainPeer = "did:peer:2.EzMainPeer"

  let db: TestDatabase

  init() async throws {
    db = try TestDatabase()
    try await db.insert(
      conversationRecord(
        id: Self.mailboxChat,
        participants: [
          participant(Self.mailbox, "", isCurrentUser: true),
          participant(Self.mailboxPeer, "Ana", isCurrentUser: false),
        ]),
      conversationRecord(
        id: Self.mainChat,
        participants: [
          participant(Self.mainOurs, "", isCurrentUser: true),
          participant(Self.mainPeer, "Boris", isCurrentUser: false),
        ]))
    try await mailboxes.insert(
      MailboxRecord(
        did: Self.mailbox, conversation: Self.mailboxChat, wakeKey: Data(repeating: 1, count: 32),
        state: .active))
  }

  private var mailboxes: MailboxStore { MailboxStore(database: db.database) }

  private var repository: MailboxRepositoryImpl {
    MailboxRepositoryImpl(
      store: mailboxes, conversationStore: db.conversations, groupMemberStore: db.groupMembers,
      devices: db.devices, messages: { fatalError("not used") })
  }

  @Test("a mailbox's own DID and its peer's are on that mailbox")
  func mailboxAndPeer() async throws {
    #expect(try await repository.socket(ofMarkOn: Self.mailbox) == .mailbox(Self.mailbox))
    #expect(try await repository.socket(ofMarkOn: Self.mailboxPeer) == .mailbox(Self.mailbox))
  }

  @Test(
    "a linked device gives the peer that may ring as it stands, and no change of it until asked again"
  )
  func linkedDeviceHoldsBackABlock() async throws {
    var onMain = repository.callPeers(mailboxDid: Self.mailbox).makeAsyncIterator()
    #expect(await onMain.next() == .some(Self.mailboxPeer))
    try await db.conversations.setBlocked(conversationId: Self.mailboxChat, blocked: true)
    #expect(await onMain.next() == .some(nil))
    try await db.conversations.setBlocked(conversationId: Self.mailboxChat, blocked: false)

    try await db.deviceStore.putOwnDevice(
      OwnDeviceRecord(
        id: "main", name: "Phone", platform: "ios", main: true, linkOurDid: "did:peer:2.l1",
        linkPeerDid: "did:peer:2.l2"))
    var linked = repository.callPeers(mailboxDid: Self.mailbox).makeAsyncIterator()
    #expect(await linked.next() == .some(Self.mailboxPeer))
    try await db.conversations.setBlocked(conversationId: Self.mailboxChat, blocked: true)
    #expect(await linked.next() == .none)

    // The next link-up asks again
    var again = repository.callPeers(mailboxDid: Self.mailbox).makeAsyncIterator()
    #expect(await again.next() == .some(nil))
  }

  @Test("the DIDs of a chat on the main account are on the main socket")
  func mainChat() async throws {
    #expect(try await repository.socket(ofMarkOn: Self.mainPeer) == .main)
    #expect(try await repository.socket(ofMarkOn: Self.mainOurs) == .main)
  }

  @Test("a DID whose chat is gone has no socket")
  func deletedChat() async throws {
    try await db.conversations.deleteConversationById(Self.mailboxChat)

    #expect(try await repository.socket(ofMarkOn: Self.mailboxPeer) == .unknown)
  }

  @Test("a closed mailbox and its peer have no socket, and are not sent to the main one")
  func closedMailbox() async throws {
    try await mailboxes.close(did: Self.mailbox)

    #expect(try await repository.socket(ofMarkOn: Self.mailbox) == .unknown)
    #expect(try await repository.socket(ofMarkOn: Self.mailboxPeer) == .unknown)
  }

  @Test("a DID nothing of ours names has no socket")
  func unknownDid() async throws {
    #expect(try await repository.socket(ofMarkOn: "did:peer:2.EzStranger") == .unknown)
  }

  @Test("the sweep dials a closed mailbox only while a frame is still queued from it")
  func sweepDialsAClosedMailboxWithAQueuedFrame() async throws {
    try await mailboxes.scheduleClose(did: Self.mailbox, at: 1_000)
    #expect(try await repository.activities().isEmpty)

    try await ChatDeleteOutboxStore(database: db.database).enqueue(
      ChatDeleteOutboxRecord(ourDid: Self.mailbox, peerDid: Self.mailboxPeer, queuedAt: 0))
    #expect(try await repository.activities().map(\.did) == [Self.mailbox])
  }

  @Test("a blocked contact's wake key is muted for good, and ownDids names every chat's own DID")
  func blockedMutesTheKeyAndOwnDidsAreListed() async throws {
    var blocked = conversationRecord(
      id: "chat-blocked",
      participants: [
        participant("did:peer:2.EzBlockedOurs", "", isCurrentUser: true),
        participant("did:peer:2.EzBlockedPeer", "Cika", isCurrentUser: false),
      ])
    blocked.blocked = true
    try await db.insert(blocked)
    try await mailboxes.insert(
      MailboxRecord(
        did: "did:peer:2.EzBlockedOurs", conversation: "chat-blocked",
        wakeKey: Data(repeating: 2, count: 32), state: .active))

    var rows: [(key: Data, mutedUntilMs: Int64)] = []
    for try await value in mailboxes.observeWakeKeys() {
      rows = value
      break
    }

    #expect(rows.first { $0.key == Data(repeating: 2, count: 32) }?.mutedUntilMs == Int64.max)
    #expect(rows.first { $0.key == Data(repeating: 1, count: 32) }?.mutedUntilMs == 0)
    #expect(try await repository.ownDids().isSuperset(of: [Self.mailbox, Self.mainOurs]))
  }
}
