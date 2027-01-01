import Foundation
import NyxCallProtocol
import NyxDomain
import NyxFoundation
import NyxPersistence
import NyxProtocol
import NyxTestSupport
import Testing
import os

@testable import NyxData
@testable import NyxPersistence

/// `SyncApplier`: what each kind of `sync` item changes here (navia's `docs/protocol.md`, 7.7).
@Suite(.timeLimit(.minutes(1)))
struct SyncApplierTests {
  private static let callId = "6f1c2b3a-0d4e-4f5a-8b6c-7d8e9f0a1b2c"
  private static let chat = "did:peer:2.EzPeer"
  private static let ours = "did:peer:2.EzOurs"
  private static let peer = "did:peer:2.EzPeer"
  private static let linkOurs = "link-ours"
  private static let linkPeer = "link-peer"

  private static let leaveBody = #"{"group_id":"\#(chat)","erase":true}"#
  private static let removeBody = #"{"group_id":"\#(chat)","did":"m1"}"#

  private let db: TestDatabase
  private let effects = EffectLog()
  private let clock = ManualClock(wallMillis: 10_000)
  private let applier: SyncApplier
  private let store: SyncStore
  private let outbox: SyncOutbox

  init() async throws {
    db = try TestDatabase()
    store = SyncStore(database: db.database)
    let clock = self.clock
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
    outbox = SyncOutbox(
      store: store, devices: db.deviceStore, conversations: db.conversations,
      contacts: db.contacts, wire: ScriptedControlWire(), draw: { $0.lowerBound }, clock: clock)
    let relay = StaleListRelay(
      devices: db.deviceStore, conversations: db.conversations, groupMembers: db.groupMembers,
      outbox: outbox, oweList: { _, _, _ in }, release: { _, _ in true }, clock: clock)
    let log = effects
    let queue = outbox
    let account = AccountStore(database: db.database)
    applier = SyncApplier(
      store: store, devices: db.deviceStore, conversations: db.conversations,
      messages: db.messages, contacts: db.contacts, groupMembers: db.groupMembers,
      transaction: transaction, control: control, deletion: deletion,
      effects: SyncEffects(
        readvertise: { log.add("readvertise \($0)") },
        inbound: { log.add("inbound \($0)") },
        applySettings: { name, level in
          // The name goes as the container takes it: in one step with the queueing of our own
          if let name {
            try await queue.takeName(name, in: transaction) {
              try await account.setDisplayName(name)
              return true
            }
          }
          if level != nil { await log.takingOver() }
          try log.settings("settings \(name ?? "-") \(level?.rawValue ?? "-")")
        },
        tellLevel: {
          log.add("tell")
          await log.told()
        },
        mainLevelMoved: { log.add("level moved") },
        linking: { item, _ in
          if case .linking(let kind, _) = item { log.add("linking \(kind.rawValue)") }
        },
        deleteChat: { log.add("deleteChat \($0)") },
        leaveGroup: { log.add("leaveGroup \($0) erase=\($1) \($2.id) \($2.at)") },
        removeMember: { conv, did, _ in log.add("removeMember \(conv) \(did)") },
        members: { _ in log.add("members") },
        storeAttachment: { conv, did, wireId, _, bytes, _, sentAt in
          log.add("attachment \(conv) \(did) \(wireId) \(bytes > 0) \(sentAt ?? 0)")
        },
        readElsewhere: { log.add("readElsewhere") },
        noteToSelf: { "note-1" }, quietNotice: { log.add("notice \($0)") },
        groupCallStarted: { start, ourDid, conversationId, at in
          log.add("call \(conversationId) \(ourDid) \(start.callId) \(at)")
        }),
      relay: relay, clock: clock)
    try await db.deviceStore.putOwnDevice(
      OwnDeviceRecord(
        id: "d2", name: "tablet", platform: "ios", main: false, linkOurDid: Self.linkOurs,
        linkPeerDid: Self.linkPeer))
    try await db.insert(
      conversationRecord(
        id: Self.chat,
        participants: [
          participant(Self.ours, "Me", isCurrentUser: true, role: .owner),
          participant(Self.peer, "Ana", isCurrentUser: false),
        ], unreadCount: 2, timestamp: 100))
  }

  private func apply(_ items: [SyncItem], from: String = linkPeer) async throws {
    try await applier.applySync(
      messageJson: SyncBody.frameOf(items, from: from, to: Self.linkOurs))
  }

  private func inner(_ id: String, _ type: DIDCommType, _ body: String, at: Int64 = 500)
    -> JSONObject
  {
    SyncInner.inner(id: id, type: type.rawValue, body: body, createdTime: at)
  }

  private func incoming(_ id: String, at: Int64) async throws {
    try await db.store(message(id, in: Self.chat, from: Self.peer, at: at, status: .delivered))
  }

  private static func timed(_ text: String) -> String {
    #"{"text":"\#(text)","timer":{"secs":60,"rev":1}}"#
  }

  // Written two hours before it is applied: sent 10 s ago, said by nobody, and said to be ahead
  @Test(
    "a sent text with a timer goes that long after it left, and after now where nothing says when",
    arguments: [
      (Int64(7_200_000), Int64(7_260_000)), (nil, 7_270_000), (9_000_000, 7_270_000),
    ] as [(Int64?, Int64)])
  func sentStartsItsClock(sentAt: Int64?, goes: Int64) async throws {
    clock.advance(by: .seconds(7_200))

    try await apply([
      .sent(
        conv: Self.chat, inner: inner("w1", .basicMessage, Self.timed("bye"), at: 500),
        sentAt: sentAt)
    ])

    let row = try #require(
      try await db.messages.findBySenderAndWireId(senderDid: Self.ours, wireId: "w1"))
    #expect(row.ttlSecs == 60 && row.expiresAt == goes && row.timestamp == 500)
  }

  @Test("a sent text whose time is over is not stored: what the sweep leaves behind is")
  func sentAlreadyOverIsNotStored() async throws {
    try await db.messages.upsertPendingOp(
      MessagePendingOpRecord(
        targetSenderDid: Self.ours, targetWireId: "w1", kind: PendingOpKind.reaction.rawValue,
        actorDid: Self.peer, conversationId: Self.chat, payload: "{}", at: 1, receivedAt: 1))
    clock.advance(by: .seconds(120))

    try await apply([
      .sent(
        conv: Self.chat, inner: inner("w1", .basicMessage, Self.timed("bye"), at: 500),
        sentAt: 60_000)
    ])

    #expect(
      try await db.messages.findBySenderAndWireId(senderDid: Self.ours, wireId: "w1") == nil)
    #expect(
      try await db.messages.isTombstoned(senderDid: Self.ours, wireId: "w1", now: 130_000))
    #expect(
      try await db.messages.countPendingOps(conversationId: Self.chat, actorDid: Self.peer) == 0)
    let chat = try #require(try await db.conversations.getConversationById(Self.chat))
    #expect(chat.disappearSecs == 60 && chat.timestamp == 500)
  }

  @Test("a note's sent text is filed in this device's own note, and its delete removes it")
  func noteSentAndDeleted() async throws {
    try await db.insert(
      conversationRecord(
        id: "note-1", type: .noteToSelf,
        participants: [participant(Conversation.noteToSelfUserId, "", isCurrentUser: true)]))
    try await apply([
      .sent(conv: Conversation.noteToSelfSyncId, inner: inner("w1", .basicMessage, "milk", at: 900))
    ])

    let row = try #require(
      try await db.messages.findBySenderAndWireId(
        senderDid: Conversation.noteToSelfUserId, wireId: "w1"))
    #expect(row.conversationId == "note-1" && row.content == "milk" && row.fromSync)

    try await apply([.localDelete(conv: Conversation.noteToSelfSyncId, ids: ["w1"])])
    #expect(
      try await db.messages.findBySenderAndWireId(
        senderDid: Conversation.noteToSelfUserId, wireId: "w1") == nil)
  }

  @Test("a sent text is filed as ours and sent, with no unread")
  func sentText() async throws {
    let item = SyncItem.sent(
      conv: Self.chat, inner: inner("w1", .basicMessage, "hello", at: 900))
    try await apply([item])
    try await apply([item])

    let row = try #require(
      try await db.messages.findBySenderAndWireId(senderDid: Self.ours, wireId: "w1"))
    #expect(row.status == MessageStatus.sent.rawValue && row.content == "hello")
    #expect(row.timestamp == 900)
    #expect(try await db.conversations.getConversationById(Self.chat)?.unreadCount == 2)
  }

  @Test("a sent text filed here is marked as copied, so what it writes itself is told apart")
  func sentCopyIsMarked() async throws {
    try await apply([
      .sent(conv: Self.chat, inner: inner("w1", .basicMessage, "hello", at: 900))
    ])

    let row = try #require(
      try await db.messages.findBySenderAndWireId(senderDid: Self.ours, wireId: "w1"))
    #expect(row.fromSync)
    #expect(
      try await db.messages.getOwnMessagesSince(
        conversationId: Self.chat, peerDid: Self.peer, statuses: ["sent"], after: 0, leftAfter: 0,
        heldStatuses: [], heldAfter: 0, limit: 10
      ).isEmpty)
  }

  @Test("a sent frame of the chat, a group action or an attachment reaches its own effect")
  func sentOtherTypes() async throws {
    try await apply([
      .sent(conv: Self.chat, inner: inner("c1", .chatDelete, "{}")),
      .sent(conv: Self.chat, inner: inner("a1", .attachment, #"{"items":[]}"#), sentAt: 450),
      .sent(conv: Self.chat, inner: inner("g1", .groupLeave, Self.leaveBody)),
      .sent(conv: Self.chat, inner: inner("g3", .groupLeave, #"{"group_id":"other"}"#)),
    ])

    #expect(
      effects.events == [
        "deleteChat \(Self.chat)", "attachment \(Self.chat) \(Self.ours) a1 true 450",
        "leaveGroup \(Self.chat) erase=true g1 500",
      ])
  }

  @Test("a body in object form, as Android 1.0.0 sends one, is read as its text is")
  func objectBody() async throws {
    var leave = inner("g1", .groupLeave, "")
    leave.put("body", try JSONObject(parsing: Self.leaveBody))
    try await apply([.sent(conv: Self.chat, inner: leave)])

    #expect(effects.events == ["leaveGroup \(Self.chat) erase=true g1 500"])
    #expect(
      SyncInner.document(leave, from: Self.ours, to: [], receivedAt: 1)
        == SyncInner.document(
          inner("g1", .groupLeave, Self.leaveBody), from: Self.ours, to: [], receivedAt: 1))
  }

  @Test(
    "a group-remove is applied from our main device, and from a linked one only while it is in the signed list of our DID in that group"
  )
  func groupRemove() async throws {
    let removal = SyncItem.sent(conv: Self.chat, inner: inner("g2", .groupRemove, Self.removeBody))
    let root = "did:peer:our-group-root"
    func list(_ did: String, root: String) async throws {
      try await db.deviceStore.putThisDevice(
        DeviceRecord(rootDid: root, deviceDid: did, ik: Data([1]), ownerDeviceId: "d2"))
    }
    func applied(from: String = Self.linkPeer, to: String = Self.linkOurs) async throws -> Bool {
      let before = effects.events.count
      try await applier.applySync(messageJson: SyncBody.frameOf([removal], from: from, to: to))
      return effects.events.dropFirst(before) == ["removeMember \(Self.chat) m1"]
    }
    try await db.groupMembers.insertMember(
      GroupMemberRecord(
        groupId: Self.chat, groupDid: root, displayName: "Me", isSelf: true, addedAt: 1,
        adminDid: root))

    #expect(try await !applied(), "never listed")
    try await list("d2-elsewhere", root: "other-root")
    #expect(try await !applied(), "listed in another chat only")
    try await list("d2-in-the-group", root: root)
    #expect(try await applied(), "listed")
    try await db.deviceStore.retire("d2-in-the-group", now: 5)
    #expect(try await !applied(), "taken off the list")
    try await list("d2-in-the-group", root: root)
    try await db.deviceStore.deleteOwnDevice(id: "d2")
    #expect(try await !applied(), "unlinked")

    try await db.deviceStore.putOwnDevice(
      OwnDeviceRecord(
        id: "main", name: "phone", platform: "android", main: true, linkOurDid: "m-ours",
        linkPeerDid: "m-peer"))
    #expect(try await applied(from: "m-peer", to: "m-ours"), "the main device")
  }

  @Test("a member list is taken from the main device only")
  func roster() async throws {
    let item = SyncItem.sent(
      conv: Self.chat, inner: inner("g4", .groupMembers, #"{"group_id":"\#(Self.chat)"}"#))
    try await apply([item])
    #expect(effects.events.isEmpty)

    try await db.deviceStore.putOwnDevice(
      OwnDeviceRecord(
        id: "main", name: "phone", platform: "android", main: true, linkOurDid: "m-ours",
        linkPeerDid: "m-peer"))
    try await applier.applySync(
      messageJson: SyncBody.frameOf([item], from: "m-peer", to: "m-ours"))
    #expect(effects.events == ["members"])
  }

  @Test("a group call another device of ours started is recorded as ours, for its own group only")
  func sentGroupCallStart() async throws {
    try await db.insert(
      conversationRecord(
        id: "g1", type: .group, name: "Family",
        participants: [participant("did:g", "Me", isCurrentUser: true)]))
    try await db.groupMembers.insertMember(
      GroupMemberRecord(
        groupId: "g1", groupDid: "did:g", displayName: "Me", isSelf: true, addedAt: 1))
    func body(_ groupId: String) throws -> String {
      try #require(
        GroupCallStartBody(
          groupId: groupId, callId: Self.callId, secret: GroupCallSecret.random(), video: false
        ).encoded().serialized())
    }

    try await apply([
      .sent(conv: "g1", inner: inner("s1", .gcallStart, try body("g1"))),
      .sent(conv: "g1", inner: inner("s2", .gcallStart, try body("other"))),
    ])

    #expect(effects.events == ["call g1 did:g \(Self.callId) 500"])
  }

  @Test("a new name of a group we created is adopted, forward only, and of no other group")
  func groupName() async throws {
    func name(_ rev: Int, _ value: String) async throws -> String? {
      let body =
        #"{"group_id":"g1","name":{"rev":\#(rev),"value":"\#(value)"}}"#
      try await apply([.sent(conv: "g1", inner: inner("n\(rev)", .groupInfo, body))])
      return try await db.conversations.getConversationById("g1")?.displayName
    }
    try await db.insert(
      conversationRecord(
        id: "g1", type: .group, name: "Old",
        participants: [participant("did:g", "Me", isCurrentUser: true)]))
    try await db.groupMembers.insertMember(
      GroupMemberRecord(
        groupId: "g1", groupDid: "did:g", displayName: "Me", isSelf: true, addedAt: 1,
        adminDid: "did:creator"))
    #expect(try await name(5, "Not ours") == "Old")

    try await db.execute("UPDATE group_members SET admin_did = 'did:g' WHERE group_id = 'g1'")
    #expect(try await name(5, "Family") == "Family")
    #expect(try await name(4, "Older") == "Family")
  }

  @Test("a sent reaction is applied as ours")
  func sentReaction() async throws {
    try await incoming("m1", at: 400)
    let body =
      #"{"id":"m1","from":"\#(Self.peer)","emoji":"👍","at":600}"#
    try await apply([.sent(conv: Self.chat, inner: inner("r1", .reaction, body))])

    let reaction = try await db.messages.getReaction(messageId: "m1", reactorDid: Self.ours)
    #expect(reaction?.emoji == "👍")
  }

  @Test("a read marker marks the incoming messages up to it and recounts the chat")
  func read() async throws {
    try await incoming("m1", at: 400)
    try await incoming("m2", at: 800)
    try await apply([.read(conv: Self.chat, until: 500)])

    #expect(try await db.messages.getMessageById("m1")?.status == MessageStatus.read.rawValue)
    #expect(try await db.messages.getMessageById("m2")?.status == MessageStatus.delivered.rawValue)
    #expect(try await db.conversations.getConversationById(Self.chat)?.unreadCount == 1)
    #expect(effects.events == ["readElsewhere"])
  }

  private func isRead(_ id: String) async throws -> Bool {
    try await db.messages.getMessageById(id)?.status == MessageStatus.read.rawValue
  }

  @Test("a read marks what it names whatever the time, but nothing of ours and no shared id")
  func readByName() async throws {
    try await incoming("late", at: 900)
    try await incoming("other", at: 900)
    // Two members of a group can send one id
    try await db.store(
      message("one", in: Self.chat, from: Self.peer, at: 900, status: .delivered)
        .with(wireId: "shared"))
    try await db.store(
      message("two", in: Self.chat, from: "did:bo", at: 900, status: .delivered)
        .with(wireId: "shared"))
    try await db.store(
      message("mine", in: Self.chat, from: Self.ours, at: 900, status: .sent))

    try await apply([.read(conv: Self.chat, until: 500, ids: ["late", "shared", "mine", "gone"])])

    #expect(try await isRead("late"))
    for id in ["other", "one", "two", "mine"] { #expect(try await !isRead(id), "\(id)") }
  }

  @Test(
    "a read that names nothing takes the one message nearest its time, just after it",
    arguments: [
      // What arrived, and whether the one at 1200 is read by a marker for 1000
      ([Int64(1_200), 2_000], true),
      ([4_200], false),
      ([800, 1_200], false),
      ([500, 1_200], true),
    ])
  func readWithoutIds(times: [Int64], marks: Bool) async throws {
    for time in times { try await incoming("at\(time)", at: time) }

    try await apply([.read(conv: Self.chat, until: 1_000, ids: nil)])

    let later = try #require(times.first { $0 > 1_000 })
    #expect(try await isRead("at\(later)") == marks)
    if times.contains(2_000) { #expect(try await !isRead("at2000")) }
  }

  @Test("a conv state with a higher rev wins and one that is not higher changes nothing")
  func conv() async throws {
    try await apply([
      .conv(
        SyncConversationState(
          conv: Self.chat, rev: 5, muteUntil: .max, pinned: true, blocked: false, nickname: "Ani"))
    ])
    var row = try #require(try await db.conversations.getConversationById(Self.chat))
    #expect(row.mutedUntil == .max && row.isPinned)
    #expect(effects.events == ["readvertise \(Self.chat)"])

    try await apply([.conv(SyncConversationState(conv: Self.chat, rev: 5, muteUntil: 0))])
    try await apply([.conv(SyncConversationState(conv: Self.chat, rev: 4, muteUntil: 0))])
    row = try #require(try await db.conversations.getConversationById(Self.chat))
    #expect(row.mutedUntil == .max && row.isPinned)

    try await apply([
      .conv(SyncConversationState(conv: Self.chat, rev: 6, archived: true, blocked: true))
    ])
    row = try #require(try await db.conversations.getConversationById(Self.chat))
    #expect(row.isArchived && !row.isPinned && row.blocked && row.mutedUntil == nil)
  }

  /// Makes every write of `column` of a chat fail, until the trigger is dropped.
  private func refuseWrites(of column: String) async throws {
    try await db.database.write { db in
      try db.execute(
        sql: """
          CREATE TRIGGER no_room BEFORE UPDATE OF \(column) ON conversations \
          BEGIN SELECT RAISE(ABORT, 'no room'); END
          """)
    }
  }

  @Test(
    "a conv state that failed part way is applied when it comes again, and advertised once",
    arguments: ["blocked", "is_archived"])
  func convAgain(column: String) async throws {
    let item = SyncItem.conv(
      SyncConversationState(conv: Self.chat, rev: 5, muteUntil: .max, pinned: true, blocked: true))
    try await refuseWrites(of: column)
    await #expect(throws: (any Error).self) { try await apply([item]) }
    try await db.database.write { db in try db.execute(sql: "DROP TRIGGER no_room") }

    try await apply([item])
    try await apply([item])

    let row = try #require(try await db.conversations.getConversationById(Self.chat))
    #expect(row.mutedUntil == .max && row.isPinned && row.blocked)
    #expect(effects.events == ["readvertise \(Self.chat)"])
    #expect(try await store.rev("conv:\(Self.chat)") == 5)
  }

  @Test("the revision of the note's state is kept under the id every device names it with")
  func noteRevision() async throws {
    try await db.insert(
      conversationRecord(
        id: "note-1", type: .noteToSelf,
        participants: [participant(Conversation.noteToSelfUserId, "", isCurrentUser: true)]))

    try await apply([
      .conv(SyncConversationState(conv: Conversation.noteToSelfSyncId, rev: 5, pinned: true))
    ])

    #expect(try await db.conversations.getConversationById("note-1")?.isPinned == true)
    #expect(try await store.rev("conv:\(Conversation.noteToSelfSyncId)") == 5)
  }

  @Test("settings take the name and a raised level, never a lower one")
  func settings() async throws {
    try await apply([.settings(SyncSettingsState(rev: 3, name: "Ana", level: "maximum"))])
    try await apply([.settings(SyncSettingsState(rev: 4, name: "Bo", level: "standard"))])
    try await apply([.settings(SyncSettingsState(rev: 4, name: "Cy", level: "maximum"))])
    try await apply([.settings(SyncSettingsState(rev: 5, name: "  ", level: nil))])

    // The pair is a linked device and we are the main one, which answers each level
    #expect(
      effects.events == ["settings Ana maximum", "tell", "settings Bo standard", "tell", "tell"])
  }

  private func pairMain() async throws {
    try await db.deviceStore.putOwnDevice(
      OwnDeviceRecord(
        id: "d2", name: "phone", platform: "android", main: true, linkOurDid: Self.linkOurs,
        linkPeerDid: Self.linkPeer))
  }

  @Test("a linked device keeps what its main device says, lowered too, and takes a raise over")
  func mainLevel() async throws {
    let maximum = try #require(PrivacyLevel.allCases.firstIndex(of: .maximum))
    let medium = try #require(PrivacyLevel.allCases.firstIndex(of: .tor))
    // What a linked device of ours says is not the main device's level
    try await apply([.settings(SyncSettingsState(rev: 1, level: "maximum"))])
    #expect(try await db.deviceStore.mainLevel() == nil)
    try await db.deviceStore.deleteAllOwnDevices()
    effects.reset()

    try await pairMain()
    try await apply([.settings(SyncSettingsState(rev: 3, level: "maximum"))])
    #expect(try await db.deviceStore.mainLevel() == maximum)
    try await apply([.settings(SyncSettingsState(rev: 5, level: "medium"))])
    #expect(try await db.deviceStore.mainLevel() == medium)
    // One that comes late, and a change of the name alone, say nothing new
    try await apply([.settings(SyncSettingsState(rev: 4, level: "maximum"))])
    try await apply([.settings(SyncSettingsState(rev: 6, name: "Bo"))])
    #expect(try await db.deviceStore.mainLevel() == medium)
    // The takeover compares under its own lock, so a level not above ours is handed to it too
    #expect(
      effects.events == [
        "level moved", "settings - maximum", "level moved", "settings - tor", "settings Bo -",
      ])

    // A replaced main device has said nothing yet
    #expect(
      try await db.deviceStore.markMainReplaced(
        ourLinkDid: Self.linkOurs, mainLinkDid: Self.linkPeer))
    try await db.deviceStore.confirmMainReplaced(ownDeviceId: "d2")
    #expect(try await db.deviceStore.mainLevel() == nil)
  }

  @Test("that reports are kept is noted from the main device's settings, and from no other's")
  func holdsUnmoved() async throws {
    try await apply([.settings(SyncSettingsState(rev: 1, holdsUnmoved: true))])
    #expect(try await !db.deviceStore.mainHoldsUnmoved())
    try await db.deviceStore.deleteAllOwnDevices()
    try await pairMain()
    try await apply([.settings(SyncSettingsState(rev: 2, level: "maximum"))])
    #expect(try await !db.deviceStore.mainHoldsUnmoved())

    try await apply([.settings(SyncSettingsState(rev: 3, holdsUnmoved: true))])

    #expect(try await db.deviceStore.mainHoldsUnmoved())
    // It was the word of the main device that is gone
    try await db.deviceStore.deleteOwnDevice(id: "d2")
    #expect(try await !db.deviceStore.mainHoldsUnmoved())
  }

  @Test("a raise of the main device under a lower rev than one made here is still taken over")
  func raiseUnderALowerRev() async throws {
    let maximum = try #require(PrivacyLevel.allCases.firstIndex(of: .maximum))
    try await pairMain()
    try await db.deviceStore.noteRaisedLevel(1, rev: 9)
    try await apply([.settings(SyncSettingsState(rev: 9, name: "Ana"))])
    effects.reset()

    try await apply([.settings(SyncSettingsState(rev: 8, level: "maximum"))])

    #expect(effects.events == ["level moved", "settings - maximum"])
    #expect(try await db.deviceStore.mainLevel() == maximum)
  }

  @Test("a level that could not be taken over fails the item, and it works when it comes again")
  func takeOverFails() async throws {
    try await pairMain()
    effects.failSettings(true)
    await #expect(throws: (any Error).self) {
      try await apply([.settings(SyncSettingsState(rev: 3, level: "maximum"))])
    }
    effects.failSettings(false)

    try await apply([.settings(SyncSettingsState(rev: 3, level: "maximum"))])

    #expect(effects.events == ["level moved", "settings - maximum"])
  }

  @Test("the main device answers a linked device's level, applied or dropped; a linked one never")
  func levelAnswered() async throws {
    // The pair the frames come from is a linked device of ours
    try await apply([.settings(SyncSettingsState(rev: 5, name: "Ana", level: "medium"))])
    // Under a rename made here since, so the item is dropped and the raise it carries with it
    _ = try await store.raiseRev("settings", to: 1_000, now: 0)
    try await apply([.settings(SyncSettingsState(rev: 6, name: "Ana", level: "maximum"))])
    try await apply([.settings(SyncSettingsState(rev: 2_000, name: "Bo"))])
    #expect(effects.events.filter { $0 == "tell" }.count == 2)

    try await db.deviceStore.deleteAllOwnDevices()
    try await pairMain()
    effects.reset()
    try await apply([.settings(SyncSettingsState(rev: 3_000, level: "maximum"))])

    #expect(!effects.events.contains("tell"))
  }

  private func queuedSettings() async throws -> [JSONObject] {
    try await store.pending(deviceId: "d2").filter { $0.kind == "settings" }
      .map { try JSONObject(parsing: $0.body) }
  }

  @Test("an answer to a linked device outranks no change that device made later")
  func answerOutranksNothing() async throws {
    effects.onTell { [outbox] in await outbox.tellLevel("medium") }
    // Both made while this main device was away, and taken one after the other
    try await apply([.settings(SyncSettingsState(rev: 5_000, level: "medium"))])
    // One above what was held, not the clock, which says 10 000
    #expect(try await queuedSettings().map { $0.optLong("rev") } == [5_001])
    effects.reset()

    try await apply([.settings(SyncSettingsState(rev: 6_000, name: "Bo"))])
    try await apply([.settings(SyncSettingsState(rev: 6_500, level: "maximum"))])

    #expect(effects.events == ["settings Bo -", "settings - maximum", "tell"])
    #expect(try await queuedSettings().map { $0.optLong("rev") } == [6_501])
  }

  @Test("an answer counts on a linked device that has a newer revision of its own")
  func answerCounts() async throws {
    let maximum = try #require(PrivacyLevel.allCases.firstIndex(of: .maximum))
    try await pairMain()
    _ = try await store.raiseRev("settings", to: 9_000, now: 0)

    try await apply([.settings(SyncSettingsState(rev: 5_001, level: "maximum"))])

    #expect(effects.events == ["level moved", "settings - maximum"])
    #expect(try await db.deviceStore.mainLevel() == maximum)
  }

  @Test("a name that waits is rewritten to the one taken, so no later item brings it back")
  func queuedNameFollows() async throws {
    await outbox.settingsChanged(name: "Old", level: nil)

    try await apply([.settings(SyncSettingsState(rev: 20_000, name: "New"))])

    #expect(try await queuedSettings().map { $0.optString("name") } == ["New"])
  }

  @Test("a rename made while the level is taken over stays, here and in the queue")
  func renameDuringTakeover() async throws {
    let account = AccountStore(database: db.database)
    let outbox = outbox
    effects.onTakeover {
      // The person's own save: no part of the apply under way
      await Task.detached {
        try? await account.setDisplayName("Mine")
        await outbox.settingsChanged(name: "Mine", level: nil)
      }.value
    }

    try await apply([.settings(SyncSettingsState(rev: 20_000, name: "New", level: "maximum"))])

    #expect(try await account.get()?.displayName == "Mine")
    #expect(try await queuedSettings().map { $0.optString("name") } == ["Mine"])
  }

  @Test("a name that waits is rewritten even when the level cannot be taken over")
  func nameWithAFailedLevel() async throws {
    await outbox.settingsChanged(name: "Old", level: nil)
    effects.failSettings(true)

    await #expect(throws: (any Error).self) {
      try await apply([.settings(SyncSettingsState(rev: 20_000, name: "New", level: "maximum"))])
    }

    #expect(try await queuedSettings().map { $0.optString("name") } == ["New"])
  }

  @Test("a linked device's raise that could not be taken is taken when its frame comes again")
  func mainRetriesARaise() async throws {
    effects.failSettings(true)
    await #expect(throws: (any Error).self) {
      try await apply([.settings(SyncSettingsState(rev: 3, level: "maximum"))])
    }
    effects.failSettings(false)

    try await apply([.settings(SyncSettingsState(rev: 3, level: "maximum"))])

    #expect(effects.events == ["settings - maximum", "tell"])
  }

  @Test("a level that could not be taken leaves the other items of its frame applied")
  func otherItemsSurvive() async throws {
    try await pairMain()
    effects.failSettings(true)

    await #expect(throws: (any Error).self) {
      try await apply([
        .settings(SyncSettingsState(rev: 3, level: "maximum")),
        .conv(SyncConversationState(conv: Self.chat, rev: 4, muteUntil: 0, archived: true)),
      ])
    }

    let row = try #require(try await db.conversations.getConversationById(Self.chat))
    #expect(row.isArchived)
  }

  /// A `sync` frame as written by another app, from its literal body.
  private func apply(literal body: String) async throws {
    try await applier.applySync(
      messageJson: ControlEnvelope.frame(
        .sync, body: JSONObject(parsing: body), from: Self.linkPeer, to: Self.linkOurs))
  }

  // Android names the middle level "tor" here, this app "medium"
  @Test(
    "the middle level is taken under either app's name, and no other name is",
    arguments: [("tor", PrivacyLevel.tor), ("medium", .tor), ("Tor", nil), ("onion", nil)])
  func eitherName(name: String, level: PrivacyLevel?) async throws {
    try await pairMain()

    try await apply(literal: #"{"items":[{"t":"settings","rev":7,"level":"\#(name)"}]}"#)

    let index = level.flatMap(PrivacyLevel.allCases.firstIndex(of:))
    #expect(try await db.deviceStore.mainLevel() == index)
    #expect(effects.events == (level == nil ? [] : ["level moved", "settings - tor"]))
  }

  @Test(
    "a linked device's raise is kept when it fails and let go once taken, under either app's name",
    arguments: [("tor", PrivacyLevel.tor), ("medium", .tor), ("Tor", nil), ("onion", nil)])
  func linkedRaiseUnderEitherName(name: String, level: PrivacyLevel?) async throws {
    let literal = #"{"items":[{"t":"settings","rev":7,"level":"\#(name)"}]}"#
    let index = level.flatMap(PrivacyLevel.allCases.firstIndex(of:))
    effects.failSettings(true)
    if level == nil {
      try await apply(literal: literal)
    } else {
      await #expect(throws: (any Error).self) { try await apply(literal: literal) }
    }
    #expect(try await db.deviceStore.untakenLevel() == index)

    effects.failSettings(false)
    effects.reset()
    try await apply(literal: literal)

    #expect(effects.events.first == (level == nil ? "tell" : "settings - tor"))
    #expect(try await db.deviceStore.untakenLevel() == nil)
  }

  @Test("a raise the main device could not take is kept for the next session")
  func untakenKept() async throws {
    let maximum = try #require(PrivacyLevel.allCases.firstIndex(of: .maximum))
    effects.failSettings(true)

    await #expect(throws: (any Error).self) {
      try await apply([.settings(SyncSettingsState(rev: 3, level: "maximum"))])
    }

    #expect(try await db.deviceStore.untakenLevel() == maximum)
  }

  @Test("local-delete removes the messages here and nothing else")
  func localDelete() async throws {
    try await db.store(
      message("m1", in: Self.chat, from: Self.peer, at: 400, status: .delivered).with(wireId: "w1"))
    try await db.store(
      message("m2", in: Self.chat, from: Self.peer, at: 410, status: .delivered).with(wireId: "w2"))
    try await apply([.localDelete(conv: Self.chat, ids: ["w1", "missing"])])

    #expect(try await db.messages.getMessageById("m1") == nil)
    #expect(try await db.messages.getMessageById("m2") != nil)
  }

  @Test("a recv of a peer message goes through the handlers; a stranger's does not")
  func recv() async throws {
    try await db.deviceStore.putOwnDevice(
      OwnDeviceRecord(
        id: "main", name: "phone", platform: "android", main: true, linkOurDid: "m-ours",
        linkPeerDid: "m-peer"))
    let relayed = inner("m1", .basicMessage, "hi", at: 700)
    let recv = SyncItem.recv(conv: Self.chat, from: Self.peer, receivedAt: 700, inner: relayed)
    let stranger = SyncItem.recv(
      conv: Self.chat, from: "did:peer:2.EzNobody", receivedAt: 700, inner: relayed)
    let kind = SyncItem.recv(
      conv: Self.chat, from: Self.peer, receivedAt: 700, inner: inner("m2", .groupLeave, "{}"))
    try await applier.applySync(
      messageJson: SyncBody.frameOf([recv, stranger, kind], from: "m-peer", to: "m-ours"))

    #expect(effects.events.count == 1)
    #expect(effects.events.first?.hasPrefix("inbound ") == true)
    #expect(effects.events.first?.contains(Self.peer) == true)
  }

  @Test(
    "a relayed call start, name and picture of a person or of a group go through the handlers",
    arguments: [DIDCommType.gcallStart, .profile, .groupInfo])
  func relayedFrames(type: DIDCommType) async throws {
    try await db.deviceStore.putOwnDevice(
      OwnDeviceRecord(
        id: "main", name: "phone", platform: "android", main: true, linkOurDid: "m-ours",
        linkPeerDid: "m-peer"))
    let start = SyncItem.recv(
      conv: Self.chat, from: Self.peer, receivedAt: 700, inner: inner("m1", type, "{}"))

    try await applier.applySync(
      messageJson: SyncBody.frameOf([start], from: "m-peer", to: "m-ours"))

    #expect(effects.events.map { $0.hasPrefix("inbound ") } == [true])
  }

  @Test("a frame from a DID that is no own device changes nothing")
  func strangerFrame() async throws {
    try await apply(
      [.sent(conv: Self.chat, inner: inner("w1", .basicMessage, "hello"))], from: "somebody")

    #expect(try await db.messages.findBySenderAndWireId(senderDid: Self.ours, wireId: "w1") == nil)
  }

  // MARK: - Main device replaced

  private static let mainOurs = "main-ours"
  private static let mainPeer = "main-peer"

  /// This device is a linked one: its main device is `m1`, which sends over its own link pair.
  private func givenMainReplaced() async throws {
    try await db.deviceStore.putOwnDevice(
      OwnDeviceRecord(
        id: "m1", name: "phone", platform: "android", main: true, linkOurDid: Self.mainOurs,
        linkPeerDid: Self.mainPeer))
    #expect(
      try await db.deviceStore.markMainReplaced(
        ourLinkDid: Self.mainOurs, mainLinkDid: Self.mainPeer))
  }

  private func fromMain(_ items: [SyncItem]) async throws {
    try await applier.applySync(
      messageJson: SyncBody.frameOf(items, from: Self.mainPeer, to: Self.mainOurs))
  }

  @Test("a replaced main device is read for nothing, unlink and account-delete included")
  func replacedMainIsDropped() async throws {
    try await givenMainReplaced()

    try await fromMain([
      .sent(conv: Self.chat, inner: inner("w1", .basicMessage, "hello", at: 900)),
      LinkItems.bare(.unlink), LinkItems.bare(.accountDelete),
    ])

    #expect(effects.events.isEmpty)
    #expect(
      try await db.messages.findBySenderAndWireId(senderDid: Self.ours, wireId: "w1") == nil)
  }

  @Test("once the person confirms, the main device is read again")
  func confirmedMainIsRead() async throws {
    try await givenMainReplaced()
    let leaver = RecordingLeaver()
    let replacement = MainReplacement(store: db.deviceStore, leaver: leaver)
    #expect(await replacement.isPending())

    await replacement.confirm()
    try await fromMain([LinkItems.bare(.unlink)])

    #expect(!(await replacement.isPending()))
    #expect(effects.events == ["linking unlink"])
    #expect(leaver.count == 0)
  }

  @Test("leaving from the prompt closes this device's accounts")
  func leavingFromThePrompt() async throws {
    try await givenMainReplaced()
    let leaver = RecordingLeaver()

    await MainReplacement(store: db.deviceStore, leaver: leaver).unlink()

    #expect(leaver.count == 1)
  }

  @Test("an item this sender may not send is dropped and the rest of the frame is applied")
  func mayNotSend() async throws {
    try await apply([
      .recv(
        conv: Self.chat, from: Self.peer, receivedAt: 1, inner: inner("m1", .basicMessage, "x")),
      .read(conv: Self.chat, until: 1_000),
    ])

    #expect(effects.events == ["readElsewhere"])
  }
}

/// A `DeviceLeaver` that counts the times it was asked to leave.
final class RecordingLeaver: DeviceLeaver {
  private let times = OSAllocatedUnfairLock(initialState: 0)

  var count: Int { times.withLock { $0 } }

  func leave(notice: ErasedNotice?) async { times.withLock { $0 += 1 } }
}

/// What the effects of a `SyncApplier` were asked to do.
final class EffectLog: Sendable {
  private let lines = OSAllocatedUnfairLock(initialState: [String]())

  private let settingsFail = OSAllocatedUnfairLock(initialState: false)

  func add(_ line: String) { lines.withLock { $0.append(line) } }

  func reset() { lines.withLock { $0 = [] } }

  func failSettings(_ fails: Bool) { settingsFail.withLock { $0 = fails } }

  private let telling = OSAllocatedUnfairLock<(@Sendable () async -> Void)?>(initialState: nil)

  func onTell(_ action: @escaping @Sendable () async -> Void) { telling.withLock { $0 = action } }

  func told() async { await telling.withLock { $0 }?() }

  private let takeover = OSAllocatedUnfairLock<(@Sendable () async -> Void)?>(initialState: nil)

  func onTakeover(_ action: @escaping @Sendable () async -> Void) {
    takeover.withLock { $0 = action }
  }

  func takingOver() async { await takeover.withLock { $0 }?() }

  func settings(_ line: String) throws {
    if settingsFail.withLock({ $0 }) { throw CancellationError() }
    add(line)
  }

  var events: [String] { lines.withLock { $0 } }
}

extension Message {
  fileprivate func with(wireId: String) -> Message {
    var copy = self
    copy.wireId = wireId
    return copy
  }
}
