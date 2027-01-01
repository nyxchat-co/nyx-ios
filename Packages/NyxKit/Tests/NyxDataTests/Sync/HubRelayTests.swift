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
      contacts: db.contacts, wire: wire, draw: { $0.lowerBound }, routes: routes, clock: clock,
      sleeper: TestClock())
  }

  private func applier(
    _ outbox: SyncOutbox, routes: any SyncRoutes = LinkPairSyncRoutes(),
    whileDecoding: @escaping @Sendable () async -> Void = {},
    beforePassingOn: @escaping @Sendable () async -> Void = {},
    heard: @escaping @Sendable (String) async -> Void = { _ in }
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
      outbox: outbox, oweList: { _, _, _ in }, release: { _, _ in true }, clock: clock)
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
        mainLevelMoved: {},
        deleteChat: { _ in
          if fails.withLock({ $0 }) { throw CancellationError() }
        },
        noteToSelf: { "note-1" }, quietNotice: { _ in },
        passOn: {
          await beforePassingOn()
          try await outbox.passOn($0, from: $1)
        },
        takeName: { name, rev in
          try await outbox.takeName(name, in: transaction) {
            try await account.takeDisplayName(name, rev: rev)
          }
        },
        // Stands in for the decoder: a mark of 0 is refused, any other comes out changed
        makeAvatar: {
          await whileDecoding()
          return $0.last == 0 ? nil : $0 + Data([7])
        },
        takeAvatar: { try await account.takeAvatar($0, rev: $1) },
        retellPicture: { await outbox.retellPicture(conversationId: $0) },
        heardRingKeeper: heard),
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
    passed[4] = .settings(SyncSettingsState(rev: 7, name: "Ana", holdsUnmoved: true))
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

  @Test(
    "behind a frame that arrived on a held pair below Maximum nothing passed on leaves",
    arguments: [SyncOutbox.Scope.linking, .unaskedLinking, .all])
  func noEcho(scope: SyncOutbox.Scope) async throws {
    let outbox = outbox()
    try await fromD1(applier(outbox), [sent("m1")])
    _ = await outbox.queueFor(
      deviceId: "d2", items: [LinkItems.bare(.unlink)], send: .later)

    await MailboxReach.$current.withValue(MailboxReach(mailbox: "ours-d2")) {
      await outbox.flush(scope)
    }
    #expect(wire.sent.count == 1)
    #expect(try await ids("d2") == ["m1"])

    await outbox.flush()
    #expect(wire.sent.map(\.to) == ["link-d2", "link-d2"])
    #expect(try await owed("d2").isEmpty)
    #expect(!wire.sent.contains { $0.envelope.contains("relayed") })
  }

  @Test(
    "a change that could not be queued for the others is passed on when its frame comes again",
    arguments: ["conv", "picture", "name"])
  func relayCutShort(kind: String) async throws {
    let item: SyncItem =
      switch kind {
      case "conv": state(100)
      case "picture": .picture(conv: Self.chat, rev: 100, jpeg: Self.jpeg(1))
      default: .settings(SyncSettingsState(rev: 7, name: "Ana"))
      }
    let applier = applier(outbox())
    try await db.execute(
      "CREATE TRIGGER no_room BEFORE INSERT ON sync_outbox BEGIN SELECT RAISE(ABORT, 'full'); END")
    await #expect(throws: (any Error).self) { try await fromD1(applier, [item]) }

    try await db.execute("DROP TRIGGER no_room")
    try await fromD1(applier, [item])

    #expect(try await owed("d2").map(\.kind) == [item.kind])
  }

  @Test(
    "a picture saved here while an older one is decoded stays, and the older one goes no further",
    arguments: ["contact", "own", "removed"])
  func savedWhileDecoding(kind: String) async throws {
    let own = kind == "own"
    let store = store
    let conversations = db.conversations
    let account = db.account
    // Saved and removed again leaves nothing behind but the revision the removal was numbered with
    let ours: Data? = kind == "removed" ? nil : Self.jpeg(9)
    try await account.setDisplayName("Me")
    let applier = applier(
      outbox(),
      whileDecoding: {
        if kind == "removed" {
          try? await store.putRev(SyncOutbox.pictureKey(Self.chat), 12_000)
        } else if own {
          try? await account.setAvatarJpeg(ours, rev: 5)
        } else {
          try? await conversations.setContactPicture(
            conversationId: Self.chat, jpeg: ours, now: 5)
        }
      })

    // The sender's clock is ahead of ours
    try await fromD1(
      applier, [.picture(conv: own ? nil : Self.chat, rev: 11_000, jpeg: Self.jpeg(1))])

    let stored =
      own
      ? try await account.avatarJpeg()
      : try await conversations.contactPictureJpeg(conversationId: Self.chat)
    #expect(stored == ours)
    // What stayed is told to every device, the sender too, above the revision the sender holds
    for device in ["d1", "d2"] {
      let told = try await owed(device)
      guard kind != "removed" else {
        #expect(told.isEmpty)
        continue
      }
      guard case .picture(_, let rev, let jpeg)? = told.first, told.count == 1 else {
        Issue.record("\(device) is owed \(told.count) items")
        continue
      }
      #expect(rev > 11_000 && jpeg == ours)
    }
  }

  @Test("a sharing switched while a picture of ours is decoded does not lose it")
  func sharingSwitchedWhileDecoding() async throws {
    let account = db.account
    try await account.setDisplayName("Me")
    try await account.setAvatarJpeg(Data([3]), rev: 5)
    let applier = applier(outbox(), whileDecoding: { try? await account.setAvatarRev(99) })

    try await fromD1(applier, [.picture(conv: nil, rev: 100, jpeg: Self.jpeg(1))])

    #expect(try await account.avatarJpeg() == Self.made(1))
  }

  @Test("a picture saved between the apply and the relay of an older one stays the one queued")
  func savedBeforeRelay() async throws {
    let outbox = outbox()
    let conversations = db.conversations
    let ours = Self.jpeg(9)
    let applier = applier(
      outbox,
      beforePassingOn: {
        try? await conversations.setContactPicture(
          conversationId: Self.chat, jpeg: ours, now: 5)
        await outbox.retellPicture(conversationId: Self.chat)
      })

    try await fromD1(applier, [.picture(conv: Self.chat, rev: 100, jpeg: Self.jpeg(1))])

    let told = try await owed("d2")
    guard case .picture(_, let rev, let jpeg)? = told.first, told.count == 1 else {
      Issue.record("d2 is owed \(told.count) items")
      return
    }
    #expect(rev > 100 && jpeg == ours)
  }

  @Test(
    "a name passed on does not carry a revision ahead of our clock",
    arguments: [(Int64(10_000) + 400 * 86_400_000, Int64(5) as Int64?), (11_000, nil)])
  func relayedNameRev(rev: Int64, nameRev: Int64?) async throws {
    try await fromD1(
      applier(outbox()),
      [.settings(SyncSettingsState(rev: rev, name: "Ana", nameRev: nameRev))])

    #expect(
      try await owed("d2")
        == [
          .settings(
            SyncSettingsState(rev: 10_000, name: "Ana", nameRev: nameRev, holdsUnmoved: true))
        ])
  }

  @Test("a picture switched off under a revision far past our clock is neither taken nor passed on")
  func unsoundSharingOff() async throws {
    try await fromD1(
      applier(outbox()),
      [
        .conv(
          SyncConversationState(
            conv: Self.chat, rev: 10_000 + 400 * 86_400_000, shareAvatar: false))
      ])

    #expect(try await db.conversations.getConversationById(Self.chat)?.shareAvatar == true)
    #expect(try await owed("d2").isEmpty)
  }

  @Test(
    "a name passed on leaves the level the main device says under its own revision",
    arguments: [false, true])
  func ownLevelKeepsItsRev(relayedFirst: Bool) async throws {
    let outbox = outbox()
    let name = SyncItem.settings(SyncSettingsState(rev: 500, name: "Ana", nameRev: 5))
    if relayedFirst { try await outbox.passOn(name, from: "d1") }
    await outbox.tellLevel("medium")
    let said = try await owed("d2").compactMap { item -> Int64? in
      guard case .settings(let state) = item, state.level != nil else { return nil }
      return state.rev
    }
    if !relayedFirst { try await outbox.passOn(name, from: "d1") }

    #expect(said.count == 1 && said != [500])
    #expect(
      try await owed("d2")
        == [
          .settings(
            SyncSettingsState(
              rev: said[0], name: "Ana", level: "medium", nameRev: 5, holdsUnmoved: true))
        ])
  }

  @Test("a name passed on with no revision of its own goes under its item's, with the level")
  func unrevisedNameKeepsItsRev() async throws {
    let outbox = outbox()
    await outbox.tellLevel("medium")

    try await outbox.passOn(.settings(SyncSettingsState(rev: 500, name: "Ana")), from: "d1")

    #expect(
      try await owed("d2")
        == [
          .settings(SyncSettingsState(rev: 500, name: "Ana", level: "medium", holdsUnmoved: true))
        ])
  }

  @Test("an item of linking is not taken for queued where the devices cannot be read")
  func unreadDevices() async throws {
    let outbox = outbox()
    try await db.execute("ALTER TABLE own_devices RENAME TO gone")

    #expect(await outbox.queueLinking(LinkItems.bare(.accountDelete)) == false)
  }

  @Test("a word of a ring is dropped for every device, and nothing else")
  func callWordsDropped() async throws {
    let row = "INSERT INTO sync_outbox (device_id, kind, body, queued_at) VALUES "
    try await db.execute(
      row
        + #"('d1', 'sent', '{"t":"sent","inner":{"type":"\#(DIDCommType.gcallHandled.rawValue)"}}', 1),"#
        + #"('d2', 'sent', '{"t":"sent","inner":{"type":"\#(DIDCommType.gcallHandled.rawValue)"}}', 1),"#
        + #"('d2', 'sent', '{"t":"sent","inner":{"type":"other"}}', 1), ('d2', 'sent', 'broken', 1)"#
    )

    try await store.removeCallWords()

    #expect(try await store.pending(deviceId: "d1").isEmpty)
    #expect(try await store.pending(deviceId: "d2").count == 2)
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

  /// A settings item as the main device tells a linked one.
  private func told(_ rev: Int64, _ name: String, nameRev: Int64?) -> SyncItem {
    .settings(SyncSettingsState(rev: rev, name: name, nameRev: nameRev, holdsUnmoved: true))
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
    #expect(try await owed("d2") == [told(10_000, "Ana", nameRev: hours)])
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
    #expect(try await owed("d2") == [told(10_000, "Third", nameRev: 7)])
  }

  @Test("a name taken here rewrites the one still queued, with its revision")
  func queuedName() async throws {
    let outbox = outbox()
    wire.answer(.held)
    try await db.account.setDisplayName("Old")
    try await db.account.setNameRev(5)
    await outbox.settingsChanged(name: "Old", level: nil)
    #expect(try await owed("d2") == [told(10_000, "Old", nameRev: 5)])

    try await fromD1(applier(outbox), [settings(9_000, "Ana", nameRev: 9)])

    // The one passed on joins ours: the later rev, and the name chosen last
    #expect(try await owed("d2") == [told(10_000, "Ana", nameRev: 9)])
    #expect(try await owed("d1") == [told(10_000, "Ana", nameRev: 9)])
  }

  private static func jpeg(_ mark: UInt8) -> Data { Data([0xFF, 0xD8, 0xFF, mark]) }
  private static func made(_ mark: UInt8) -> Data { jpeg(mark) + Data([7]) }

  private func picture(_ conv: String?, _ rev: Int64, _ mark: UInt8?) -> SyncItem {
    .picture(conv: conv, rev: rev, jpeg: mark.map(Self.jpeg))
  }

  private func contactPicture() async throws -> Data? {
    try await db.conversations.contactPictureJpeg(conversationId: Self.chat)
  }

  @Test("a picture is stored as made anew here and passed on so; a refused or older one is not")
  func pictures() async throws {
    let applier = applier(outbox())

    // Refused by the decoder, of a chat we do not hold, too far past our clock
    try await fromD1(
      applier,
      [
        picture(nil, 9_000, 0), picture("c9", 9_000, 1),
        picture(Self.chat, 10_000 + Revisions.maxAhead + 1, 1),
      ])
    #expect(try await owed("d2").isEmpty)
    #expect(try await db.account.avatarJpeg() == nil)
    #expect(try await contactPicture() == nil)

    try await fromD1(applier, [picture(nil, 9_000, 1), picture(Self.chat, 9_001, 2)])

    #expect(try await db.account.avatarJpeg() == Self.made(1))
    #expect(try await db.account.get()?.avatarRev == 9_000)
    #expect(try await contactPicture() == Self.made(2))
    let stored: [SyncItem] = [
      .picture(conv: nil, rev: 9_000, jpeg: Self.made(1)),
      .picture(conv: Self.chat, rev: 9_001, jpeg: Self.made(2)),
    ]
    #expect(try await owed("d2") == stored)

    try await fromD1(applier, [picture(nil, 8_999, nil), picture(Self.chat, 9_000, nil)])
    #expect(try await db.account.avatarJpeg() == Self.made(1))
    #expect(try await owed("d2") == stored)

    try await fromD1(applier, [picture(Self.chat, 9_002, nil)])
    #expect(try await contactPicture() == nil)
    #expect(try await owed("d2") == [stored[0], picture(Self.chat, 9_002, nil)])
  }

  @Test("at Maximum a contact's picture comes on the chat's mailbox, and our own never does")
  func pictureOnMailbox() async throws {
    let applier = applier(outbox(Isolated()), routes: Isolated())

    try await applier.applySync(
      messageJson: onChatMailbox(
        [picture(nil, 9_000, 1), picture(Self.chat, 9_000, 2)], via: "did:mb:unknown"))

    #expect(try await db.account.avatarJpeg() == nil)
    #expect(try await contactPicture() == Self.made(2))
  }

  @Test("a picture changed here is queued under no less than its own revision, the newest alone")
  func pictureQueued() async throws {
    let outbox = outbox()
    wire.answer(.held)
    try await db.account.setAvatarJpeg(Self.jpeg(1), rev: 70_000)
    await outbox.pictureChanged(conversationId: nil)
    #expect(try await owed("d2") == [picture(nil, 70_000, 1)])

    try await db.account.setAvatarJpeg(nil, rev: 70_001)
    await outbox.pictureChanged(conversationId: nil)
    await outbox.pictureChanged(conversationId: "c9")

    #expect(try await owed("d2") == [picture(nil, 70_001, nil)])
  }

  @Test("the picture of a chat goes with the chat, ours stays")
  func pictureGone() async throws {
    let outbox = outbox()
    wire.answer(.held)
    try await db.conversations.setContactPicture(
      conversationId: Self.chat, jpeg: Self.jpeg(1), now: 1)
    try await db.account.setAvatarJpeg(Self.jpeg(2), rev: 5)
    await outbox.pictureChanged(conversationId: Self.chat)
    await outbox.pictureChanged(conversationId: nil)
    #expect(try await owed("d2").count == 2)

    try await db.messages.deleteMessagesForConversation(Self.chat)

    #expect(try await owed("d2") == [picture(nil, 10_000, 2)])
  }

  @Test("the largest picture leaves in a frame of its own, within the onion limit")
  func largestPicture() async throws {
    let jpeg = Data(
      [0xFF, 0xD8, 0xFF] + [UInt8](repeating: 1, count: ProfileCodec.maxAvatarBytes - 3))
    try await db.account.setAvatarJpeg(jpeg, rev: 5)
    let outbox = outbox()
    _ = await outbox.queueFor(deviceId: "d2", items: [state(100)], send: .later)
    await outbox.pictureChanged(conversationId: nil)

    await outbox.flush()

    let toD2 = wire.sent.filter { $0.to == "link-d2" }
    #expect(toD2.count == 2)
    #expect(toD2.allSatisfy { $0.envelope.utf8.count < 65_536 })
  }

  private func conv(
    _ rev: Int64, pinned: Bool = false, shareAvatar: Bool? = nil, unread: Bool? = nil
  ) -> SyncItem {
    .conv(
      SyncConversationState(
        conv: Self.chat, rev: rev, pinned: pinned, shareAvatar: shareAvatar, unread: unread))
  }

  private func record() async throws -> ConversationRecord {
    try #require(try await db.conversations.getConversationById(Self.chat))
  }

  @Test("a picture switched off holds whatever came since, and an item never switches it on")
  func sharingOff() async throws {
    let applier = applier(outbox())
    try await fromD1(applier, [conv(200, pinned: true, unread: true)])
    #expect(try await record().shareAvatar)
    #expect(try await record().markedUnread)
    try await store.clear(deviceId: "d2")

    // Older than the pin above: the switch alone is taken and passed on
    try await fromD1(applier, [conv(100, shareAvatar: false, unread: false)])

    #expect(try await !record().shareAvatar)
    #expect(try await record().isPinned)
    #expect(try await record().markedUnread)
    #expect(try await owed("d2") == [conv(100, shareAvatar: false, unread: false)])

    try await fromD1(applier, [conv(300, shareAvatar: true)])
    #expect(try await !record().shareAvatar)
  }

  @Test("a queued act of a chat is not replaced by its later states, which replace each other")
  func actsStayQueued() async throws {
    let outbox = outbox()
    wire.answer(.held)

    await outbox.conversationChanged(Self.chat, sharingStopped: false, unread: true)
    await outbox.conversationChanged(Self.chat)
    await outbox.conversationChanged(Self.chat, sharingStopped: true, unread: nil)
    await outbox.conversationChanged(Self.chat)

    let states = try await owed("d2").compactMap { item -> SyncConversationState? in
      guard case .conv(let state) = item else { return nil }
      return state
    }
    #expect(states.map(\.unread) == [true, nil, nil])
    #expect(states.map(\.shareAvatar) == [nil, false, nil])
    #expect(states.map(\.rev) == states.map(\.rev).sorted())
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

  @Test(
    "a read that names its messages, or a sent that says when, is heard as of an app with ring tokens",
    arguments: [
      (SyncItem.read(conv: chat, until: 5, ids: []), true),
      (SyncItem.read(conv: chat, until: 5, ids: nil), false),
      (SyncItem.sent(conv: chat, inner: JSONObject(), sentAt: 5), true),
      (SyncItem.sent(conv: chat, inner: JSONObject()), false),
    ])
  func heardOnEitherPair(item: SyncItem, isHeard: Bool) async throws {
    try await db.deviceStore.putThisDevice(
      DeviceRecord(
        rootDid: Self.root, deviceDid: Self.inChat, ik: Data(count: 32), ownerDeviceId: "d1"))
    let heard = OSAllocatedUnfairLock(initialState: [String]())
    let note: @Sendable (String) async -> Void = { id in heard.withLock { $0.append(id) } }

    try await fromD1(applier(outbox(), heard: note), [item])
    try await applier(outbox(Isolated()), routes: Isolated(), heard: note)
      .applySync(messageJson: onChatMailbox([item], via: Self.inChat))

    #expect(heard.withLock { $0 } == (isHeard ? ["d1", "d1"] : []))
  }
}
