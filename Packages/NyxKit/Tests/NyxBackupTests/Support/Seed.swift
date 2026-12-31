import NyxArchiveFormat

@testable import NyxBackup

/// What a phone holds: the state a backup is made from, and the one a restore must equal. The
/// port of `Seed`.
enum Seed {
  static let me = "did:peer:me"
  static let bob = "did:peer:bob"
  static let bobPairwise = "did:peer:bob-pw"
  static let org = "did:peer:org"
  static let whistleMe = "did:peer:whistle-me"
  static let opener = "did:peer:opener"

  /// Adds to what `populate` seeded a message of ours, `m6`, whose wire id is the one of Bob's
  /// `m3`: two messages of one conversation with one wire id, from different senders. Bob's has
  /// the attachment and its preview, ours a link preview thumbnail and a recipient row.
  static func sameWireIdFromTwoSenders(_ kit: BackupKit) async throws {
    try await kit.put(
      "messages",
      [
        "id": "m6", "wire_id": "m3", "conversation_id": "c-direct", "sender_id": .text(me),
        "wire_sender_id": .text(me), "content": "ours, same wire id", "timestamp": 1004,
        "status": "SENT", "type": "TEXT",
        "link_preview": "{\"url\":\"https://example.com\",\"has_thumb\":true}",
      ])
    try await kit.put("link_preview_thumbs", ["message_id": "m6", "thumb": .blob([5, 6, 7])])
    try await kit.put(
      "message_recipients",
      ["message_id": "m6", "recipient_did": .text(bob), "status": "DELIVERED", "updated_at": 1005])
  }

  /// Seeds 1:1, group and (when `whistle`) whistle conversations with replies, link previews,
  /// attachments, previews and thumbs. `inFlight` adds the rows a restore settles.
  static func populate(
    _ kit: BackupKit, whistle: Bool, inFlight: Bool = false, files: Bool = true
  ) async throws {
    try await kit.put("contacts", ["id": "contact-bob", "display_name": "Bob", "did": .text(bob)])
    try await kit.put(
      "conversations",
      [
        "id": "c-direct", "display_name": "Bob", "participants": BackupKit.participants(me, bob),
        "unread_count": 2, "is_pinned": true, "muted_until": nil, "timestamp": 1000,
        "type": "DIRECT", "status": "ACTIVE",
      ])
    try await kit.put(
      "conversations",
      [
        "id": "c-group", "display_name": "Team",
        "participants": BackupKit.participants("did:peer:me-g", bobPairwise),
        "unread_count": 0, "is_pinned": false, "muted_until": 9_223_372_036_854_775_807,
        "is_archived": true, "timestamp": 2000,
        "type": "GROUP", "status": "ACTIVE",
      ])
    try await kit.put(
      "messages",
      [
        "id": "m1", "wire_id": "m1", "conversation_id": "c-direct",
        "sender_id": .text(bob), "wire_sender_id": .text(bob),
        "content": "hello é中 \"quoted\"", "timestamp": 1001, "status": "DELIVERED",
        "type": "TEXT", "attachment_references": nil, "reply_to_message_id": nil,
        "reply_quote": nil, "link_preview": "{\"url\":\"https://example.com\",\"has_thumb\":true}",
      ])
    try await kit.put(
      "link_preview_thumbs", ["message_id": "m1", "thumb": .blob([1, 2, 3, 255, 0])])
    try await kit.put(
      "messages",
      [
        "id": "m2", "wire_id": "m2", "conversation_id": "c-direct",
        "sender_id": .text(me), "wire_sender_id": .text(me), "content": "reply",
        "timestamp": 1002, "status": "READ", "type": "TEXT", "reply_to_message_id": "m1",
        "reply_quote": .text(
          "{\"id\":\"m1\",\"from\":\"\(bob)\",\"kind\":\"TEXT\",\"snippet\":\"hello\"}"),
      ])
    try await kit.put(
      "messages",
      [
        "id": "m3", "wire_id": "m3", "conversation_id": "c-direct",
        "sender_id": .text(bob), "wire_sender_id": .text(bob), "content": "photo",
        "timestamp": 1003, "status": "DELIVERED", "type": "ATTACHMENT",
      ])
    try await put(
      kit, attachment("att-1", "m3", 0, "AVAILABLE", localFile: "11111111-1111.nyxb"))
    try await kit.put(
      "attachment_previews",
      ["attachment_id": "att-1", "thumb": .blob([9, 8, 7]), "waveform": nil])
    try await kit.put(
      "messages",
      [
        "id": "g1", "wire_id": "g1", "conversation_id": "c-group",
        "sender_id": .text(me), "wire_sender_id": .text(me),
        "content": "to the team", "timestamp": 2001, "status": "SENT", "type": "TEXT",
      ])
    try await kit.put(
      "message_recipients",
      [
        "message_id": "g1", "recipient_did": .text(bobPairwise), "status": "DELIVERED",
        "updated_at": 2002,
      ])
    try await kit.put(
      "group_members",
      [
        "group_id": "c-group", "group_did": "did:peer:me-g", "display_name": "Me",
        "is_self": true, "added_at": 5, "added_by_did": nil, "left_at": nil, "left_reason": nil,
        "admin_did": "did:peer:me-g",
      ])
    try await kit.put(
      "contact_pictures",
      ["conversation_id": "c-direct", "jpeg": .blob([0xFF, 0xD8, 0xFF, 3]), "rev": 7])
    // An invite to a group we have no conversation for yet must survive.
    try await kit.put(
      "incoming_group_invites",
      [
        "id": "inv-1", "group_id": "g-pending", "inviter_group_did": "did:peer:ig",
        "inviter_pairwise_did": .text(bobPairwise), "inviter_name": "Bob", "group_name": nil,
        "nonce": "n-1", "received_at": 9, "status": "PENDING", "admin_did": nil,
      ])
    // Never carried: the inbound journal and the waiting invitations stay on the device
    try await kit.put(
      "inbox_journal",
      [
        "frame_digest": "digest-m1", "sender_did": .text(bobPairwise), "message_id": "m1",
        "payload": nil, "state": "DONE", "attempts": 0, "received_at": 1,
      ])
    try await kit.put(
      "pending_invitations",
      [
        "invite_id": "nonce-1", "sender_did": .text(bobPairwise), "sender_name": "Bob",
        "receiver_did": "did:peer:me-p", "received_at": 1,
      ])
    if files { try kit.file("11111111-1111.nyxb", (0..<3000).map { UInt8($0 % 251) }) }

    if inFlight {
      try await kit.put(
        "messages",
        [
          "id": "s1", "wire_id": "s1", "conversation_id": "c-direct",
          "sender_id": .text(me), "wire_sender_id": .text(me), "content": "stuck",
          "timestamp": 1100, "status": "SENDING", "type": "ATTACHMENT",
        ])
      try await kit.put(
        "message_recipients",
        ["message_id": "s1", "recipient_did": .text(bob), "status": "SENDING", "updated_at": 1])
      try await put(kit, attachment("att-prep", "s1", 0, "PREPARING", localFile: nil))
      try await put(
        kit,
        attachment("att-upl-nofile", "s1", 1, "UPLOADING", localFile: nil, uploadUrl: "https://u/1")
      )
      try await kit.put(
        "messages",
        [
          "id": "s2", "wire_id": "s2", "conversation_id": "c-direct",
          "sender_id": .text(me), "wire_sender_id": .text(me),
          "content": "mid-upload", "timestamp": 1101, "status": "SENT", "type": "ATTACHMENT",
        ])
      try await put(
        kit,
        attachment(
          "att-upl-file", "s2", 0, "UPLOADING", localFile: "22222222-2222.nyxb",
          uploadUrl: "https://u/2", transferred: 77))
      try await kit.put(
        "messages",
        [
          "id": "d1", "wire_id": "d1", "conversation_id": "c-direct",
          "sender_id": .text(bob), "wire_sender_id": .text(bob), "content": "dl",
          "timestamp": 1102, "status": "DELIVERED", "type": "ATTACHMENT",
        ])
      try await put(
        kit,
        attachment(
          "att-dl", "d1", 0, "DOWNLOADING", localFile: "33333333-3333.nyxb", transferred: 500))
      if files {
        try kit.file("22222222-2222.nyxb")
        try kit.file("33333333-3333.nyxb.part", [UInt8](repeating: 5, count: 500))
      }
    }

    if whistle {
      try await kit.put(
        "conversations",
        [
          "id": "c-whistle", "display_name": "Org",
          "participants": BackupKit.participants(whistleMe, org), "unread_count": 0,
          "is_pinned": false, "muted_until": nil, "timestamp": 3000, "type": "WHISTLE",
          "status": "ACTIVE", "org_id": "org-1", "logo_url": "https://x/logo.png",
        ])
      try await kit.put(
        "whistle_features",
        [
          "conversation_id": "c-whistle", "supports_attachments": true, "receive": "all",
          "max_bytes": 10,
        ])
      try await kit.put(
        "messages",
        [
          "id": "w1", "wire_id": "w1", "conversation_id": "c-whistle",
          "sender_id": .text(whistleMe), "wire_sender_id": .text(whistleMe),
          "content": "secret tip", "timestamp": 3001, "status": "SENT", "type": "ATTACHMENT",
          "link_preview": "{}",
        ])
      try await kit.put("link_preview_thumbs", ["message_id": "w1", "thumb": .blob([4, 4])])
      try await kit.put(
        "message_recipients",
        ["message_id": "w1", "recipient_did": .text(org), "status": "SENT", "updated_at": 3002])
      try await put(kit, attachment("att-w", "w1", 0, "AVAILABLE", localFile: "99999999-9999.nyxb"))
      try await kit.put(
        "attachment_previews", ["attachment_id": "att-w", "thumb": .blob([6]), "waveform": nil])
      try await kit.put(
        "inbox_journal",
        [
          "frame_digest": "digest-w1", "sender_did": .text(org), "message_id": "w1",
          "payload": "{}", "state": "PENDING", "attempts": 1, "received_at": 2,
        ])
      try await kit.put(
        "contacts", ["id": "contact-org", "display_name": "Org", "did": .text(org)])
      if files { try kit.file("99999999-9999.nyxb", [UInt8](repeating: 7, count: 100)) }
    }
  }

  static func naviaStore(_ kit: BackupKit, whistle: Bool) {
    let store = kit.navia
    store.put("secret", "\(me)#key-1", "me-signing")
    store.put("secret", "\(me)#key-2", "me-encrypt")
    store.put("secret", "did:peer:me-g#key-1", "group-key")
    store.put("secret", "did:peer:invite#key-1", "invite-key")
    store.put("secret", "did:peer:orphan#key-1", "no row names this one")
    store.insert("pending_connections", "nonce-1", "{\"did\":\"did:peer:invite\"}")
    store.insert("pending_connections", "__pending_index", "{\"entries\":[]}")
    store.put("messages", "m1", "packed message copy (not carried)")
    if whistle {
      store.put("secret", "\(whistleMe)#key-1", "whistle-signing")
      store.put("secret", "\(whistleMe)#key-2", "whistle-encrypt")
      store.put("secret", "\(org)#key-1", "org-key")
      store.put("secret", "\(opener)#key-1", "opener-signing")
      store.put("secret", "not-a-did-key", "unclassifiable")
      store.insert(
        "pending_whistles", "nonce-w",
        "{\"whistle_did\":\"\(opener)\",\"opener_did\":\"\(org)\",\"nonce\":\"nonce-w\",\"org_id\":\"org-1\"}"
      )
      store.insert(
        "pending_whistles", "__pending_index",
        "{\"entries\":[{\"nonce\":\"nonce-w\",\"created_at\":1}]}")
    }
  }

  /// An `attachments` row.
  static func attachment(
    _ id: String, _ messageId: String, _ index: Int64, _ state: String, localFile: String?,
    uploadUrl: String? = nil, transferred: Int64 = 0, hasBlob: Bool = true
  ) -> (table: String, values: KeyValuePairs<String, RowValue>) {
    (
      "attachments",
      [
        "id": .text(id), "message_id": .text(messageId),
        "conversation_id": .text(messageId.hasPrefix("w") ? "c-whistle" : "c-direct"),
        "message_timestamp": 1_000, "item_index": .integer(index),
        "kind": "IMAGE", "media_type": "image/jpeg", "sniffed_type": nil, "filename": nil,
        "size": 3000, "padded_size": 4096, "width": 10, "height": 20, "duration_ms": nil,
        "blob_id": hasBlob ? .text("blob-\(id)") : .null,
        "blob_key": .blob((0..<32).map { UInt8($0) }),
        "digest": .blob([UInt8](repeating: 1, count: 32)),
        "local_file": localFile.map(RowValue.text) ?? .null, "source_uri": nil,
        "transfer_state": .text(state), "transferred_bytes": .integer(transferred),
        "upload_url": uploadUrl.map(RowValue.text) ?? .null, "uploaded_at": nil,
        "peer_fetch_state": nil, "peer_delete_state": nil,
      ]
    )
  }

  private static func put(
    _ kit: BackupKit, _ row: (table: String, values: KeyValuePairs<String, RowValue>)
  ) async throws {
    try await kit.put(row.table, row.values)
  }
}
