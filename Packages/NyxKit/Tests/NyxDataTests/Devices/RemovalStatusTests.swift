import Foundation
import GRDB
import NyxDomain
import NyxFoundation
import NyxProtocol
import Testing
import os

@testable import NyxData
@testable import NyxPersistence

/// What Linked devices says of removals, and saying afterwards that a removed device was lost.
@Suite(.timeLimit(.minutes(1)))
struct RemovalStatusTests {
  private static let mailbox = "did:mailbox"

  private let storage: TestDatabase
  private let store: DeviceStore
  private let closings: ClosingStore

  init() throws {
    storage = try TestDatabase()
    store = storage.deviceStore
    closings = ClosingStore(database: storage.database)
  }

  private func device(_ id: String, name: String, main: Bool = false) async throws {
    try await store.putOwnDevice(
      OwnDeviceRecord(
        id: id, name: name, platform: "desktop", main: main, linkOurDid: "ours-\(id)",
        linkPeerDid: "theirs-\(id)"))
  }

  private func owe(_ conversation: String, to recipient: String, removal: Int) async throws {
    try await MessageControlOutboxStore(database: storage.database).enqueue(
      MessageControlOutboxRecord(
        kind: "DEVICES", conversationId: conversation, recipientDid: recipient, queuedAt: 1,
        removal: removal))
  }

  private func hold(_ did: String, via: String) async throws {
    try await closings.put(
      DeviceClosingRecord(
        did: did, ownDeviceId: "gone", via: via, sig: FakeCloser.closing(did), account: false,
        link: false))
    try await closings.owe([did], at: OwedCloses.heldBack)
  }

  private func insertMailbox() async throws {
    try await storage.insert(
      conversationRecord(
        id: "box", participants: [participant("did:peer", "Ana", isCurrentUser: false)]))
    try await MailboxStore(database: storage.database).insert(
      MailboxRecord(
        did: Self.mailbox, conversation: "box", wakeKey: Data(repeating: 2, count: 32),
        state: .active))
  }

  @Test("a linked device that answered, gave no closing and said none cannot be cut off")
  func uncuttable() async throws {
    try await device("main", name: "Phone", main: true)
    try await device("pending", name: "")
    try await device("old", name: "Old Mac")
    try await device("gave", name: "Mac")
    try await device("said", name: "Tablet")
    try await closings.put(
      DeviceClosingRecord(
        did: "did:one", ownDeviceId: "gave", via: "did:one", sig: FakeCloser.closing("did:one"),
        account: false, link: false))
    try await store.noteGivesClosings(id: "said")

    #expect(try await store.uncuttableDevices() == ["old"])
    // The word goes with the device: one linked under the same id later has said nothing
    try await store.deleteOwnDevice(id: "said")
    try await device("said", name: "Tablet")
    #expect(try await store.uncuttableDevices() == ["old", "said"])
  }

  @Test("a contact not told of a removal counts once, and blocked and hidden chats never")
  func counted() async throws {
    for (id, hidden) in [("ana", false), ("eve", true), ("bob", false)] {
      try await storage.insert(
        conversationRecord(
          id: id, participants: [participant("did:\(id)", id, isCurrentUser: false)],
          isHidden: hidden))
    }
    try await storage.database.write { db in
      try db.execute(sql: "UPDATE conversations SET blocked = 1 WHERE id = 'bob'")
    }
    try await storage.listDevices("did:ana", ["did:ana-mac"])
    try await owe("ana", to: "did:ana", removal: RemovalTelling.quiet)
    try await owe("ana", to: "did:ana-mac", removal: RemovalTelling.quiet)
    try await owe("eve", to: "did:eve", removal: RemovalTelling.quiet)
    try await owe("bob", to: "did:bob", removal: RemovalTelling.atOnce)

    #expect(try await store.removalsOwed(upTo: RemovalTelling.atOnce) == 1)
    #expect(try await store.removalsOwed(upTo: RemovalTelling.quiet) == 1)
    try await store.tellRemovalsNow()
    #expect(try await store.removalsOwed(upTo: RemovalTelling.quiet) == 0)
    #expect(try await store.removalsOwed(upTo: RemovalTelling.atOnce) == 1)
  }

  @Test("a held closing counts only while its mailbox stands")
  func heldOnAMailbox() async throws {
    try await hold("did:box-pair", via: Self.mailbox)
    #expect(try await !store.holdsClosings(at: OwedCloses.heldBack))

    try await insertMailbox()
    #expect(try await store.holdsClosings(at: OwedCloses.heldBack))

    try await storage.database.write { db in
      try db.execute(sql: "UPDATE mailboxes SET state = 'closed', close_at = 0")
    }
    #expect(try await !store.holdsClosings(at: OwedCloses.heldBack))
  }

  @Test("a removed device said lost afterwards has what is held presented and what waits sent")
  func declaredLost() async throws {
    try await insertMailbox()
    try await hold("did:box-pair", via: Self.mailbox)
    try await owe("box", to: "did:peer", removal: RemovalTelling.quiet)
    let wire = FakeDidCloser()
    let flushed = OSAllocatedUnfairLock(initialState: 0)
    let declare = DeclareLostUseCase(
      store: store, directory: DeviceDirectory(store: store),
      closes: owedCloses(storage, wire: wire, mailboxes: [Self.mailbox], maximum: { true }),
      flush: { flushed.withLock { $0 += 1 } })

    await declare()

    #expect(try await store.removalsOwed(upTo: RemovalTelling.quiet) == 0)
    #expect(try await closings.chosen() == ["gone"])
    #expect(flushed.withLock { $0 } == 1)
    // At Maximum a closing on a mailbox goes on that mailbox's link
    await owedCloses(storage, wire: wire, mailboxes: [Self.mailbox], maximum: { true })
      .run(onLink: Self.mailbox)
    #expect(wire.frames == [.init(dids: ["did:box-pair"], mailbox: Self.mailbox)])
  }
}
