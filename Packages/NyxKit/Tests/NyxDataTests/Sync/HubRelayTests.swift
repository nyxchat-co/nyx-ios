import Foundation
import NyxDomain
import NyxFoundation
import NyxPersistence
import NyxProtocol
import NyxTestSupport
import Testing
import os

@testable import NyxData
@testable import NyxPersistence

/// The main device between two linked ones: d1, whose items arrive, and d2, which hears of them.
@Suite(.timeLimit(.minutes(1)))
struct HubRelayTests {
  private static let chat = "c1"
  private static let ours = "did:peer:2.EzOurs"
  private static let peer = "did:peer:2.EzPeer"
  private static let root = "did:mb:c1-root"
  private static let inChat = "did:mb:c1-d1"

  /// Each chat goes on mailboxes of its own: `root` is ours in it, each device has one to it.
  private struct Isolated: SyncRoutes {
    func perConversation() async -> Bool { true }
    func isIsolated(_ ourDid: String) async -> Bool { ourDid.hasPrefix("did:mb:") }
    func isMailbox(_ ourDid: String) async -> Bool { ourDid.hasPrefix("did:mb:") }
    func isolatedDid(ofConversation conversationId: String) async throws -> String? { root }
    func pair(of device: OwnDeviceRecord, conversationId: String) async throws -> (
      our: String, peer: String
    )? { (root, "did:mb:c1-\(device.id)") }
    func conversation(from: String, to: String) async throws -> String? {
      from == root && to == root ? chat : nil
    }
    func conversation(ofPeer peerDid: String) async -> String? { nil }
  }

  private let db: TestDatabase
  private let store: SyncStore
  private let wire = ScriptedControlWire()
  private let clock = ManualClock(wallMillis: 10_000)
  /// Set to fail the delete of a chat, as a lock in the middle of it would.
  private let deleteFails = OSAllocatedUnfairLock(initialState: false)
  /// Set to fail the takeover of a level.
  private let levelFails = OSAllocatedUnfairLock(initialState: false)

  init() async throws {
    db = try TestDatabase()
    store = SyncStore(database: db.database)
    for id in ["d1", "d2"] {
      try await db.deviceStore.putOwnDevice(
        OwnDeviceRecord(
          id: id, name: id, platform: "ios", main: false, linkOurDid: "ours-\(id)",
          linkPeerDid: "link-\(id)"))
    }
    try await db.insert(
      conversationRecord(
        id: Self.chat,
        participants: [
          participant(Self.ours, "Me", isCurrentUser: true),
          participant(Self.peer, "Ana", isCurrentUser: false),
        ]))
  }

  private func outbox(_ routes: any SyncRoutes = LinkPairSyncRoutes()) -> SyncOutbox {
    SyncOutbox(
      store: store, devices: db.deviceStore, conversations: db.conversations,
      contacts: db.contacts, wire: wire, draw: { $0.lowerBound }, routes: routes, clock: clock)
  }

  private func applier(
    _ outbox: SyncOutbox, routes: any SyncRoutes = LinkPairSyncRoutes()
  ) -> SyncApplier {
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
    let relay = StaleListRelay(
      devices: db.deviceStore, conversations: db.conversations, groupMembers: db.groupMembers,
      outbox: outbox, oweList: { _, _, _ in }, release: { _, _ in }, clock: clock)
    let fails = deleteFails
    let untaken = levelFails
    let account = ControlOutboxRepositoryImpl(
      conversationStore: db.conversations, messageStore: db.messages,
      outboxStore: MessageControlOutboxStore(database: db.database),
      groupMemberStore: db.groupMembers, accountStore: db.account,
      chatDeletes: db.chatDeleteOutbox, transaction: transaction, wire: wire,
      removePacked: { _ in }, clock: clock, log: RecordingLogSink().log(.chat))
    return SyncApplier(
      store: store, devices: db.deviceStore, conversations: db.conversations,
      messages: db.messages, contacts: db.contacts, groupMembers: db.groupMembers,
      transaction: transaction, control: control, deletion: deletion,
      effects: SyncEffects(
        readvertise: { _ in }, inbound: { _ in },
        applySettings: { _, level in
          if level != nil && untaken.withLock({ $0 }) { throw CancellationError() }
        },
        tellLevel: {},
        deleteChat: { _ in
          if fails.withLock({ $0 }) { throw CancellationError() }
        },
        noteToSelf: { "note-1" }, quietNotice: { _ in },
        passOn: { try await outbox.passOn($0, from: $1) },
        takeName: { name, rev in
          try await outbox.takeName(name, in: transaction) {
            try await account.takeDisplayName(name, rev: rev)
          }
        }),
      relay: relay, routes: routes, clock: clock)
  }

  private func fromD1(_ applier: SyncApplier, _ items: [SyncItem]) async throws {
    try await applier.applySync(
      messageJson: SyncBody.frameOf(items, from: "link-d1", to: "ours-d1"))
  }

  private func sent(
    _ id: String, _ type: DIDCommType = .basicMessage, conv: String = chat, body: String = "hi"
  ) -> SyncItem {
    .sent(
      conv: conv,
      inner: SyncInner.inner(id: id, type: type.rawValue, body: body, createdTime: 5_000))
  }

  private func state(_ rev: Int64, pinned: Bool = true) -> SyncItem {
    .conv(SyncConversationState(conv: Self.chat, rev: rev, pinned: pinned, nickname: "Ana"))
  }

  private func owed(_ device: String) async throws -> [SyncItem] {
    try await store.pending(deviceId: device).compactMap {
      SyncItem.decode(try JSONObject(parsing: $0.body))
    }
  }

  private func ids(_ device: String) async throws -> [String] {
    try await owed(device).compactMap { $0.sentParts?.inner.optString("id") }
  }

  @Test(
    "what one linked device does reaches the other through the main one, once, and never goes back")
  func passedOn() async throws {
    let items: [SyncItem] = [
      sent("m1"), .read(conv: Self.chat, until: 5, ids: ["w1"]), state(100),
      .localDelete(conv: Self.chat, ids: ["w2"]),
      .settings(SyncSettingsState(rev: 7, name: "Ana", level: "medium")),
    ]
    let applier = applier(outbox())

    try await fromD1(applier, items)
    try await fromD1(applier, items)

    // The name alone goes on: the level a linked device hears is the main one's
    var passed = items
    passed[4] = .settings(SyncSettingsState(rev: 7, name: "Ana"))
    #expect(try await owed("d2") == passed)
    #expect(try await owed("d1").isEmpty)
    #expect(wire.sent.isEmpty)
  }

  @Test("what the main device did not take is not passed on, nor what has a path of its own")
  func notPassedOn() async throws {
    let applier = applier(outbox())
    try await fromD1(applier, [state(100)])
    try await store.clear(deviceId: "d2")

    try await fromD1(
      applier,
      [
        state(99, pinned: false), sent("m1", conv: "c9"), .read(conv: "c9", until: 5, ids: []),
        .localDelete(conv: "c9", ids: ["w1"]),
        .conv(SyncConversationState(conv: "c9", rev: 100)),
        sent("m2", .groupMembers, body: #"{"group_id":"c1"}"#),
        sent("m3", .groupLeave, body: #"{"group_id":"c1","erase":false}"#),
      ])

    #expect(try await owed("d2").isEmpty)
  }

  @Test("a chat a linked device deleted is queued for the others before it is erased")
  func chatDelete() async throws {
    let applier = applier(outbox())
    deleteFails.withLock { $0 = true }

    await #expect(throws: CancellationError.self) {
      try await fromD1(applier, [sent("m1", .chatDelete, body: "{}")])
    }

    #expect(try await ids("d2") == ["m1"])
  }

  @Test("a chat that goes takes what was passed on about it, but not its delete")
  func goneChat() async throws {
    let applier = applier(outbox())
    try await fromD1(
      applier,
      [
        sent("m1"), .read(conv: Self.chat, until: 5, ids: []), state(100),
        .localDelete(conv: Self.chat, ids: ["w2"]), sent("m2", .chatDelete, body: "{}"),
      ])

    try await db.messages.deleteMessagesForConversation(Self.chat)

    #expect(try await owed("d2").count == 1)
    #expect(try await ids("d2") == ["m2"])
  }

  @Test("nothing of a whistle is told to another device")
  func whistle() async throws {
    try await db.insert(
      conversationRecord(
        id: "w1", type: .whistle,
        participants: [participant(Self.ours, "Me", isCurrentUser: true)]))
    let outbox = outbox()

    await outbox.conversationChanged("w1")
    await outbox.read(conversationId: "w1", until: 5, wireIds: ["x"])
    await outbox.localDelete(conversationId: "w1", wireIds: ["x"])

    #expect(try await store.devicesWaiting().isEmpty)
  }

  @Test("only so much passed on from linked devices waits for one device, the newest")
  func bounded() async throws {
    let row = """
      INSERT INTO sync_outbox (device_id, kind, conversation_id, body, queued_at)
      """
    try await db.execute(
      row
        + #" VALUES ('d2', 'local-delete', 'c1', '{"t":"local-delete","conv":"c1","ids":["own"]}', 10000)"#
    )
    try await db.execute(
      """
      WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < \(SyncOutbox.maxRelayed)) \
      \(row) SELECT 'd2', 'local-delete', 'c1', \
      '{"t":"local-delete","conv":"c1","ids":["old' || i || '"],"relayed":1}', 10000 FROM n
      """)

    try await fromD1(applier(outbox()), [.localDelete(conv: Self.chat, ids: ["new"])])

    let waiting = try await owed("d2").compactMap { item -> String? in
      guard case .localDelete(_, let ids) = item else { return nil }
      return ids.first
    }
    #expect(waiting.count == SyncOutbox.maxRelayed + 1)
    #expect(Array(waiting.prefix(2)) == ["own", "old2"])
    #expect(waiting.last == "new")
  }

  @Test("behind a frame that arrived on a held pair below Maximum nothing passed on leaves")
  func noEcho() async throws {
    let outbox = outbox()
    try await fromD1(applier(outbox), [sent("m1")])
    _ = await outbox.queueFor(
      deviceId: "d2", items: [LinkItems.bare(.unlink)], send: .later)

    await MailboxReach.$current.withValue(MailboxReach(mailbox: "ours-d2")) {
      await outbox.flush(.linking)
    }
    #expect(wire.sent.count == 1)
    #expect(try await ids("d2") == ["m1"])

    await outbox.flush()
    #expect(wire.sent.map(\.to) == ["link-d2", "link-d2"])
    #expect(try await owed("d2").isEmpty)
    #expect(!wire.sent.contains { $0.envelope.contains("relayed") })
  }

  @Test("nothing passed on waits longer than thirty days, a delete included")
  func aged() async throws {
    let outbox = outbox()
    wire.answer(.held)
    try await fromD1(
      applier(outbox),
      [
        sent("m1"), state(100), sent("m2", .messageDelete, body: #"{"ids":["m0"]}"#),
        sent("m3", .chatDelete, body: "{}"),
      ])
    _ = await outbox.queueFor(deviceId: "d2", items: [state(200, pinned: false)], send: .later)

    clock.advance(by: .seconds(30 * 24 * 60 * 60))
    await outbox.flush()
    #expect(try await owed("d2").count == 5)
    clock.advance(by: .milliseconds(1))
    await outbox.flush()

    #expect(try await owed("d2") == [state(200, pinned: false)])
  }

  @Test("a passed on message whose timer ran out while it waited is not sent")
  func ranOut() async throws {
    // The sender's clock is behind ours: the timer counts from when the message was queued here
    let timed = #"{"text":"gone soon","timer":{"secs":30,"rev":1}}"#
    try await fromD1(applier(outbox()), [sent("m1", body: timed), sent("m2")])

    try await store.dropStaleCopies(now: 10_000 + 29_999)
    #expect(try await ids("d2") == ["m1", "m2"])
    try await store.dropStaleCopies(now: 10_000 + 30_000)
    #expect(try await ids("d2") == ["m2"])
  }

  @Test("a message deleted here meanwhile is not passed on")
  func goneMessage() async throws {
    try await db.messages.insertTombstone(
      MessageTombstoneRecord(
        senderDid: Self.ours, messageId: "m1", conversationId: Self.chat, createdAt: 1))

    try await fromD1(applier(outbox()), [sent("m1"), sent("m2")])

    #expect(try await ids("d2") == ["m2"])
  }

  private func name() async throws -> String? {
    try await db.account.get()?.displayName
  }

  private func settings(
    _ rev: Int64, _ name: String, nameRev: Int64?, level: String? = nil
  ) -> SyncItem {
    .settings(SyncSettingsState(rev: rev, name: name, level: level, nameRev: nameRev))
  }

  @Test("a name goes on with its revision, and one past our clock or older than ours does not")
  func nameRevision() async throws {
    try await db.account.setDisplayName("Mine")
    try await db.account.setNameRev(10_000)
    let applier = applier(outbox())

    try await fromD1(
      applier, [settings(10_000, "Far", nameRev: 10_000 + Revisions.maxAhead + 1)])
    try await fromD1(applier, [settings(10_001, "Old", nameRev: 9_999)])
    #expect(try await name() == "Mine")
    #expect(try await owed("d2").isEmpty)

    // A device whose clock is some hours ahead is not shut out, and the level never goes on
    let hours: Int64 = 10_000 + 5 * 60 * 60 * 1_000
    try await fromD1(applier, [settings(10_002, "Ana", nameRev: hours, level: "medium")])

    #expect(try await name() == "Ana")
    #expect(try await db.account.get()?.nameRev == hours)
    #expect(try await owed("d2") == [settings(10_002, "Ana", nameRev: hours)])
  }

  @Test("a name is ordered by its own revision, whatever settings came since and the level does")
  func nameOrder() async throws {
    let applier = applier(outbox())

    try await fromD1(applier, [settings(20_000, "First", nameRev: 5)])
    try await fromD1(applier, [settings(10_000, "Second", nameRev: 6)])
    #expect(try await name() == "Second")

    levelFails.withLock { $0 = true }
    await #expect(throws: CancellationError.self) {
      try await fromD1(applier, [settings(30_000, "Third", nameRev: 7, level: "maximum")])
    }
    #expect(try await name() == "Third")
    #expect(try await owed("d2") == [settings(30_000, "Third", nameRev: 7)])
  }

  @Test("a name taken here rewrites the one still queued, with its revision")
  func queuedName() async throws {
    let outbox = outbox()
    wire.answer(.held)
    try await db.account.setDisplayName("Old")
    try await db.account.setNameRev(5)
    await outbox.settingsChanged(name: "Old", level: nil)
    #expect(try await owed("d2") == [settings(10_000, "Old", nameRev: 5)])

    try await fromD1(applier(outbox), [settings(9_000, "Ana", nameRev: 9)])

    // The one passed on joins ours: the later rev, and the name chosen last
    #expect(try await owed("d2") == [settings(10_000, "Ana", nameRev: 9)])
    #expect(try await owed("d1") == [settings(10_000, "Ana", nameRev: 9)])
  }

  private func onChatMailbox(_ items: [SyncItem], via: String) throws -> String {
    var document = try JSONObject(
      parsing: SyncBody.frameOf(items, from: Self.root, to: Self.root))
    document.put(InboundMessageJson.fieldVia, via)
    return try #require(document.serialized())
  }

  @Test("at Maximum a passed on item waits for its chat's own frame, whichever way it came")
  func atMaximum() async throws {
    try await db.deviceStore.putThisDevice(
      DeviceRecord(
        rootDid: Self.root, deviceDid: Self.inChat, ik: Data(count: 32), ownerDeviceId: "d1"))
    let outbox = outbox(Isolated())
    let applier = applier(outbox, routes: Isolated())

    try await applier.applySync(messageJson: onChatMailbox([sent("m1")], via: Self.inChat))
    try await applier.applySync(messageJson: onChatMailbox([sent("m0")], via: "did:mb:unknown"))
    try await fromD1(applier, [sent("m2")])
    await outbox.flush()

    #expect(wire.sent.isEmpty)
    #expect(try await owed("d1").isEmpty)
    #expect(try await ids("d2") == ["m1", "m2"])

    await outbox.flush(.conversation(Self.chat))
    #expect(wire.sent.map(\.to) == ["did:mb:c1-d2"])
  }
}
