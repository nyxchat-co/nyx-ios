import Foundation
import NyxDomain
import NyxFoundation
import NyxPersistence
import NyxProtocol
import NyxTestSupport
import Testing

@testable import NyxData

/// A linked device that gets a chat's messages long after they were sent: they are marked late, and
/// each chat is told of once, quietly.
@Suite(.timeLimit(.minutes(1)))
struct SyncLateRecvTests {
  private static let ours = "did:peer:2.EzMe"
  private static let peer = "did:peer:2.EzAna"
  private static let now: Int64 = 10_000_000
  private static let old = now - 6 * 60 * 1_000

  private let db: TestDatabase
  private let applier: SyncApplier
  private let notices = EffectLog()
  private let documents = EffectLog()
  private let clock = ManualClock(wallMillis: now)

  init() async throws {
    db = try TestDatabase()
    let clock = clock
    let transaction = GRDBTransactionRunner(database: db.database)
    let control = MessageControlRepositoryImpl(
      messageStore: db.messages, conversationStore: db.conversations,
      groupPendingFrameStore: GroupPendingFrameStore(database: db.database),
      contactStore: db.contacts, groupMemberStore: db.groupMembers, transaction: transaction,
      clock: clock)
    let deletion = MessageDeletionRepositoryImpl(
      messageStore: db.messages, attachmentStore: db.attachments,
      conversationStore: db.conversations, groupMemberStore: db.groupMembers,
      outboxStore: MessageControlOutboxStore(database: db.database),
      outgoingAttachments: FakeOutgoingAttachments(), transaction: transaction, clock: clock,
      waitsForOwnDid: { _ in false }, deleteFiles: { _ in }, clearDecrypted: {},
      removePacked: { _ in }, deleteBlobs: { _ in },
      log: RecordingLogSink().log(.persistence))
    let store = SyncStore(database: db.database)
    let outbox = SyncOutbox(
      store: store, devices: db.deviceStore, conversations: db.conversations,
      contacts: db.contacts, wire: ScriptedControlWire(), draw: { $0.lowerBound }, clock: clock)
    let relay = StaleListRelay(
      devices: db.deviceStore, conversations: db.conversations, groupMembers: db.groupMembers,
      outbox: outbox, oweList: { _, _, _ in }, release: { _, _ in true }, clock: clock)
    let messages = db.messages
    let conversations = db.conversations
    let notices = notices
    let documents = documents
    applier = SyncApplier(
      store: store, devices: db.deviceStore, conversations: db.conversations,
      messages: db.messages, contacts: db.contacts, groupMembers: db.groupMembers,
      transaction: transaction, control: control, deletion: deletion,
      effects: SyncEffects(
        readvertise: { _ in },
        inbound: { document in
          documents.add(document)
          let json = try JSONObject(parsing: document)
          let wireId = json.optString("id")
          let from = json.optString("from")
          if try await messages.findBySenderAndWireId(senderDid: from, wireId: wireId) != nil {
            return
          }
          let homes = ["m2": "c2", "m4": "muted", "m5": "hidden"]
          let conversation = homes[String(wireId.prefix(2))] ?? "c1"
          try await messages.insertMessage(
            MessageRecord(
              id: "row-\(wireId)", wireId: wireId, conversationId: conversation, senderId: from,
              content: "hi", timestamp: 1, status: "DELIVERED", type: "TEXT"))
          try await conversations.addMovedMessageActivity(
            conversationId: conversation, unreadCount: 1, timestamp: 1)
        },
        applySettings: { _, _ in }, tellLevel: {}, mainLevelMoved: {},
        members: { _ in },
        readElsewhere: {}, quietNotice: { notices.add("\($0)") }),
      relay: relay, clock: clock)
    try await db.deviceStore.putOwnDevice(
      OwnDeviceRecord(
        id: "main", name: "phone", platform: "android", main: true, linkOurDid: "m-ours",
        linkPeerDid: "m-peer"))
    for (id, isMuted, isHidden) in [
      ("c1", false, false), ("c2", false, false), ("muted", true, false), ("hidden", false, true),
    ] {
      try await db.insert(
        conversationRecord(
          id: id,
          participants: [
            participant(Self.ours, "Me", isCurrentUser: true),
            participant(Self.peer, "Ana", isCurrentUser: false),
          ], isMuted: isMuted, isHidden: isHidden))
    }
  }

  private func recv(
    _ id: String, in conversation: String = "c1", receivedAt: Int64 = old,
    type: DIDCommType = .basicMessage
  ) -> SyncItem {
    .recv(
      conv: conversation, from: Self.peer, receivedAt: receivedAt,
      inner: SyncInner.inner(id: id, type: type.rawValue, body: "hi", createdTime: receivedAt))
  }

  private func apply(_ items: [SyncItem]) async throws {
    try await applier.applySync(
      messageJson: SyncBody.frameOf(items, from: "m-peer", to: "m-ours"))
  }

  private func late(_ document: String) throws -> Bool {
    try JSONObject(parsing: document).optBoolean(InboundMessageJson.fieldLate)
  }

  @Test("a message over five minutes old is marked late, a fresh one is not")
  func marksLateMessages() async throws {
    try await apply([recv("m1"), recv("m3", receivedAt: Self.now - 4 * 60 * 1_000)])

    #expect(try documents.events.map(late) == [true, false])
  }

  @Test("late messages of one frame are told of once, and the same item again not at all")
  func oneQuietNoticeAFrame() async throws {
    let items = (1...200).map { recv("m1-\($0)") } + [recv("m2-1", in: "c2")]

    try await apply(items)
    #expect(notices.events == ["chat"])

    try await apply(items)
    #expect(notices.events == ["chat"])
  }

  @Test("a group call that started long ago is not applied")
  func dropsALateCallStart() async throws {
    try await apply([recv("m1", type: .gcallStart)])
    #expect(documents.events.isEmpty)

    try await apply([recv("m3", receivedAt: Self.now, type: .gcallStart)])
    #expect(documents.events.count == 1)
  }

  @Test("a chat is told of its late messages at most once in a few minutes")
  func oneQuietNoticeAChatInAWhile() async throws {
    try await apply([recv("m1")])
    try await apply([recv("m3")])
    #expect(notices.events == ["chat"])

    try await apply([recv("m2-1", in: "c2")])
    #expect(notices.events == ["chat", "chat"])

    clock.advance(by: .seconds(5 * 60))
    try await apply([recv("m8")])
    #expect(notices.events == ["chat", "chat", "chat"])
  }

  @Test("what the frame says was read, or a muted or hidden chat holds, is not told of")
  func nothingToTell() async throws {
    try await apply([recv("m1"), .read(conv: "c1", until: 1_000)])
    try await apply([recv("m4", in: "muted"), recv("m5", in: "hidden")])
    try await apply([recv("m6", type: .reaction)])
    try await apply([recv("m7", receivedAt: Self.now)])

    #expect(notices.events.isEmpty)
  }
}
