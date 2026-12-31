import Foundation
import NyxArchiveFormat
import NyxDomain
import NyxProtocol
import Testing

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

    let filed = try await linked.importer().fileContacts([direct, group])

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

    #expect(try await linked.importer().fileContacts([item]) == ["g1"])
    #expect(try await statuses() == ["ACCEPTED", "ACCEPTED", "REJECTED", "PENDING"])

    // We left the group: an item of that membership answers no invite back into it
    try await linked.backupDatabase.write { session in
      try session.execute("UPDATE group_members SET left_at = 200 WHERE is_self = 1")
      try session.execute("UPDATE incoming_group_invites SET status = 'PENDING' WHERE id = 'a'")
    }
    #expect(try await linked.importer().fileContacts([item]).isEmpty)
    #expect(try await statuses().first == "PENDING")
  }

  @Test(
    "a direct chat that waited for its acceptance at the link becomes active, as a new one",
    arguments: [
      ("PENDING", "ACTIVE", true), ("PENDING", "PENDING", false), ("CLOSED", "ACTIVE", false),
    ])
  func takesAnAcceptance(held: String, carried: String, taken: Bool) async throws {
    try await Seed.populate(main, whistle: false)
    try await main.backupDatabase.write { session in
      try session.execute(
        "UPDATE conversations SET status = ? WHERE id = 'c-direct'", [.text(carried)])
    }
    let item = try #require(await main.exporter().contactRow(of: "c-direct"))
    try await linked.put(
      "conversations",
      [
        "id": "c-direct", "display_name": "Held", "participants": "[]", "unread_count": 0,
        "is_pinned": false, "timestamp": 1, "type": "DIRECT", "status": .text(held),
      ])

    let filed = try await linked.importer().fileContacts([item])

    #expect(filed == (taken ? ["c-direct"] : []))
    let chat = try #require(try await linked.dump("conversations").first)
    #expect(chat["status"] == .text(taken ? "ACTIVE" : held))
    #expect((chat["participants"] == "[]") == !taken)
    #expect(try await ids(linked, "contacts") == (taken ? ["contact-bob"] : []))
    #expect(try await ids(linked, "sync_revs", "key") == (taken ? ["new-chat:c-direct"] : []))
  }

  private func groupNow() async throws -> (status: RowValue?, ourDid: RowValue?) {
    let ours = try await linked.dump("group_members").first { $0["is_self"] == .integer(1) }
    return (try await linked.dump("conversations").first?["status"], ours?["group_did"])
  }

  @Test("a group left and joined again opens again, and a late item of the first membership not")
  func rejoinsAGroup() async throws {
    let first = try membership("did:me-1", joinedAt: 100)
    #expect(try await linked.importer().fileContacts([first]) == ["g1"])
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

    #expect(try await linked.importer().fileContacts([first]).isEmpty)
    #expect(try await groupNow().status == "CLOSED")
    #expect(try await linked.count("group_members") == 0)

    try await linked.backupDatabase.write { session in
      try session.execute("DELETE FROM sync_revs")
    }
    let second = try membership("did:me-2", joinedAt: 200)
    #expect(try await linked.importer().fileContacts([second]) == ["g1"])
    #expect(try await groupNow() == ("ACTIVE", "did:me-2"))
    #expect(try await linked.dump("messages").first?["sender_id"] == "did:me-2")
    // The new membership has a new DID of ours to make a mailbox for
    #expect(try await ids(linked, "sync_revs", "key") == ["new-chat:g1"])

    #expect(try await linked.importer().fileContacts([first]).isEmpty)
    #expect(try await groupNow() == ("ACTIVE", "did:me-2"))
  }

  @Test("a chat whose row an Android 1.0.2 phone wrote takes its rejoin, and carries its contact")
  func readsTheShortenedParticipants() async throws {
    _ = try await linked.importer().fileContacts([try membership("did:me-1", joinedAt: 100)])
    try await linked.backupDatabase.write { session in
      try session.execute(
        """
        UPDATE conversations SET participants = \
        '[{"a":"did:me-1","b":"n","c":"MEMBER","d":100,"e":true}]'
        """)
    }
    let second = try membership("did:me-2", joinedAt: 200)
    #expect(try await linked.importer().fileContacts([second]) == ["g1"])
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
    _ = try await linked.importer().fileContacts([try membership("did:me-1", joinedAt: 100)])

    let second = try membership("did:me-2", joinedAt: 200)
    #expect(try await linked.importer().fileContacts([second]) == ["g1"])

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
}
