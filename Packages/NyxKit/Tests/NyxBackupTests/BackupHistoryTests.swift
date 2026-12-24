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
    try await linked.put(
      "conversations",
      [
        "id": "c-group", "display_name": "Held", "participants": BackupKit.participants(Seed.me),
        "unread_count": 0, "is_pinned": false, "timestamp": 1, "type": "GROUP", "status": "ACTIVE",
      ])

    let filed = try await linked.importer().fileContacts([direct, group])

    #expect(filed.filed == ["c-direct"] && filed.broughtBack.isEmpty)
    #expect(try await ids(linked, "contacts") == ["contact-bob"])
    #expect(try await ids(linked, "conversations") == ["c-direct", "c-group"])
    let chat = try await linked.dump("conversations").first { $0["id"] == .text("c-direct") }
    #expect(chat?["pair_secret"] == RowValue.null && chat?["draft_text"] == RowValue.null)
    #expect(try await linked.count("group_members") == 0)
  }

  @Test("a chat the device holds is brought back when the main device names it with two new DIDs")
  func broughtBackChat() async throws {
    try await Seed.populate(main, whistle: false)
    let before = try #require(await main.exporter().contactRow(of: "c-direct"))
    _ = try await linked.importer().fileContacts([before])
    try await main.backupDatabase.write { session in
      try session.execute(
        "UPDATE conversations SET participants = ? WHERE id = 'c-direct'",
        [BackupKit.participants("did:new-me", "did:new-bob")])
    }
    let after = try #require(await main.exporter().contactRow(of: "c-direct"))

    let first = try await linked.importer().fileContacts([before, after])
    let again = try await linked.importer().fileContacts([after])

    #expect(first.filed.isEmpty && first.broughtBack.map(\.kept) == ["c-direct"])
    #expect(again == first)
    let fresh = try #require(first.broughtBack.first?.fresh)
    #expect(Set(try await ids(linked, "conversations")) == ["c-direct", fresh])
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
