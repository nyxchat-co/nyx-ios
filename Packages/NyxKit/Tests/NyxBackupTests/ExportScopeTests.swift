import Foundation
import NyxArchiveFormat
import NyxDomain
import NyxFixtures
import NyxNavia
import NyxProtocol
import Testing

@testable import NyxBackup

/// The whistle exclusion: the privacy-critical path of the archive. Ported from nyx-android's
/// `ExportScopeTest`, and held to the answers nyx-android's own `ExportScope` gives for the
/// DIDs, secrets, entries and rows of `backup_archive_fixture.json`, which include the cases where
/// Kotlin's code-unit comparison and Swift's canonical equivalence disagree.
@Suite(.timeLimit(.minutes(2)))
final class ExportScopeTests {
  private let kit: BackupKit

  init() throws {
    kit = try BackupKit()
  }

  deinit {
    kit.close()
  }

  private func scope() async throws -> ExportScope {
    let pending = kit.navia.values("pending_whistles")
    let accounts = try kit.navia.values("whistle_accounts").map(ExportScope.whistleAccountDid)
    let connections = kit.navia.values("pending_connections")
    return try await kit.backupDatabase.readSnapshot { session in
      try ExportScope.load(
        session: session, pendingWhistleValues: pending, whistleAccountDids: accounts,
        pendingConnectionValues: connections, mediatorDid: Seed.me)
    }
  }

  @Test("the link scope carries the directory and chats and no message, secret or navia entry")
  func linkScope() async throws {
    let scope = try await scope().link()
    let names = Set(scope.tables.map(\.name))

    #expect(names.contains("contacts") && names.contains("conversations"))
    #expect(names.contains("contact_pictures"))
    #expect(!names.contains("messages") && !names.contains("attachments"))
    #expect(scope.tables.first { $0.name == "own_devices" }?.condition == "0 = 1")
    #expect(!scope.keepSecret("any-secret"))
    #expect(!scope.keepNaviaEntry(category: "keys", key: "k", value: [1]))
  }

  @Test("the history scope is an allow-list of the message tables and carries no secret or entry")
  func historyScope() async throws {
    let scope = try await scope().history()

    #expect(
      scope.tables.map(\.name) == [
        "messages", "message_reactions", "link_preview_thumbs", "message_recipients",
        "attachments", "attachment_previews",
      ])
    #expect(!scope.keepSecret("any-secret"))
    #expect(!scope.keepNaviaEntry(category: "keys", key: "k", value: [1]))
  }

  private func rowsKept(_ table: String) async throws -> [ArchiveRow] {
    let scope = try await scope()
    let spec = try #require(scope.tables.first { $0.name == table })
    let rows = try await kit.backupDatabase.readSnapshot { try $0.rows(spec.selectSQL) }
    return rows.filter { scope.keepRow(spec, $0) }
  }

  private func texts(_ rows: [ArchiveRow], _ column: String) -> [String] {
    rows.compactMap { row in
      if case .text(let text)? = row[column] { text } else { nil }
    }
  }

  @Test(
    "should carry every table of the real schema except the excluded ones, and none by accident")
  func decidesEveryTable() async throws {
    // The exported schema of the newest version is what the database builds, so a new entity shows
    // up here
    let root = try JSONObject(
      parsing: String(decoding: Fixtures.data("room_38.json"), as: UTF8.self))
    let entities = try #require(root.optJSONObject("database")?.optJSONArray("entities"))
    let inSchema = Set(
      try (0..<entities.count).map { index in
        try #require(entities.optJSONObject(index)).getString("tableName")
      })
    let decided = Set(ExportScope.tables.map(\.name)).union(ExportScope.excludedTables)
    // The tables Android's schema does not have, which hold what it keeps as a column of
    // `group_members` and `group_leave_outbox`, and the one iOS does not have
    let iosOnly: Set<String> = [
      "group_member_moves", "group_leave_delay", "ring_tokens", "ring_given",
    ]
    let androidOnly: Set<String> = ["pay_parked"]

    // A new table forces a decision here: carry it, or exclude it on purpose. `hidden_code` is the
    // secret code's tag, which stays on the device, and `account` the profile, which travels in
    // the settings record.
    #expect(inSchema.subtracting(androidOnly) == decided.subtracting(iosOnly))
    #expect(try await kit.tableNames() == decided)
    #expect(
      ExportScope.excludedTables == [
        "whistle_features", "inbox_journal", "pending_invitations", "message_pending_ops",
        "group_pending_frames", "chat_delete_outbox", "hidden_code", "account", "ratchet_accounts",
        "ratchet_sessions", "ratchet_peers", "calls", "call_seen", "pay_tokens",
        "pay_pending_issue",
        "pay_funded", "group_member_moves", "group_leave_delay", "group_calls", "spares_in",
        "spares_out", "sync_outbox", "sync_revs", "ring_tokens", "ring_given", "pending_unlinks",
        "device_closings",
        "diag_event", "group_ring_keys",
      ])
    // The log is never carried
    #expect(!ExportScope.tables.map(\.name).contains("calls"))
    #expect(ExportScope.tables.count == Set(ExportScope.tables.map(\.name)).count)
  }

  @Test("should list the tables in foreign key order")
  func foreignKeyOrder() {
    let order = ExportScope.tables.map(\.name)
    func before(_ parent: String, _ child: String) {
      #expect(
        (order.firstIndex(of: parent) ?? .max) < (order.firstIndex(of: child) ?? .min),
        "\(parent) before \(child)")
    }
    before("conversations", "messages")
    before("conversations", "contact_pictures")
    before("messages", "message_reactions")
    before("conversations", "message_control_outbox")
    before("conversations", "message_tombstones")
    before("messages", "link_preview_thumbs")
    before("messages", "message_recipients")
    before("messages", "attachments")
    before("attachments", "attachment_previews")
  }

  @Test(
    "should leave out a whistle conversation, its messages, attachments, previews, thumbs and recipients"
  )
  func leavesOutWhistleThreads() async throws {
    try await Seed.populate(kit, whistle: true)

    #expect(try await texts(rowsKept("conversations"), "id").sorted() == ["c-direct", "c-group"])
    #expect(try await Set(texts(rowsKept("messages"), "id")) == ["m1", "m2", "m3", "g1"])
    #expect(try await texts(rowsKept("link_preview_thumbs"), "message_id") == ["m1"])
    #expect(try await texts(rowsKept("message_recipients"), "message_id") == ["g1"])
    #expect(try await texts(rowsKept("attachments"), "id") == ["att-1"])
    #expect(try await texts(rowsKept("attachment_previews"), "attachment_id") == ["att-1"])
  }

  @Test("should keep the pictures of a direct chat and a group and ours, and leave out a whistle's")
  func keepsPictures() async throws {
    try await Seed.populate(kit, whistle: true)
    for id in ["c-direct", "c-group", "c-whistle"] {
      try await kit.put(
        "conversation_avatars",
        ["conversation_id": .text(id), "jpeg": .blob([0xFF, 0xD8, 0xFF, 1])])
    }
    try await kit.put("account_avatar", ["id": 0, "jpeg": .blob([0xFF, 0xD8, 0xFF, 2])])
    try await kit.put(
      "contact_pictures",
      ["conversation_id": "c-whistle", "jpeg": .blob([0xFF, 0xD8, 0xFF, 4]), "rev": 1])

    #expect(
      try await texts(rowsKept("conversation_avatars"), "conversation_id").sorted() == [
        "c-direct", "c-group",
      ])
    #expect(try await rowsKept("account_avatar").count == 1)
    #expect(try await texts(rowsKept("contact_pictures"), "conversation_id") == ["c-direct"])
  }

  @Test("should leave out the contact of a whistle DID")
  func leavesOutWhistleContacts() async throws {
    try await Seed.populate(kit, whistle: true)
    Seed.naviaStore(kit, whistle: true)

    #expect(try await texts(rowsKept("contacts"), "did") == [Seed.bob])
  }

  @Test("should leave out a conversation whose type is unknown or missing")
  func leavesOutUnknownTypes() async throws {
    try await kit.put(
      "conversations",
      [
        "id": "c-odd", "display_name": "odd",
        "participants": BackupKit.participants("did:peer:odd-me", "did:peer:odd-peer"),
        "unread_count": 0, "is_pinned": false, "muted_until": nil, "timestamp": 1,
        "type": "SOMETHING_NEW", "status": "ACTIVE",
      ])
    try await kit.put(
      "messages",
      [
        "id": "odd-1", "wire_id": "odd-1", "conversation_id": "c-odd", "sender_id": "x",
        "wire_sender_id": "x", "content": "c", "timestamp": 1, "status": "SENT", "type": "TEXT",
      ])

    #expect(try await rowsKept("conversations").isEmpty)
    #expect(try await rowsKept("messages").isEmpty)
    #expect(try await !scope().keepSecret("did:peer:odd-me#key-1"))
  }

  @Test(
    "should keep group rows, including an invite for a group with no conversation yet, and drop rows of a non group conversation"
  )
  func groupRows() async throws {
    try await Seed.populate(kit, whistle: true)
    try await kit.put(
      "group_members",
      [
        "group_id": "c-whistle", "group_did": "did:peer:x", "display_name": "x",
        "is_self": false, "added_at": 1, "added_by_did": nil, "left_at": nil,
        "left_reason": nil, "admin_did": nil,
      ])

    #expect(try await texts(rowsKept("group_members"), "group_id") == ["c-group"])
    #expect(try await texts(rowsKept("incoming_group_invites"), "group_id") == ["g-pending"])
  }

  @Test("an invite that waits for its turn is in no backup and no link snapshot")
  func leavesOutQueuedInvites() async throws {
    try await Seed.populate(kit, whistle: false)
    for (id, status) in [("sent-invite", "PENDING"), ("waiting-invite", "QUEUED")] {
      try await kit.put(
        "group_invites",
        [
          "id": .text(id), "group_id": "c-group", "invitee_pairwise_did": .text(Seed.bob),
          "inviter_group_did": .text(Seed.me), "nonce": .text(id), "contact_name": "Bob",
          "created_at": 1500, "status": .text(status), "accepter_group_did": nil,
        ])
    }

    let full = try await scope()
    for carried in [full, full.link()] {
      let spec = try #require(carried.tables.first { $0.name == "group_invites" })
      let rows = try await kit.backupDatabase.readSnapshot { try $0.rows(spec.selectSQL) }
      let ids = texts(rows.filter { carried.keepRow(spec, $0) }, "id")
      #expect(ids.contains("sent-invite"))
      #expect(!ids.contains("waiting-invite"))
    }
  }

  @Test("should leave out a disappearing message and a view-once one, and what hangs off them")
  func leavesOutTimedAndViewOnceMessages() async throws {
    try await Seed.populate(kit, whistle: false)
    try await kit.put(
      "messages",
      [
        "id": "timed", "wire_id": "timed", "conversation_id": "c-direct",
        "sender_id": .text(Seed.bob), "wire_sender_id": .text(Seed.bob), "content": "x",
        "timestamp": 1500, "status": "DELIVERED", "type": "TEXT", "ttl_secs": 60,
      ])
    try await kit.put(
      "messages",
      [
        "id": "once", "wire_id": "once", "conversation_id": "c-direct",
        "sender_id": .text(Seed.bob), "wire_sender_id": .text(Seed.bob), "content": "x",
        "timestamp": 1500, "status": "DELIVERED", "type": "TEXT", "view_once": true,
      ])
    for id in ["timed", "once"] {
      try await kit.put(
        "message_reactions",
        ["message_id": .text(id), "reactor_did": .text(Seed.bob), "emoji": "👍", "at": 1501])
      try await kit.put(
        "message_recipients",
        [
          "message_id": .text(id), "recipient_did": .text(Seed.bob), "status": "DELIVERED",
          "updated_at": 1502,
        ])
      // what hangs off the row: its item, the item's preview, the link thumb and the file
      let item = Seed.attachment("att-\(id)", id, 0, "AVAILABLE", localFile: "\(id).nyxb")
      try await kit.put(item.table, item.values)
      try await kit.put(
        "attachment_previews",
        ["attachment_id": .text("att-\(id)"), "thumb": .blob([1]), "waveform": nil])
      try await kit.put("link_preview_thumbs", ["message_id": .text(id), "thumb": .blob([2])])
    }
    // a message that stays, with a reaction that goes with it
    try await kit.put(
      "message_reactions",
      ["message_id": "m1", "reactor_did": .text(Seed.bob), "emoji": "👍", "at": 1503])

    #expect(try await Set(texts(rowsKept("messages"), "id")) == ["m1", "m2", "m3", "g1"])
    #expect(try await texts(rowsKept("message_reactions"), "message_id") == ["m1"])
    #expect(try await !texts(rowsKept("message_recipients"), "message_id").contains("timed"))
    #expect(try await !texts(rowsKept("message_recipients"), "message_id").contains("once"))
    #expect(try await !texts(rowsKept("attachments"), "message_id").contains("timed"))
    #expect(try await !texts(rowsKept("attachments"), "message_id").contains("once"))
    #expect(try await texts(rowsKept("attachment_previews"), "attachment_id") == ["att-1"])
    #expect(try await !texts(rowsKept("link_preview_thumbs"), "message_id").contains("timed"))
    #expect(try await !texts(rowsKept("link_preview_thumbs"), "message_id").contains("once"))
    // the file list the exporter reads carries neither item's file
    let files = try await kit.backupDatabase.readSnapshot { session in
      var names: [String] = []
      try session.forEachRow(ExportScope.attachmentFilesSQL) { row in
        if case .text(let name)? = row.columns.first?.value { names.append(name) }
      }
      return names
    }
    #expect(files.contains("11111111-1111.nyxb"))
    #expect(!files.contains("timed.nyxb"))
    #expect(!files.contains("once.nyxb"))
  }

  @Test(
    "should leave out a scheduled message and what hangs off it, which restored elsewhere would be sent there too"
  )
  func leavesOutScheduledMessage() async throws {
    try await Seed.populate(kit, whistle: false)
    for (id, status) in [("sent", "SENT"), ("later", "SCHEDULED")] {
      try await kit.put(
        "messages",
        [
          "id": .text(id), "wire_id": .text(id), "conversation_id": "c-direct",
          "sender_id": .text(Seed.bob), "wire_sender_id": .text(Seed.bob), "content": "x",
          "timestamp": 1500, "status": .text(status), "type": "TEXT",
        ])
      try await kit.put(
        "message_reactions",
        ["message_id": .text(id), "reactor_did": .text(Seed.bob), "emoji": "👍", "at": 1501])
      let item = Seed.attachment("att-\(id)", id, 0, "AVAILABLE", localFile: "\(id).nyxb")
      try await kit.put(item.table, item.values)
    }

    let kept = try await texts(rowsKept("messages"), "id")
    #expect(kept.contains("sent"))
    #expect(!kept.contains("later"))
    #expect(try await !texts(rowsKept("message_reactions"), "message_id").contains("later"))
    #expect(try await texts(rowsKept("message_reactions"), "message_id").contains("sent"))
    #expect(try await !texts(rowsKept("attachments"), "message_id").contains("later"))
    #expect(try await texts(rowsKept("attachments"), "message_id").contains("sent"))
  }

  @Test("should carry the control outbox and the tombstones of a plain conversation only")
  func carriesControlRowsOfPlainConversations() async throws {
    try await Seed.populate(kit, whistle: true)
    for conversation in ["c-direct", "c-whistle"] {
      try await kit.put(
        "message_control_outbox",
        [
          "kind": "reaction", "conversation_id": .text(conversation),
          "target_sender_did": .text(Seed.bob), "target_wire_id": "m1",
          "recipient_did": .text(Seed.bob), "queued_at": 1,
        ])
      try await kit.put(
        "message_tombstones",
        [
          "sender_did": .text(Seed.bob), "message_id": .text("gone-\(conversation)"),
          "conversation_id": .text(conversation), "created_at": 1,
        ])
    }
    try await kit.put(
      "message_pending_ops",
      [
        "target_sender_did": .text(Seed.bob), "target_wire_id": "later", "kind": "reaction",
        "actor_did": .text(Seed.bob), "conversation_id": "c-direct", "payload": "{}", "at": 1,
        "received_at": 1,
      ])

    #expect(try await texts(rowsKept("message_control_outbox"), "conversation_id") == ["c-direct"])
    #expect(try await texts(rowsKept("message_tombstones"), "conversation_id") == ["c-direct"])
    #expect(try await !scope().tables.contains { $0.name == "message_pending_ops" })
    #expect(ExportScope.excludedTables.contains("message_pending_ops"))
  }

  @Test("should never carry the call log")
  func neverCarriesTheCallLog() async throws {
    #expect(try await !scope().tables.contains { $0.name == "calls" || $0.name == "call_seen" })
    #expect(ExportScope.excludedTables.isSuperset(of: ["calls", "call_seen"]))
  }

  @Test("should carry the device lists, the devices and the own devices, and no spare or outbox")
  func carriesTheDeviceTablesButNotTheSpares() async throws {
    try await kit.put(
      "device_lists",
      [
        "root_did": .text(Seed.bob), "own": 0, "version": 7, "tag": "dGFn", "blob": .blob([1, 2]),
      ])
    try await kit.put(
      "devices",
      [
        "root_did": .text(Seed.bob), "device_did": "did:peer:2.dev", "ik": .blob([3]),
        "this_device": 0,
      ])
    try await kit.put(
      "own_devices",
      [
        "id": "d1", "name": "Laptop", "platform": "desktop", "main": 0,
        "link_our_did": "did:peer:2.l1", "link_peer_did": "did:peer:2.l2",
      ])

    #expect(try await texts(rowsKept("device_lists"), "root_did") == [Seed.bob])
    #expect(try await texts(rowsKept("devices"), "device_did") == ["did:peer:2.dev"])
    #expect(try await texts(rowsKept("own_devices"), "id") == ["d1"])
    #expect(
      try await !scope().tables.contains {
        ["spares_in", "spares_out", "sync_outbox"].contains($0.name)
      })
    #expect(ExportScope.excludedTables.isSuperset(of: ["spares_in", "spares_out", "sync_outbox"]))
  }

  @Test("should carry the secret of the link DID of an own device, and none of its peer's")
  func carriesTheLinkDidSecret() async throws {
    try await kit.put(
      "own_devices",
      [
        "id": "d1", "name": "Laptop", "platform": "desktop", "main": 0,
        "link_our_did": "did:peer:2.l1", "link_peer_did": "did:peer:2.l2",
      ])

    let scope = try await scope()
    #expect(scope.keepSecret("did:peer:2.l1#key-1"))
    #expect(!scope.keepSecret("did:peer:2.l2#key-1"))
  }

  @Test("should carry the activation codes and no other row of the wallet, tokens included")
  func carriesTheActivationCodesOnly() async throws {
    let current = Int64(Date().timeIntervalSince1970 * 1000)
    try await kit.put(
      "pay_tokens",
      [
        "id": 1, "epoch": .text(PayEpoch(unixMillis: current).id), "token": .blob([1, 2, 3]),
        "state": 0,
      ])
    try await kit.put("pay_codes", ["code": "code-1", "kind": "code"])
    try await kit.put("pay_codes", ["code": "code-1", "kind": "promo"])
    try await kit.put(
      "pay_funded", ["did": "did:peer:2.a", "kind": "in", "epoch": "2026-12", "socket": "main"])
    try await kit.put(
      "pay_pending_issue",
      ["epoch": "2026-12", "state": .blob([1]), "request": .blob([2])])

    #expect(try await !scope().tables.contains { $0.name == "pay_tokens" })
    #expect(try await texts(rowsKept("pay_codes"), "kind") == ["code", "promo"])
    #expect(
      ExportScope.excludedTables.isSuperset(of: [
        "pay_tokens", "pay_pending_issue", "pay_funded",
      ]))
  }

  @Test("should carry a mailbox of a plain chat or of none yet, and leave out a whistle's")
  func carriesMailboxesOfPlainChats() async throws {
    try await Seed.populate(kit, whistle: true)
    for (did, conversation) in [
      ("did:peer:2.m-direct", "c-direct"), ("did:peer:2.m-none", nil),
      ("did:peer:2.m-whistle", "c-whistle"),
    ] as [(String, String?)] {
      try await kit.put(
        "mailboxes",
        [
          "did": .text(did), "conversation": conversation.map(RowValue.text) ?? .null,
          "wake_key": .blob([1]), "state": "active",
        ])
    }

    #expect(
      try await texts(rowsKept("mailboxes"), "did").sorted() == [
        "did:peer:2.m-direct", "did:peer:2.m-none",
      ])
  }

  @Test("should never carry the inbound journal or the waiting invitations")
  func neverCarriesTheJournalOrTheWaitingInvitations() async throws {
    try await Seed.populate(kit, whistle: true)
    #expect(try await kit.count("inbox_journal") == 2)
    #expect(try await kit.count("pending_invitations") == 1)
    let carried = try await scope().tables.map(\.name)
    #expect(!carried.contains("inbox_journal") && !carried.contains("pending_invitations"))
    #expect(ExportScope.excludedTables.isSuperset(of: ["inbox_journal", "pending_invitations"]))
  }

  @Test("should never carry the ratchet accounts, sessions or pinned peer keys")
  func neverCarriesTheRatchetState() async throws {
    try await kit.put(
      "ratchet_accounts",
      [
        "our_did": .text("did:peer:me-p"), "account": .blob([UInt8](repeating: 0, count: 8)),
        "created_at": .integer(1),
      ])
    try await kit.put(
      "ratchet_sessions",
      [
        "session_id": .text("s1"), "our_did": .text("did:peer:me-p"),
        "peer_did": .text("did:peer:bob-p"), "session": .blob([UInt8](repeating: 0, count: 8)),
        "created_at": .integer(1), "last_rx_at": .integer(1),
      ])
    try await kit.put(
      "ratchet_peers",
      [
        "our_did": .text("did:peer:me-p"), "peer_did": .text("did:peer:bob-p"),
        "peer_ik": .blob([UInt8](repeating: 0, count: 32)), "last_init_time": .integer(0),
        "init_sent_at": .integer(0),
      ])
    #expect(try await kit.count("ratchet_accounts") == 1)
    #expect(try await kit.count("ratchet_sessions") == 1)
    #expect(try await kit.count("ratchet_peers") == 1)
    #expect(try await !scope().tables.contains { $0.name.hasPrefix("ratchet_") })
    #expect(
      ExportScope.excludedTables.isSuperset(of: [
        "ratchet_accounts", "ratchet_sessions", "ratchet_peers",
      ]))
  }

  @Test("should never carry whistle_features")
  func neverCarriesWhistleFeatures() async throws {
    try await Seed.populate(kit, whistle: true)
    #expect(try await kit.count("whistle_features") == 1)
    #expect(try await !scope().tables.contains { $0.name == "whistle_features" })
  }

  @Test(
    "should keep out every secret of a whistle DID, from the conversation and from a pending record"
  )
  func keepsOutWhistleSecrets() async throws {
    try await Seed.populate(kit, whistle: true)
    Seed.naviaStore(kit, whistle: true)
    let scope = try await scope()

    #expect(!scope.keepSecret("\(Seed.whistleMe)#key-1"))
    #expect(!scope.keepSecret("\(Seed.whistleMe)#key-2"))
    #expect(!scope.keepSecret("\(Seed.org)#key-1"))
    #expect(!scope.keepSecret("\(Seed.opener)#key-1"))
    #expect(scope.keepSecret("\(Seed.me)#key-1"))
    #expect(scope.keepSecret("did:peer:me-g#key-2"))
    #expect(scope.keepSecret("did:peer:invite#key-1"))
  }

  @Test(
    "should not carry an orphaned key that no carried row names, a whistle key whose rows are gone included"
  )
  func orphanedKeys() async throws {
    try await Seed.populate(kit, whistle: false)
    Seed.naviaStore(kit, whistle: false)
    // A whistle thread was deleted: no conversation, no pending record, only its two keys remain
    kit.navia.put("secret", "did:peer:gone-whistle#key-1", "k1")
    kit.navia.put("secret", "did:peer:gone-whistle#key-2", "k2")
    let scope = try await scope()

    #expect(!scope.keepSecret("did:peer:gone-whistle#key-1"))
    #expect(!scope.keepSecret("did:peer:gone-whistle#key-2"))
    #expect(!scope.keepSecret("did:peer:orphan#key-1"))
    #expect(scope.keepSecret("\(Seed.me)#key-1"))
  }

  @Test("should leave out a secret it cannot classify")
  func unclassifiableSecrets() async throws {
    let scope = try await scope()
    #expect(!scope.keepSecret("not-a-did-key"))
    #expect(!scope.keepSecret(""))
    #expect(!scope.keepSecret("#key-1"))
    #expect(!scope.keepSecret("did:#key-1"))
    #expect(!scope.keepSecret(Seed.me))
  }

  @Test("should drop a carried navia entry that names a whistle DID")
  func dropsNaviaEntryNamingWhistleDid() {
    let scope = ExportScope.of(whistle: [Seed.whistleMe])
    #expect(
      !scope.keepNaviaEntry(
        category: "pending_connections", key: "k",
        value: Array("{\"did\":\"\(Seed.whistleMe)\"}".utf8)))
    #expect(
      scope.keepNaviaEntry(
        category: "pending_connections", key: "k", value: Array("{\"did\":\"\(Seed.bob)\"}".utf8)))
  }

  @Test("should carry the note to self, its messages and attachments, as a plain conversation")
  func carriesTheNote() async throws {
    try await Seed.populate(kit, whistle: true)
    try await kit.put(
      "conversations",
      [
        "id": "c-note", "display_name": nil, "participants": BackupKit.participants("note-me"),
        "unread_count": 0, "is_pinned": true, "muted_until": nil, "timestamp": 5,
        "type": "NOTE_TO_SELF", "status": "ACTIVE",
      ])
    try await kit.put(
      "messages",
      [
        "id": "note-1", "wire_id": "note-1", "conversation_id": "c-note", "sender_id": "note-me",
        "wire_sender_id": "note-me", "content": "remember", "timestamp": 5, "status": "SENT",
        "type": "TEXT",
      ])

    #expect(
      try await texts(rowsKept("conversations"), "id").sorted() == [
        "c-direct", "c-group", "c-note",
      ])
    #expect(try await texts(rowsKept("messages"), "id").contains("note-1"))
    // The note's placeholder is no DID, so no key of the Navia store can be taken for it
    #expect(try await !scope().keepSecret("note-me#key-1"))
  }

  @Test("should stop the export when a whistle conversation's participants cannot be read")
  func unreadableParticipants() async throws {
    try await kit.put(
      "conversations",
      [
        "id": "c-bad", "display_name": "bad", "participants": "not json", "unread_count": 0,
        "is_pinned": false, "muted_until": nil, "timestamp": 1, "type": "WHISTLE",
        "status": "ACTIVE",
      ])
    await #expect(throws: ExportScopeError.self) { _ = try await scope() }
  }

  @Test("should stop the export when a pending whistle record cannot be read")
  func unreadablePendingRecord() async throws {
    kit.navia.put("pending_whistles", "n", "not json")
    await #expect(throws: ExportScopeError.self) { _ = try await scope() }
  }

  @Test("should take a closed whistle's DID from the registry value, whatever the key is")
  func takesRegistryDids() async throws {
    // The registry is keyed by a digest of the DID; the DID is in the value
    let did = "did:peer:2.closed-whistle"
    kit.navia.insert(
      "whistle_accounts", NaviaManager.whistleAccountKey(did),
      "{\"did\":\"\(did)\",\"established\":true}")
    let scope = try await scope()

    #expect(
      !scope.keepNaviaEntry(
        category: "pending_connections", key: "k", value: Array("{\"did\":\"\(did)\"}".utf8)))
    #expect(!scope.keepSecret("\(did)#key-1"))
    #expect(
      scope.keepNaviaEntry(
        category: "pending_connections", key: "k", value: Array("{\"did\":\"\(Seed.bob)\"}".utf8)))
  }

  @Test(
    "should read the DID of a stored whistle account record, and refuse any other value",
    arguments: [
      (#""{\"did\":\"did:peer:w\",\"established\":false}""#, "did:peer:w"),
      (#"{"did":"did:peer:w"}"#, nil),
      (#""{\"established\":true}""#, nil),
      (#""{\"did\":\"w\"}""#, nil),
      ("not json", nil),
    ] as [(String, String?)])
  func whistleAccountDids(value: String, did: String?) throws {
    if let did {
      #expect(try ExportScope.whistleAccountDid(Array(value.utf8)) == did)
    } else {
      #expect(throws: ExportScopeError.self) {
        try ExportScope.whistleAccountDid(Array(value.utf8))
      }
    }
  }

  // MARK: nyx-android's answers

  private func scopeFixture() throws -> JSONObject {
    let root = try JSONObject(
      parsing: String(decoding: Fixtures.data("backup_archive_fixture.json"), as: UTF8.self))
    return try #require(root.optJSONObject("scope"))
  }

  private func strings(_ array: JSONArray?) throws -> [String] {
    let array = try #require(array)
    return try (0..<array.count).map { try #require(array.opt($0)?.stringValue) }
  }

  @Test("the tables, their conditions, the excluded tables and the attachment query are Android's")
  func tablesMatchAndroid() throws {
    let fixture = try scopeFixture()
    let tables = try #require(fixture.optJSONArray("tables"))
    // `contact_pictures` is newer than the fixture's Android, where it stands at the same place,
    // after `conversation_avatars` and under its condition
    let added = try #require(ExportScope.tables.firstIndex { $0.name == "contact_pictures" })
    #expect(ExportScope.tables[added - 1].name == "conversation_avatars")
    #expect(ExportScope.tables[added].condition == ExportScope.tables[added - 1].condition)
    var carried = ExportScope.tables
    carried.remove(at: added)
    #expect(tables.count == carried.count)
    for index in 0..<tables.count {
      let expected = try #require(tables.optJSONObject(index))
      let table = carried[index]
      #expect(table.name.utf8.elementsEqual(try expected.getString("name").utf8))
      // The one condition of nyx-android's that is newer than the fixture
      let added = table.name == "group_invites" ? " AND status != 'QUEUED'" : ""
      #expect(table.condition == expected.optNonEmptyString("where").map { $0 + added })
      #expect(table.didColumn == expected.optNonEmptyString("did_column"))
    }
    // Android's `pay_parked` is the one table iOS has not; the two tables iOS keeps for what
    // Android has as the columns `moved_to` and `not_before` are carried in those columns
    #expect(
      ExportScope.excludedTables.subtracting([
        "group_member_moves", "group_leave_delay", "sync_revs", "ring_tokens", "ring_given",
        "pending_unlinks", "diag_event", "group_ring_keys", "device_closings",
      ])
        == Set(try strings(fixture.optJSONArray("excluded_tables"))).subtracting(["pay_parked"]))
    #expect(ExportScope.attachmentFilesSQL == (try fixture.getString("attachment_files_sql")))
    #expect(NaviaCategory.carried == (try strings(fixture.optJSONArray("carried_categories"))))
    #expect(NaviaCategory.pendingWhistles == (try fixture.getString("pending_whistles_category")))
    #expect(NaviaCategory.whistleAccounts == "whistle_accounts")
  }

  @Test("a secret is kept or left out as Android's scope has it, by code units")
  func secretsMatchAndroid() throws {
    let fixture = try scopeFixture()
    let scope = ExportScope.of(
      whistle: Set(try strings(fixture.optJSONArray("whistle_dids"))),
      own: Set(try strings(fixture.optJSONArray("own_dids"))))
    let secrets = try #require(fixture.optJSONArray("secrets"))

    for index in 0..<secrets.count {
      let item = try #require(secrets.optJSONObject(index))
      let id = try item.getString("id")
      #expect(
        scope.keepSecret(id) == item.optBoolean("keep"),
        "secret \(Array(id.utf8)) is kept as Android keeps it")
    }
  }

  @Test("a navia entry is kept or dropped as Android's scope has it, with and without whistle DIDs")
  func naviaEntriesMatchAndroid() throws {
    let fixture = try scopeFixture()
    let own = Set(try strings(fixture.optJSONArray("own_dids")))
    let scope = ExportScope.of(
      whistle: Set(try strings(fixture.optJSONArray("whistle_dids"))), own: own)
    let withoutWhistle = ExportScope.of(whistle: [], own: own)
    let entries = try #require(fixture.optJSONArray("navia_entries"))

    for index in 0..<entries.count {
      let item = try #require(entries.optJSONObject(index))
      let category = try item.getString("category")
      let key = try item.getString("key")
      let value = Self.bytes(hex: try item.getString("value"))
      #expect(
        scope.keepNaviaEntry(category: category, key: key, value: value) == item.optBoolean("keep"),
        "entry \(index) is kept as Android keeps it")
      #expect(
        withoutWhistle.keepNaviaEntry(category: category, key: key, value: value)
          == item.optBoolean("keep_without_whistle_dids"),
        "entry \(index) without whistle DIDs")
    }
  }

  @Test("a row is kept or left out by its DID column as Android's scope has it")
  func rowsMatchAndroid() throws {
    let fixture = try scopeFixture()
    let scope = ExportScope.of(
      whistle: Set(try strings(fixture.optJSONArray("whistle_dids"))),
      own: Set(try strings(fixture.optJSONArray("own_dids"))))
    let rows = try #require(fixture.optJSONArray("rows"))

    for index in 0..<rows.count {
      let item = try #require(rows.optJSONObject(index))
      let tableName = try item.getString("table")
      let table = try #require(ExportScope.tables.first { $0.name == tableName })
      let column = try #require(table.didColumn)
      let row: ArchiveRow
      switch item.opt("value") {
      case .string(let text)? where text == "absent column":
        row = ArchiveRow([.init("other", .text("x"))])
      case .string(let text)?:
        row = ArchiveRow([.init(column, .text(text))])
      case .integer(let number)?:
        row = ArchiveRow([.init(column, .integer(number))])
      default:
        row = ArchiveRow([.init(column, .null)])
      }
      #expect(
        scope.keepRow(table, row) == item.optBoolean("keep"),
        "row \(index) of \(tableName) is kept as Android keeps it")
    }
  }

  private static func bytes(hex: String) -> [UInt8] {
    let digits = Array(hex.utf8)
    return stride(from: 0, to: digits.count, by: 2).map { index in
      UInt8(String(decoding: digits[index..<(index + 2)], as: UTF8.self), radix: 16) ?? 0
    }
  }
}
