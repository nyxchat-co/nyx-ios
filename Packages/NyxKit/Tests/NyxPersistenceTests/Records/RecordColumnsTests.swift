import Foundation
import GRDB
import Testing

@testable import NyxPersistence

/// Each record against its table of the app's schema (Room's version 24): one coding key per
/// column, every column written and read back as it was, with the storage class its declared type
/// gives, and the optional properties exactly the nullable columns.
@Suite(.timeLimit(.minutes(1)))
struct RecordColumnsTests {
  private let storage: StoreDatabase

  init() throws {
    storage = try StoreDatabase()
  }

  /// A column as `PRAGMA table_info` describes it.
  private struct Column: Equatable {
    let name: String
    let type: String
    let notNull: Bool
  }

  private func columns(_ table: String) async throws -> [Column] {
    try await storage.database.read { db in
      try Row.fetchAll(db, sql: "PRAGMA table_info(\(table))").map { row in
        Column(name: row["name"], type: row["type"], notNull: row["notnull"])
      }
    }
  }

  /// What `typeof` gives for each column of the one row of `table`.
  private func storageClasses(_ table: String, _ columns: [Column]) async throws -> [String: String]
  {
    try await storage.database.read { db in
      var classes: [String: String] = [:]
      for column in columns {
        classes[column.name] = try String.fetchOne(
          db, sql: "SELECT typeof(\(column.name)) FROM \(table)")
      }
      return classes
    }
  }

  /// Writes `full`, with every optional set, and then `sparse`, with every optional nil, alone in
  /// `table`, each read back equal, after `parents` wrote the rows the foreign keys need.
  private func check<Record: FetchableRecord & PersistableRecord & Equatable & Sendable>(
    _ table: String,
    keys: [String],
    full: Record,
    sparse: Record,
    parents: @escaping @Sendable (Database) throws -> Void = { _ in }
  ) async throws {
    let columns = try await columns(table)
    #expect(Set(keys) == Set(columns.map(\.name)))
    #expect(keys.count == columns.count)
    try await storage.database.write { db in try parents(db) }

    for (record, isFull) in [(full, true), (sparse, false)] {
      try await storage.database.write { db in
        try db.execute(sql: "DELETE FROM \(table)")
        try record.insert(db)
      }
      let read = try await storage.database.read { db in try Record.fetchAll(db) }
      #expect(read == [record])
      let classes = try await storageClasses(table, columns)
      for column in columns {
        let expected =
          isFull || column.notNull ? column.type.lowercased() : "null"
        #expect(classes[column.name] == expected, "\(table).\(column.name)")
      }
    }
  }

  private static func conversation(_ db: Database) throws {
    try insertConversation(db, id: "conversation-1")
  }

  private static func message(_ db: Database) throws {
    try conversation(db)
    try insertMessage(db, id: "message-1", conversationId: "conversation-1")
  }

  private static func attachment(_ db: Database) throws {
    try message(db)
    try AttachmentRecord(
      id: "att-0", messageId: "message-1", conversationId: "conversation-1",
      messageTimestamp: 1_000, itemIndex: 0, kind: "IMAGE", mediaType: "image/jpeg",
      size: 1, paddedSize: 1, transferState: "REMOTE"
    ).insert(db)
  }

  @Test("contacts")
  func contacts() async throws {
    let sparse = ContactRecord(id: "contact-1", displayName: "Ana", did: "did:key:zAna")
    var full = sparse
    full.nickname = "Brale"
    try await check(
      "contacts", keys: ContactRecord.CodingKeys.allCases.map(\.rawValue), full: full,
      sparse: sparse)
  }

  @Test("conversations")
  func conversations() async throws {
    try await check(
      "conversations",
      keys: ConversationRecord.CodingKeys.allCases.map(\.rawValue),
      full: ConversationRecord(
        id: "conversation-1", displayName: "Ana", participants: "[]", unreadCount: 3,
        isPinned: true, mutedUntil: .max, timestamp: 1_700_000_000_000, type: "WHISTLE",
        status: "PENDING", orgId: "org", logoUrl: "https://example.org/logo.png",
        disappearSecs: 86_400, disappearRev: 9_007_199_254_740_991,
        nameRev: 9_007_199_254_740_991, verifiedVia: "SCAN",
        verifiedAt: 1_700_000_000_002, scanIntake: "QR", scanNonce: "nonce-1",
        pairSecret: "c2VjcmV0",
        isHidden: true,
        markedUnread: true, isArchived: true, draftText: "half typed", draftReplyToId: "message-0",
        draftAt: 1_700_000_000_008),
      sparse: ConversationRecord(
        id: "conversation-1", displayName: nil, participants: "[]", timestamp: 1, type: "DIRECT"))
  }

  @Test("messages")
  func messages() async throws {
    try await check(
      "messages",
      keys: MessageRecord.CodingKeys.allCases.map(\.rawValue),
      full: MessageRecord(
        id: "message-1", wireId: "message-1", conversationId: "conversation-1",
        senderId: "did:key:zAna",
        content: "hello", timestamp: Int64.max, status: "SENT", type: "TEXT",
        attachmentReferences: "[]", replyToMessageId: "message-0",
        replyQuote: #"{"id":"message-0"}"#, linkPreview: #"{"url":"https://example.org"}"#,
        ttlSecs: 3_600, expiresAt: 1_700_000_003_600_000, viewOnce: true,
        viewedAt: 1_700_000_000_003, editedAt: 1_700_000_000_004, deletedAt: 1_700_000_000_005,
        scheduledAt: 1_700_000_000_006, pinnedAt: 1_700_000_000_007,
        pinnedUntil: 1_700_000_000_008, pinnedBy: "did:peer:2.EzPinner",
        mentions: #"[{"start":0,"len":4,"did":"did:key:zAna"}]"#, remindAt: 1_700_000_000_009,
        remindRepeat: "monthly", sentAt: 1_700_000_000_010),
      sparse: MessageRecord(
        id: "message-1", wireId: "message-1", conversationId: "conversation-1",
        senderId: "did:key:zAna",
        content: "", timestamp: Int64.min, status: "SENT", type: "TEXT"),
      parents: Self.conversation)
  }

  @Test("link_preview_thumbs")
  func linkPreviewThumbs() async throws {
    let row = LinkPreviewThumbRecord(messageId: "message-1", thumb: Data([0xFF, 0xD8, 0xFF]))
    try await check(
      "link_preview_thumbs", keys: LinkPreviewThumbRecord.CodingKeys.allCases.map(\.rawValue),
      full: row, sparse: row, parents: Self.message)
  }

  @Test("message_recipients")
  func messageRecipients() async throws {
    let sparse = MessageRecipientRecord(
      messageId: "message-1", recipientDid: "did:key:zBob", status: "SENDING", updatedAt: 5)
    var full = sparse
    full.sentAt = 6
    try await check(
      "message_recipients", keys: MessageRecipientRecord.CodingKeys.allCases.map(\.rawValue),
      full: full, sparse: sparse, parents: Self.message)
  }

  @Test("attachments")
  func attachments() async throws {
    try await check(
      "attachments",
      keys: AttachmentRecord.CodingKeys.allCases.map(\.rawValue),
      full: AttachmentRecord(
        id: "att-0", messageId: "message-1", conversationId: "conversation-1",
        messageTimestamp: 1_000, itemIndex: 2, kind: "VIDEO", mediaType: "video/mp4",
        sniffedType: "video/mp4", filename: "clip.mp4", size: 5_000_000_000,
        paddedSize: 5_000_000_512, width: 1_920, height: 1_080, durationMs: 12_345,
        blobId: "blob", blobKey: Data(repeating: 7, count: 32), digest: Data([1, 2, 3]),
        localFile: "a.nyxb", sourceUri: "content://picker/1", transferState: "UPLOADING",
        transferredBytes: 65_536, uploadUrl: "https://example.org/upload", uploadedAt: 9,
        peerFetchState: "FETCHED", peerDeleteState: "PENDING"),
      sparse: AttachmentRecord(
        id: "att-0", messageId: "message-1", conversationId: "conversation-1",
        messageTimestamp: 1_000, itemIndex: 0, kind: "IMAGE",
        mediaType: "image/jpeg", size: 0, paddedSize: 0, transferState: "REMOTE"),
      parents: Self.message)
  }

  @Test("attachment_previews")
  func attachmentPreviews() async throws {
    try await check(
      "attachment_previews",
      keys: AttachmentPreviewRecord.CodingKeys.allCases.map(\.rawValue),
      full: AttachmentPreviewRecord(attachmentId: "att-0", thumb: Data([1]), waveform: Data([2])),
      sparse: AttachmentPreviewRecord(attachmentId: "att-0"),
      parents: Self.attachment)
  }

  @Test("inbox_journal, written by the store's own statement")
  func inboxJournal() async throws {
    let columns = try await columns("inbox_journal")
    #expect(
      Set(InboxJournalRecord.CodingKeys.allCases.map(\.rawValue)) == Set(columns.map(\.name)))
    // Only the payload is nullable: it goes once the row is settled
    #expect(columns.filter { !$0.notNull }.map(\.name) == ["payload"])

    let row = InboxJournalRecord(
      frameDigest: "d", senderDid: "did:peer:2.S", messageId: "m-1", payload: "{}",
      state: "PENDING", attempts: 3, receivedAt: Int64.max)
    _ = try await storage.inboxJournal.insert(row)

    let read = try await storage.database.read { db in try InboxJournalRecord.fetchAll(db) }
    #expect(read == [row])
    #expect(
      try await storageClasses("inbox_journal", columns) == [
        "frame_digest": "text", "sender_did": "text", "message_id": "text", "payload": "text",
        "state": "text", "attempts": "integer", "received_at": "integer",
      ])
  }

  @Test("pending_invitations, written by the store's own statement")
  func pendingInvitations() async throws {
    let columns = try await columns("pending_invitations")
    #expect(
      Set(PendingInvitationRecord.CodingKeys.allCases.map(\.rawValue))
        == Set(columns.map(\.name)))
    #expect(columns.filter { !$0.notNull }.isEmpty)

    let row = PendingInvitationRecord(
      inviteId: "n", senderDid: "did:peer:2.S", senderName: "Alice", receiverDid: "did:peer:2.Me",
      receivedAt: Int64.max)
    _ = try await storage.pendingInvitations.insert(row)

    let read = try await storage.database.read { db in try PendingInvitationRecord.fetchAll(db) }
    #expect(read == [row])
    #expect(
      try await storageClasses("pending_invitations", columns) == [
        "invite_id": "text", "sender_did": "text", "sender_name": "text", "receiver_did": "text",
        "received_at": "integer",
      ])
  }

  @Test("the message list's item columns are columns of attachments")
  func summaryColumns() async throws {
    let names = Set(try await columns("attachments").map(\.name))
    let selected = AttachmentSummary.CodingKeys.allCases.map(\.rawValue)

    #expect(selected.filter { !names.contains($0) }.isEmpty)
    #expect(AttachmentSummary.selection == selected.joined(separator: ", "))
    for secret in ["blob_id", "blob_key", "digest", "local_file", "source_uri", "upload_url"] {
      #expect(!selected.contains(secret))
    }
  }

  @Test("an attachment record never describes its key, digest, blob id, upload session or files")
  func attachmentDescriptionsLeakNothing() {
    let secrets = [
      "S3CRET-BLOB", "S3CRET-FILE", "S3CRET-SOURCE", "S3CRET-UPLOAD", "S3CRET-NAME",
    ]
    let record = AttachmentRecord(
      id: "att-0", messageId: "message-1", conversationId: "conversation-1",
      messageTimestamp: 1_000, itemIndex: 0, kind: "FILE",
      mediaType: "application/pdf", filename: "S3CRET-NAME", size: 1, paddedSize: 2,
      blobId: "S3CRET-BLOB", blobKey: Data(repeating: 0xAB, count: 32),
      digest: Data(repeating: 0xCD, count: 32), localFile: "S3CRET-FILE",
      sourceUri: "S3CRET-SOURCE", transferState: "UPLOADING", uploadUrl: "S3CRET-UPLOAD")
    let preview = AttachmentPreviewRecord(
      attachmentId: "att-0", thumb: Data(repeating: 0xAB, count: 4), waveform: Data([0xCD]))

    var dumped = ""
    dump(record, to: &dumped)
    dump(preview, to: &dumped)
    dump(AttachmentWaveform(waveform: Data([0xCD])), to: &dumped)
    let texts = [
      record.description, String(reflecting: record), dumped, preview.description,
      "\(AttachmentWaveform(waveform: Data([0xCD])))",
    ]

    for text in texts {
      for secret in secrets { #expect(!text.contains(secret)) }
      #expect(!text.lowercased().contains("abab"))
      #expect(!text.contains("171"))
    }
    #expect(
      record.description
        == "AttachmentRecord(id: att-0, itemIndex: 0, kind: FILE, mediaType: application/pdf, "
        + "size: 1, paddedSize: 2, transferState: UPLOADING, transferredBytes: 0)")
    #expect(
      preview.description == "AttachmentPreviewRecord(attachmentId: att-0, thumb: 4, waveform: 1)")
  }

  @Test("a link preview thumbnail record describes its size, never its bytes")
  func linkPreviewThumbDescriptionLeaksNothing() {
    let record = LinkPreviewThumbRecord(
      messageId: "message-1", thumb: Data(repeating: 0xAB, count: 4))

    var dumped = ""
    dump(record, to: &dumped)

    for text in [record.description, String(reflecting: record), dumped] {
      #expect(!text.lowercased().contains("abab"))
      #expect(!text.contains("171"))
    }
    #expect(record.description == "LinkPreviewThumbRecord(messageId: message-1, thumb: 4)")
  }

  @Test("records with equal columns are equal, and the attachment ones hash by their id")
  func equalityAndHash() {
    let one = AttachmentRecord(
      id: "att-0", messageId: "message-1", conversationId: "conversation-1",
      messageTimestamp: 1_000, itemIndex: 0, kind: "IMAGE", mediaType: "image/jpeg",
      size: 1, paddedSize: 1, blobKey: Data([1]), transferState: "REMOTE")
    var other = one
    other.blobKey = Data([2])

    #expect(one == one)
    #expect(one != other)
    #expect(one.hashValue == other.hashValue)
    #expect(
      AttachmentPreviewRecord(attachmentId: "a", thumb: Data([1]))
        != AttachmentPreviewRecord(attachmentId: "a", thumb: Data([2])))
  }
}
