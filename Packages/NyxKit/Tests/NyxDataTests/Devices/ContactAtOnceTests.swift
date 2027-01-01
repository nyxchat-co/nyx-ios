import Foundation
import NyxDomain
import NyxFoundation
import NyxPersistence
import NyxProtocol
import NyxTestSupport
import Testing

@testable import NyxData

/// A chat made or ended after linking, told to the linked devices at once, and what a device that
/// still waits for its snapshot is owed.
@Suite(.timeLimit(.minutes(1)))
struct ContactAtOnceTests {
  private let db: TestDatabase
  private let wire = ScriptedControlWire()
  private let store: SyncStore
  private let timer = TestClock()

  init() throws {
    db = try TestDatabase()
    store = SyncStore(database: db.database)
  }

  /// At Maximum the link pair is a mailbox of each end, and a chat has mailboxes of its own.
  private struct Maximum: SyncRoutes {
    var chatPair: (our: String, peer: String)?

    func isIsolated(_ ourDid: String) async -> Bool { true }
    func isMailbox(_ ourDid: String) async -> Bool { true }
    func isolatedDid(ofConversation conversationId: String) async throws -> String? { nil }
    func perConversation() async -> Bool { true }
    func pair(of device: OwnDeviceRecord, conversationId: String) async throws -> (
      our: String, peer: String
    )? { chatPair }
    func conversation(from: String, to: String) async -> String? { nil }
    func conversation(ofPeer peerDid: String) async -> String? { nil }
  }

  /// A chat's rows, as its status is.
  private struct Rows: ContactRowSource {
    let conversations: ConversationStore

    func contactRow(of conversationId: String) async -> ContactRow? {
      let record = try? await conversations.getConversationById(conversationId)
      return ContactRow(
        conv: conversationId, kind: ContactRow.direct, name: record?.status ?? "", data: [])
    }
    func file(_ rows: [ContactRow], fromMain: Bool) async -> [String] { [] }
  }

  private func outbox(
    maximum: Bool = false, chatPair: (our: String, peer: String)? = nil
  ) -> SyncOutbox {
    SyncOutbox(
      store: store, devices: db.deviceStore, conversations: db.conversations,
      contacts: db.contacts, wire: wire, draw: { $0.lowerBound },
      routes: maximum ? Maximum(chatPair: chatPair) : LinkPairSyncRoutes(),
      clock: ManualClock(wallMillis: 1_000), sleeper: timer)
  }

  private func contacts(
    _ outbox: SyncOutbox,
    isMailbox: @escaping OwnDeviceLists.IsMailbox = { _ in false }
  ) -> ContactSync {
    ContactSync(
      store: db.deviceStore, directory: db.devices,
      source: Rows(conversations: db.conversations),
      roots: OwnRoots(conversations: db.conversations, groupMembers: db.groupMembers),
      outbox: outbox, isMailbox: isMailbox)
  }

  private func link(_ id: String, platform: String = "desktop", name: String = "Other")
    async throws
  {
    try await db.deviceStore.putOwnDevice(
      OwnDeviceRecord(
        id: id, name: name, platform: platform, main: false, linkOurDid: "our-\(id)",
        linkPeerDid: "peer-\(id)"))
  }

  private func chat(_ id: String, status: ConversationStatus = .active) async throws {
    try await db.insert(
      conversationRecord(
        id: id, status: status,
        participants: [
          participant("did:me-\(id)", "Me", isCurrentUser: true),
          participant("did:ana-\(id)", "Ana", isCurrentUser: false),
        ]))
  }

  private func queued(_ device: String) async throws -> [String] {
    try await store.pending(deviceId: device).map(\.body)
  }

  @Test(
    "a new chat leaves in a moment below Maximum, and at Maximum only at the link pair's turn",
    arguments: [false, true])
  func newChat(maximum: Bool) async throws {
    try await link("pc")
    try await chat("c1")
    let outbox = outbox(maximum: maximum)

    await contacts(outbox).contactActive(conversationId: "c1")

    if maximum {
      #expect(timer.sleeperCount == 0)
      #expect(wire.sent.isEmpty)
      #expect(try await queued("pc").count == 1)
    } else {
      #expect(await timer.waitForSleepers(1))
      timer.advance(by: SyncOutbox.flushDebounce)
      #expect(await waitUntil { wire.sent.count == 1 })
    }
  }

  @Test(
    "a chat on a mailbox is told to no device whose pair is none or cannot be read",
    arguments: [false, true])
  func mailboxChat(unreadable: Bool) async throws {
    struct Unread: Error {}
    try await link("pc")
    try await link("phone", platform: "ios")
    try await chat("c1")
    try await chat("c2")
    let sync = contacts(outbox(maximum: true)) { did in
      if unreadable && did == "our-pc" { throw Unread() }
      return did == "did:me-c1" || did == "our-phone"
    }

    await sync.contactActive(conversationId: "c1")
    #expect(try await queued("pc").isEmpty)
    #expect(try await queued("phone").count == 1)

    // A chat that is on no mailbox goes to both, as before
    await sync.contactActive(conversationId: "c2")
    #expect(try await queued("pc").count == 1)
    #expect(try await queued("phone").count == 2)
  }

  @Test("at Maximum a removal writes the pair of the removed device and no other")
  func removalWritesOnePair() async throws {
    try await link("pc")
    try await link("phone", platform: "ios")
    try await chat("c1")
    for device in ["pc", "phone"] {
      try await db.deviceStore.putThisDevice(
        DeviceRecord(
          rootDid: "did:me-c1", deviceDid: "did:d-\(device)", ik: Data(repeating: 1, count: 32),
          ownerDeviceId: device))
    }
    let outbox = outbox(maximum: true)
    // Owed to the other one already: it waits for that pair's own turn
    await outbox.queueFor(
      deviceId: "phone",
      items: LinkItems.lists(
        chunked: OwnLists(lists: [OwnList(root: "did:me-old", blob: Data([1]))], spares: [])),
      send: .later)

    let transport = FakeDeviceLinkTransport()
    let outcome = await unlinkUseCase(storage: db, outbox: outbox, transport: transport)("pc")

    #expect(outcome == .removed)
    #expect(transport.sentEnvelopes.count == 1 && transport.retired == ["peer-pc"])
    #expect(wire.sent.isEmpty)
    #expect(try await queued("phone").count == 2)
  }

  @Test("a chat that waits for its answer goes to a computer alone, and again once it is active")
  func waitingChat() async throws {
    try await link("pc")
    try await link("phone", platform: "ios")
    try await chat("c1", status: .pending)
    let sync = contacts(outbox(maximum: true))

    await sync.contactWaiting(ownDid: "did:me-c1")
    #expect(try await queued("pc").count == 1)
    #expect(try await queued("phone").isEmpty)

    try await db.conversations.updateStatus(
      conversationId: "c1", status: ConversationStatus.active.rawValue)
    await sync.contactActive(conversationId: "c1")

    #expect(try await queued("pc").count == 2)
    #expect(try await queued("phone").count == 1)
  }

  @Test(
    "a waiting chat that ended is taken off the computers that were told of it, over the link pair",
    arguments: [false, true])
  func endedWaitingChat(maximum: Bool) async throws {
    try await link("pc")
    try await link("phone", platform: "ios")
    try await chat("c1", status: .pending)
    let outbox = outbox(maximum: maximum)
    await contacts(outbox).contactWaiting(ownDid: "did:me-c1")

    try await db.conversations.deleteConversationById("c1")
    await outbox.chatEnded(conversationId: "c1", moved: false)

    let rows = try await queued("pc")
    #expect(rows.count == 1 && rows.first?.contains("chat-delete") == true)
    #expect(try await queued("phone").isEmpty)

    await outbox.flush()
    #expect(wire.sent.isEmpty == maximum, "the link pair's mailbox is no part of a connect")
    await outbox.flush(mailbox: "our-pc", authenticatedAt: 2_000)
    #expect(wire.sent.map(\.from) == ["our-pc"])
    #expect(wire.sent.map(\.to) == ["peer-pc"])
  }

  @Test(
    "a folded chat the computer may hold messages in stays there",
    arguments: [(false, true), (true, false)])
  func foldedChat(moved: Bool, deleted: Bool) async throws {
    try await link("pc")
    try await chat("c1")
    let outbox = outbox(maximum: true)
    await contacts(outbox).contactActive(conversationId: "c1")

    await outbox.chatEnded(conversationId: "c1", moved: moved)

    #expect(try await queued("pc").contains { $0.contains("chat-delete") } == deleted)
    #expect(try await queued("pc").count == (deleted ? 1 : 0))
  }

  @Test("a chat that ended after its rows were read is not queued")
  func goneChat() async throws {
    try await link("pc")

    await contacts(outbox(maximum: true)).contactActive(conversationId: "gone")

    #expect(try await queued("pc").isEmpty)
  }

  @Test("a device that has not answered yet gets a new chat with its snapshot")
  func unansweredDevice() async throws {
    try await link("new", name: "")
    try await chat("c1")

    await contacts(outbox(maximum: true)).contactActive(conversationId: "c1")

    #expect(try await queued("new").isEmpty)
  }

  @Test("what is said in the chats waits for the snapshot and the chats made meanwhile")
  func behindTheSnapshot() async throws {
    try await link("d1", platform: "ios")
    try await chat("c1")
    try await chat("c2")
    let outbox = outbox()
    let sync = contacts(outbox)
    await outbox.snapshotBegins(deviceId: "d1")
    await sync.contactActive(conversationId: "c2")
    await outbox.sent(
      conversationId: "c1",
      inner:
        #"{"id":"m1","type":"https://didcomm.org/basicmessage/2.0/message","body":"{}","created_time":5}"#
    )
    await outbox.flush()
    #expect(wire.sent.isEmpty)

    let chunks = SnapshotChunker.split(id: "s", archive: Data(count: 10))
    let rows = Rows(conversations: db.conversations)
    let queued = await outbox.queueSnapshot(
      deviceId: "d1", items: chunks.map { LinkItems.snapshot($0) },
      contact: { await rows.contactRow(of: $0).map { LinkItems.contact([$0]) } }, onQueued: {})

    #expect(queued)
    #expect(await waitUntil { wire.sent.contains { $0.envelope.contains("basicmessage") } })
    let frame = wire.sent.map(\.envelope).joined()
    let snapshot = try #require(frame.range(of: #""snapshot""#))
    let contact = try #require(frame.range(of: #""contact""#))
    let message = try #require(frame.range(of: "basicmessage"))
    #expect(snapshot.lowerBound < contact.lowerBound)
    #expect(contact.lowerBound < message.lowerBound)
  }

  @Test("at Maximum a chat's own mailbox waits for the snapshot too", arguments: ["", "Other"])
  func mailboxBehindTheSnapshot(name: String) async throws {
    try await link("d1", platform: "ios", name: name)
    try await chat("c1")
    let outbox = outbox(maximum: true, chatPair: ("mb-our", "mb-peer"))
    await outbox.queueFor(
      deviceId: "d1",
      items: [
        .sent(
          conv: "c1",
          inner: try JSONObject(
            parsing:
              #"{"id":"m1","type":"https://didcomm.org/basicmessage/2.0/message","body":"{}","created_time":5}"#
          ))
      ], send: .later)

    await outbox.flush(mailbox: "mb-our", authenticatedAt: 2_000)

    // A device with no name has not answered the link, so it has no chat yet
    #expect(wire.sent.count == (name.isEmpty ? 0 : 1))
  }

  @Test("at Maximum a note on the link pair waits for the snapshot that brings its chat")
  func noteBehindTheSnapshot() async throws {
    try await link("d1", platform: "ios")
    try await db.conversations.insertConversation(
      ConversationMapper.toEntity(.noteToSelf(id: "note-1", updatedAt: 1)))
    let outbox = outbox(maximum: true)
    let chunks = SnapshotChunker.split(id: "s", archive: Data(count: 10))
    await outbox.queueFor(
      deviceId: "d1", items: chunks.map { LinkItems.snapshot($0) }, send: .later)

    await outbox.sent(
      conversationId: "note-1",
      inner:
        #"{"id":"m1","type":"https://didcomm.org/basicmessage/2.0/message","body":"{}","created_time":5}"#
    )

    #expect(await waitUntil { !wire.sent.isEmpty })
    #expect(wire.sent.first?.envelope.contains("basicmessage") == false)
  }
}
