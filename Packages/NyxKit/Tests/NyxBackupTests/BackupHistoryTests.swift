import Foundation
import NyxArchiveFormat
import NyxDomain
import NyxProtocol
import Testing
import os

@testable import NyxBackup

/// The history a main device hands a linked one over the LAN: what the link snapshot left out of
/// each chat, filed into a device that is set up already.
@Suite(.timeLimit(.minutes(3)))
final class BackupHistoryTests {
  let main: BackupKit
  let linked: BackupKit

  init() throws {
    main = try BackupKit(prefs: BackupPrefs(strings: ["display_name": "Alice"]))
    linked = try BackupKit()
    linked.users.setupComplete = true
  }

  deinit {
    main.close()
    linked.close()
  }

  private func ids(_ kit: BackupKit, _ table: String, _ column: String = "id") async throws
    -> Set<String>
  {
    Set(
      try await kit.dump(table).compactMap { row in
        if case .text(let text)? = row[column] { text } else { nil }
      })
  }

  /// The chats the link snapshot gave the linked device: the same rows as the main device's.
  private func giveChats() async throws {
    try await linked.put(
      "conversations",
      [
        "id": "c-direct", "display_name": "Bob",
        "participants": BackupKit.participants(Seed.me, Seed.bob),
        "unread_count": 0, "is_pinned": false, "timestamp": 1000, "type": "DIRECT",
        "status": "ACTIVE",
      ])
  }

  @Test("the history carries the messages and their files and no setting, secret or other table")
  func filesTheMessagesAndTheirFiles() async throws {
    try await Seed.populate(main, whistle: false)
    Seed.naviaStore(main, whistle: false)
    try await giveChats()

    let summary = try await linked.restoreHistory(try await main.historyBackup())

    #expect(try await ids(linked, "messages") == ["m1", "m2", "m3"])
    #expect(try await ids(linked, "attachments") == ["att-1"])
    #expect(try await ids(linked, "attachment_previews", "attachment_id") == ["att-1"])
    #expect(try await ids(linked, "link_preview_thumbs", "message_id") == ["m1"])
    #expect(linked.attachmentFiles()["11111111-1111.nyxb"]?.count == 3000)
    #expect(summary.mediaFiles == 1)
    // nothing but those rows: no contact, no chat of the main device, no key, no setting
    #expect(try await linked.count("contacts") == 0)
    #expect(try await linked.count("group_members") == 0)
    #expect(linked.navia.isEmpty)
    #expect(linked.prefs.written == nil)
    #expect(linked.epoch.value == nil)
  }

  @Test("a contact item files a chat the device lacks, with its rows, and leaves one it holds")
  func filesAContactItem() async throws {
    try await Seed.populate(main, whistle: false)
    try await main.backupDatabase.write { session in
      try session.execute(
        "UPDATE conversations SET pair_secret = 'secret', draft_text = 'd' WHERE id = 'c-direct'")
    }
    let direct = try #require(await main.exporter().contactRow(of: "c-direct"))
    let group = try #require(await main.exporter().contactRow(of: "c-group"))
    #expect(direct.kind == ContactRow.direct && group.kind == ContactRow.group)
    // Held since the time the item says we joined
    guard case .text(let held) = BackupKit.participants(Seed.me) else { return }
    let sameJoin: RowValue = .text(
      held.replacingOccurrences(of: #""joinedAt":1"#, with: #""joinedAt":5"#))
    try await linked.put(
      "conversations",
      [
        "id": "c-group", "display_name": "Held", "participants": sameJoin,
        "unread_count": 0, "is_pinned": false, "timestamp": 1, "type": "GROUP", "status": "ACTIVE",
      ])

    let filed = try await linked.importer().fileContacts([direct, group], fromMain: true)

    #expect(filed == ["c-direct"])
    // Only the filed chat is marked as made after the link
    #expect(try await ids(linked, "sync_revs", "key") == ["new-chat:c-direct"])
    #expect(try await ids(linked, "contacts") == ["contact-bob"])
    #expect(try await ids(linked, "conversations") == ["c-direct", "c-group"])
    let chat = try await linked.dump("conversations").first { $0["id"] == .text("c-direct") }
    #expect(chat?["pair_secret"] == RowValue.null && chat?["draft_text"] == RowValue.null)
    #expect(try await linked.count("group_members") == 0)
    // The picture we put on a contact is no part of the item: a 1.0.x device drops an item with a
    // table it does not know
    #expect(!direct.data.contains { $0.contains("contact_pictures") })
    #expect(try await linked.count("contact_pictures") == 0)
  }

  /// The group g1 as its item carries it: joined at `joinedAt` under `did`, with Bob in it.
  private func membership(_ did: String, joinedAt: Int64) throws -> ContactRow {
    let participants: RowValue = .text(
      #"""
      [{"userId":"\#(did)","displayName":"n","avatarUrl":null,"role":"MEMBER",\#
      "joinedAt":\#(joinedAt),"isCurrentUser":true}]
      """#)
    func member(_ did: String, isSelf: Int64) -> ArchiveRow {
      ArchiveRow([
        .init("group_id", "g1"), .init("group_did", .text(did)), .init("display_name", "n"),
        .init("is_self", .integer(isSelf)), .init("added_at", .integer(joinedAt)),
      ])
    }
    let chat = ArchiveRow([
      .init("id", "g1"), .init("display_name", "Team"), .init("participants", participants),
      .init("unread_count", 0), .init("is_pinned", 0), .init("timestamp", 1),
      .init("type", "GROUP"), .init("status", "ACTIVE"),
    ])
    let tables = [
      ("conversations", [chat]),
      ("group_members", [member(did, isSelf: 1), member(Seed.bob, isSelf: 0)]),
    ]
    let data = try tables.map { table, rows in
      String(
        decoding: RowCodec.encodeRecord(table: table, rows: try rows.map(RowCodec.encodeRow)),
        as: UTF8.self)
    }
    return ContactRow(conv: "g1", kind: ContactRow.group, name: "Team", data: data)
  }

  @Test("a contact item of a group we are in answers the invites to it that wait here")
  func answersTheInvitesOfAFiledGroup() async throws {
    func invite(_ id: String, group: String, status: String) async throws {
      try await linked.put(
        "incoming_group_invites",
        [
          "id": .text(id), "group_id": .text(group), "inviter_group_did": "did:inviter",
          "inviter_pairwise_did": "did:ana", "inviter_name": "Ana", "nonce": .text(id),
          "received_at": 1, "status": .text(status),
        ])
    }
    func statuses() async throws -> [String] {
      try await linked.dump("incoming_group_invites").sorted {
        "\($0["id"] ?? .null)" < "\($1["id"] ?? .null)"
      }.map { if case .text(let status)? = $0["status"] { status } else { "" } }
    }
    try await invite("a", group: "g1", status: "PENDING")
    try await invite("b", group: "g1", status: "REVIVED")
    try await invite("c", group: "g1", status: "REJECTED")
    try await invite("d", group: "g2", status: "PENDING")
    let item = try membership("did:me-1", joinedAt: 100)

    #expect(try await linked.importer().fileContacts([item], fromMain: true) == ["g1"])
    #expect(try await statuses() == ["ACCEPTED", "ACCEPTED", "REJECTED", "PENDING"])

    // We left the group: an item of that membership answers no invite back into it
    try await linked.backupDatabase.write { session in
      try session.execute("UPDATE group_members SET left_at = 200 WHERE is_self = 1")
      try session.execute("UPDATE incoming_group_invites SET status = 'PENDING' WHERE id = 'a'")
    }
    #expect(try await linked.importer().fileContacts([item], fromMain: true).isEmpty)
    #expect(try await statuses().first == "PENDING")
  }

  @Test(
    "a direct chat that waited for its acceptance becomes active, on the main device's word alone",
    arguments: [
      ("PENDING", "ACTIVE", true, true), ("PENDING", "ACTIVE", false, false),
      ("PENDING", "PENDING", true, false), ("CLOSED", "ACTIVE", true, false),
    ])
  func takesAnAcceptance(held: String, carried: String, fromMain: Bool, taken: Bool) async throws {
    try await Seed.populate(main, whistle: false)
    try await main.backupDatabase.write { session in
      try session.execute(
        """
        UPDATE conversations SET status = ?, display_name = 'Bob', name_rev = 7, has_avatar = 1, \
        avatar_rev = 9, verified_via = 'QR', verified_at = 5 WHERE id = 'c-direct'
        """, [.text(carried)])
      try session.execute("DELETE FROM conversation_avatars WHERE conversation_id = 'c-direct'")
    }
    try await main.put("conversation_avatars", ["conversation_id": "c-direct", "jpeg": .blob([1])])
    let item = try #require(await main.exporter().contactRow(of: "c-direct"))
    try await linked.put(
      "conversations",
      [
        "id": "c-direct", "display_name": "Held", "participants": "[]", "unread_count": 0,
        "is_pinned": true, "timestamp": 1, "type": "DIRECT", "status": .text(held),
      ])

    let filed = try await linked.importer().fileContacts([item], fromMain: fromMain)

    #expect(filed == (taken ? ["c-direct"] : []))
    let chat = try #require(try await linked.dump("conversations").first)
    #expect(chat["status"] == .text(taken ? "ACTIVE" : held))
    #expect((chat["participants"] == "[]") == !taken)
    #expect(chat["display_name"] == .text(taken ? "Bob" : "Held"))
    let revs = [chat["name_rev"], chat["has_avatar"], chat["avatar_rev"], chat["verified_at"]]
    #expect((revs == [.integer(7), .integer(1), .integer(9), .integer(5)]) == taken)
    #expect(chat["is_pinned"] == .integer(1))
    #expect(try await linked.count("conversation_avatars") == (taken ? 1 : 0))
    #expect(try await ids(linked, "contacts") == (taken ? ["contact-bob"] : []))
    #expect(try await ids(linked, "sync_revs", "key") == (taken ? ["new-chat:c-direct"] : []))
  }

  @Test("a chat that still waits is filed and asks for no DID of this device")
  func filesAWaitingChat() async throws {
    try await Seed.populate(main, whistle: false)
    try await main.backupDatabase.write { session in
      try session.execute("UPDATE conversations SET status = 'PENDING' WHERE id = 'c-direct'")
    }
    let item = try #require(await main.exporter().contactRow(of: "c-direct"))

    #expect(try await linked.importer().fileContacts([item], fromMain: true).isEmpty)
    #expect(try await ids(linked, "conversations") == ["c-direct"])
  }

  private func groupNow() async throws -> (status: RowValue?, ourDid: RowValue?) {
    let ours = try await linked.dump("group_members").first { $0["is_self"] == .integer(1) }
    return (try await linked.dump("conversations").first?["status"], ours?["group_did"])
  }

  @Test("a group left and joined again opens again, and a late item of the first membership not")
  func rejoinsAGroup() async throws {
    let first = try membership("did:me-1", joinedAt: 100)
    #expect(try await linked.importer().fileContacts([first], fromMain: true) == ["g1"])
    try await linked.put(
      "messages",
      [
        "id": "m1", "wire_id": "m1", "conversation_id": "g1", "sender_id": "did:me-1",
        "wire_sender_id": "did:me-1", "content": "hi", "timestamp": 110, "status": "SENT",
        "type": "TEXT",
      ])
    try await linked.backupDatabase.write { session in
      try session.execute("DELETE FROM group_members")
      try session.execute("UPDATE conversations SET status = 'CLOSED'")
    }

    #expect(try await linked.importer().fileContacts([first], fromMain: true).isEmpty)
    #expect(try await groupNow().status == "CLOSED")
    #expect(try await linked.count("group_members") == 0)

    try await linked.backupDatabase.write { session in
      try session.execute("DELETE FROM sync_revs")
    }
    let second = try membership("did:me-2", joinedAt: 200)
    #expect(try await linked.importer().fileContacts([second], fromMain: true) == ["g1"])
    #expect(try await groupNow() == ("ACTIVE", "did:me-2"))
    #expect(try await linked.dump("messages").first?["sender_id"] == "did:me-2")
    // The new membership has a new DID of ours to make a mailbox for
    #expect(try await ids(linked, "sync_revs", "key") == ["new-chat:g1"])

    #expect(try await linked.importer().fileContacts([first], fromMain: true).isEmpty)
    #expect(try await groupNow() == ("ACTIVE", "did:me-2"))
  }

  @Test("a chat whose row an Android 1.0.2 phone wrote takes its rejoin, and carries its contact")
  func readsTheShortenedParticipants() async throws {
    _ = try await linked.importer().fileContacts(
      [try membership("did:me-1", joinedAt: 100)], fromMain: true)
    try await linked.backupDatabase.write { session in
      try session.execute(
        """
        UPDATE conversations SET participants = \
        '[{"a":"did:me-1","b":"n","c":"MEMBER","d":100,"e":true}]'
        """)
    }
    let second = try membership("did:me-2", joinedAt: 200)
    #expect(try await linked.importer().fileContacts([second], fromMain: true) == ["g1"])
    #expect(try await groupNow() == ("ACTIVE", "did:me-2"))

    try await Seed.populate(main, whistle: false)
    let full = try #require(await main.exporter().contactRow(of: "c-direct"))
    try await main.backupDatabase.write { session in
      try session.execute(
        "UPDATE conversations SET participants = ? WHERE id = 'c-direct'",
        [
          .text(
            #"[{"a":"\#(Seed.me)","b":"","c":"MEMBER","d":1,"e":true},"#
              + #"{"a":"\#(Seed.bob)","b":"Bob","c":"MEMBER","d":1,"e":false}]"#)
        ])
    }
    let short = try #require(await main.exporter().contactRow(of: "c-direct"))
    #expect(short.data.count == full.data.count)
    #expect(short.data.contains { $0.contains("contact-bob") })
  }

  @Test("a new membership that comes ahead of the leave of the old one takes its place")
  func rejoinsAheadOfTheLeave() async throws {
    _ = try await linked.importer().fileContacts(
      [try membership("did:me-1", joinedAt: 100)], fromMain: true)

    let second = try membership("did:me-2", joinedAt: 200)
    #expect(try await linked.importer().fileContacts([second], fromMain: true) == ["g1"])

    #expect(try await groupNow() == ("ACTIVE", "did:me-2"))
    #expect(try await ids(linked, "ended_group_memberships", "our_group_did") == ["did:me-1"])
  }

  @Test(
    "a message the device holds and one of a chat it does not know are left out with what hangs off them"
  )
  func leavesOutWhatItHoldsOrHasNoChatFor() async throws {
    try await Seed.populate(main, whistle: false)
    try await giveChats()
    // m1 is held under another id: the same sender and wire id
    try await linked.put(
      "messages",
      [
        "id": "mine-m1", "wire_id": "m1", "conversation_id": "c-direct",
        "sender_id": .text(Seed.bob), "wire_sender_id": .text(Seed.bob), "content": "held",
        "timestamp": 1001, "status": "DELIVERED", "type": "TEXT",
      ])

    try await linked.restoreHistory(try await main.historyBackup())

    // g1 belongs to a group the linked device has no chat for, and so do its recipients
    #expect(try await ids(linked, "messages") == ["mine-m1", "m2", "m3"])
    #expect(try await linked.count("message_recipients") == 0)
    // m1 is held: its thumb is not filed twice
    #expect(try await linked.count("link_preview_thumbs") == 0)
  }

  @Test(
    "a message that is still sending, one that disappears and one scheduled are not in the history")
  func leavesOutWhatIsNotSettled() async throws {
    try await Seed.populate(main, whistle: false)
    func put(_ id: String, status: String, ttl: RowValue = .null) async throws {
      try await main.put(
        "messages",
        [
          "id": .text(id), "wire_id": .text(id), "conversation_id": "c-direct",
          "sender_id": .text(Seed.me), "wire_sender_id": .text(Seed.me), "content": "x",
          "timestamp": 1500, "status": .text(status), "type": "TEXT", "ttl_secs": ttl,
        ])
    }
    try await put("sending", status: "SENDING")
    try await put("scheduled", status: "SCHEDULED")
    try await put("timed", status: "SENT", ttl: 60)
    try await giveChats()

    try await linked.restoreHistory(try await main.historyBackup())

    #expect(try await ids(linked, "messages") == ["m1", "m2", "m3"])
  }

  @Test("an attachment whose file did not come is fetched again, or expired when it has no blob")
  func settlesAnAttachmentWithoutItsFile() async throws {
    try await Seed.populate(main, whistle: false, files: false)
    try await giveChats()

    try await linked.restoreHistory(try await main.historyBackup())

    let row = try #require(try await linked.dump("attachments").first)
    #expect(row["transfer_state"] == .text("REMOTE"))
    #expect(row["local_file"] == .null)
  }

  @Test("an archive that holds more than history rows is refused whole")
  func refusesAnythingButHistory() async throws {
    try await Seed.populate(main, whistle: false)
    try await giveChats()

    let failure: BackupFailure
    do {
      try await linked.restoreHistory(try await main.backup())
      Issue.record("a full backup is not a history")
      return
    } catch let error as BackupException {
      failure = error.failure
    }

    #expect(failure == .corrupt)
    #expect(try await linked.count("messages") == 0)
    #expect(try await linked.count("contacts") == 0)
  }

  @Test("a device that is not set up files no history")
  func refusesWithoutAnAccount() async throws {
    try await Seed.populate(main, whistle: false)
    linked.users.setupComplete = false

    await #expect(throws: BackupException.self) {
      try await linked.restoreHistory(try await main.historyBackup())
    }
    #expect(try await linked.count("messages") == 0)
  }

  @Test("the history is sealed under the key of the pairing: another key opens nothing")
  func wrongKeyOpensNothing() async throws {
    try await Seed.populate(main, whistle: false)
    try await giveChats()
    let archive = try await main.historyBackup(
      key: .session(BackupKeySource.SessionKey([UInt8](repeating: 1, count: 32))))

    await #expect(throws: BackupException.self) {
      try await linked.restoreHistory(
        archive, key: .session(BackupKeySource.SessionKey([UInt8](repeating: 2, count: 32))))
    }
    #expect(try await linked.count("messages") == 0)
  }

  // MARK: A device that has been in use, or has this history already

  /// A chat and its messages as a phone holds them: a received one has a row id of its own, one
  /// the device wrote travels under its row id.
  private func say(
    _ kit: BackupKit, _ id: String, wire: String? = nil, from: String = Seed.bob,
    at time: Int64, status: String = "DELIVERED", type: String = "TEXT", content: String? = nil
  ) async throws {
    try await kit.put(
      "messages",
      [
        "id": .text(id), "wire_id": .text(wire ?? id), "conversation_id": "c-direct",
        "sender_id": .text(from), "wire_sender_id": .text(from),
        "content": .text(content ?? id), "timestamp": .integer(time), "status": .text(status),
        "type": .text(type),
      ])
  }

  private func bothChat(unread: Int64 = 0) async throws {
    for kit in [main, linked] {
      try await kit.put(
        "conversations",
        [
          "id": "c-direct", "display_name": "Bob",
          "participants": BackupKit.participants(Seed.me, Seed.bob),
          "unread_count": .integer(unread), "is_pinned": false, "timestamp": 1000,
          "type": "DIRECT", "status": "ACTIVE",
        ])
    }
  }

  private func value(_ kit: BackupKit, _ column: String, of id: String) async throws -> RowValue? {
    try await kit.dump("messages").first { $0["id"] == .text(id) }?[column]
  }

  @Test("a history filed again changes nothing, not even what was deleted since")
  func filedAgain() async throws {
    try await Seed.populate(main, whistle: false)
    try await giveChats()
    let archive = try await main.historyBackup()
    try await linked.restoreHistory(archive)
    try await linked.backupDatabase.write { try $0.execute("DELETE FROM messages WHERE id = 'm1'") }

    try await linked.restoreHistory(archive)

    #expect(try await ids(linked, "messages") == ["m2", "m3"])
    #expect(try await ids(linked, "attachments") == ["att-1"])
    #expect(try await linked.count("link_preview_thumbs") == 0)
  }

  @Test("what was deleted here does not come back")
  func deletedHere() async throws {
    try await Seed.populate(main, whistle: false)
    try await giveChats()
    try await linked.put(
      "message_tombstones",
      [
        "sender_did": .text(Seed.bob), "message_id": "m1", "conversation_id": "c-direct",
        "created_at": .integer(linked.now), "purge_at": .null,
      ])
    // One of ours leaves no tombstone: it lies here until the main device is told
    try await linked.put(
      "sync_outbox",
      [
        "device_id": "main", "kind": "local-delete", "conversation_id": "c-direct",
        "body": .text(#"{"t":"local-delete","conv":"c-direct","ids":["m2"]}"#),
        "queued_at": .integer(linked.now),
      ])

    try await linked.restoreHistory(try await main.historyBackup())

    #expect(try await ids(linked, "messages") == ["m3"])
  }

  @Test("a message whose sender moved to a new DID on one of the two devices is held once")
  func movedSender() async throws {
    try await bothChat()
    try await say(main, "main-row", wire: "w1", from: Seed.bob, at: 100, content: "hi")
    try await say(main, "other-row", wire: "w2", from: Seed.bob, at: 200, content: "new")
    try await say(linked, "here-row", wire: "w1", from: Seed.bobPairwise, at: 100, content: "hi")
    // The same wire id and another text is another message
    try await say(linked, "here-two", wire: "w2", from: Seed.bobPairwise, at: 200, content: "old")

    try await linked.restoreHistory(try await main.historyBackup())

    #expect(try await ids(linked, "messages") == ["here-row", "here-two", "other-row"])
  }

  @Test(
    "a line both devices wrote for one event is kept once, an older one that says the same stays")
  func linesHeldTwice() async throws {
    try await bothChat()
    let far = 100 + 2 * MessageRetention.tombstoneMs
    try await say(main, "old-line", at: 100, type: "SYSTEM", content: "Bob joined")
    try await say(main, "main-line", at: far + 5_000, type: "SYSTEM", content: "Bob joined")
    try await say(linked, "here-line", at: far, type: "SYSTEM", content: "Bob joined")

    try await linked.restoreHistory(try await main.historyBackup())

    #expect(try await ids(linked, "messages") == ["old-line", "here-line"])
  }

  @Test("old messages raise no unread count and are read beyond it")
  func readBeyondTheUnreadCount() async throws {
    try await bothChat(unread: 1)
    try await say(main, "r1", wire: "w1", at: 100)
    try await say(main, "r2", wire: "w2", at: 200)

    try await linked.restoreHistory(try await main.historyBackup())

    #expect(try await value(linked, "status", of: "r1") == .text("READ"))
    #expect(try await value(linked, "status", of: "r2") == .text("DELIVERED"))
    let chat = try #require(try await linked.dump("conversations").first)
    #expect(chat["unread_count"] == .integer(1))
  }

  @Test("what was read on the main device while the history was on its way lowers the count")
  func countsWhatIsHeld() async throws {
    // Three unread when the chat came over, two of them read on the main device since
    try await bothChat(unread: 3)
    try await say(main, "r1", wire: "w1", at: 100, status: "READ")
    try await say(main, "r2", wire: "w2", at: 200, status: "READ")
    try await say(main, "r3", wire: "w3", at: 300)

    try await linked.restoreHistory(try await main.historyBackup())

    let chat = try #require(try await linked.dump("conversations").first)
    #expect(chat["unread_count"] == .integer(1))
  }

  @Test("this device never sends what the main device sent or still owes")
  func neverSendsForTheMainDevice() async throws {
    try await bothChat()
    try await say(main, "sent", from: Seed.me, at: 100, status: "SENT")
    try await say(main, "failed", from: Seed.me, at: 200, status: "FAILED")
    try await say(main, "got", wire: "w3", at: 300)
    for (recipient, status) in [("did:a", "SENDING"), ("did:b", "DELIVERED")] {
      try await main.put(
        "message_recipients",
        [
          "message_id": "sent", "recipient_did": .text(recipient), "status": .text(status),
          "updated_at": 100,
        ])
    }

    try await linked.restoreHistory(try await main.historyBackup())

    #expect(try await ids(linked, "messages") == ["sent", "got"])
    #expect(try await value(linked, "from_sync", of: "sent") == .integer(1))
    #expect(try await value(linked, "from_sync", of: "got") == .integer(0))
    #expect(try await ids(linked, "message_recipients", "recipient_did") == ["did:b"])
  }

  @Test("a file lost after its rows comes with the next history")
  func bringsALostFile() async throws {
    try await Seed.populate(main, whistle: false)
    try await giveChats()
    let archive = try await main.historyBackup()
    try await linked.restoreHistory(archive)
    try FileManager.default.removeItem(at: try linked.files.fileFor("11111111-1111.nyxb"))

    try await linked.restoreHistory(archive)

    #expect(linked.attachmentFiles()["11111111-1111.nyxb"]?.count == 3000)
  }

  @Test("a history whose rows do not commit leaves no file and no staging behind")
  func leavesNothingWhenTheRowsFail() async throws {
    try await Seed.populate(main, whistle: false)
    try await giveChats()
    try await linked.backupDatabase.write {
      try $0.execute(
        "CREATE TRIGGER refuse BEFORE INSERT ON attachments BEGIN SELECT RAISE(ABORT, 'no'); END")
    }

    await #expect(throws: BackupException.self) {
      try await linked.restoreHistory(try await main.historyBackup())
    }

    #expect(try await linked.count("messages") == 0)
    #expect(linked.attachmentFiles().isEmpty)
    #expect(Self.staged(linked).isEmpty)
  }

  @Test("rows that do not commit take back every file placed, one a row already names too")
  func takesBackWithoutAsking() async throws {
    try await Seed.populate(main, whistle: false)
    try await giveChats()
    // A row of this device names the file of a message the history brings, and the file is not here
    try await say(linked, "own", at: 500)
    let held = Seed.attachment("held", "own", 0, "AVAILABLE", localFile: "11111111-1111.nyxb")
    try await linked.put(held.table, held.values)
    try await linked.backupDatabase.write {
      try $0.execute(
        "CREATE TRIGGER refuse BEFORE INSERT ON messages BEGIN SELECT RAISE(ABORT, 'no'); END")
    }

    await #expect(throws: BackupException.self) {
      try await linked.restoreHistory(try await main.historyBackup())
    }

    #expect(linked.attachmentFiles().isEmpty)
  }

  @Test("a history there is no room for is given up before the disk is full")
  func givesUpWithoutRoom() async throws {
    try await Seed.populate(main, whistle: false)
    try await giveChats()
    let archive = try await main.historyBackup()

    await #expect(throws: BackupException.self) {
      try await linked.importer(freeBytes: { _ in 0 }).restoreHistory(
        input: MemorySource(archive), source: BackupKit.key(), cancel: CancelFlag(),
        progress: { _ in })
    }

    #expect(try await linked.count("messages") == 0)
    #expect(linked.attachmentFiles().isEmpty)
    #expect(Self.staged(linked).isEmpty)
  }

  @Test("the history is all taken before a file is placed or a row filed")
  func takesAllFirst() async throws {
    try await Seed.populate(main, whistle: false)
    try await giveChats()
    let archive = try await main.historyBackup()
    let taken = OSAllocatedUnfairLock<(files: Int, staged: Int)?>(initialState: nil)

    try await linked.importer().restoreHistory(
      input: MemorySource(archive), source: BackupKit.key(), cancel: CancelFlag(),
      onTaken: { [linked, taken] in
        let found = (files: linked.attachmentFiles().count, staged: Self.staged(linked).count)
        taken.withLock { $0 = found }
      }, progress: { _ in })

    #expect(taken.withLock { $0?.files } == 0)
    #expect(taken.withLock { $0?.staged } == 1)
    #expect(Self.staged(linked).isEmpty)
  }

  @Test("what a killed run left goes with the next one")
  func dropsWhatAKilledRunLeft() async throws {
    try await Seed.populate(main, whistle: false)
    try await giveChats()
    let left = linked.stagingRoot.appending(path: "history-killed", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: left, withIntermediateDirectories: true)
    try Data("x".utf8).write(to: left.appending(path: "archive"))

    try await linked.restoreHistory(try await main.historyBackup())

    #expect(Self.staged(linked).isEmpty)
  }

  private static func staged(_ kit: BackupKit) -> [String] {
    ((try? FileManager.default.contentsOfDirectory(atPath: kit.stagingRoot.path)) ?? [])
      .filter { $0.hasPrefix("history-") }
  }
}
