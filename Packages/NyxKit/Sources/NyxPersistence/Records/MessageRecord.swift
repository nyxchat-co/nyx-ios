import GRDB

/// A row of `messages`: nyx-android's `MessageEntity`
/// (`data/local/database/entity/MessageEntity.kt`), a message with its decrypted content, in the
/// encrypted database.
///
/// `id` is a key of this device only: the child tables (`attachments`, `message_recipients`,
/// `link_preview_thumbs`) hang off it, and it is never compared with an id read from a frame. The
/// message's identity is the pair (`wireSenderId`, `wireId`): the DID the message travelled under
/// and the DIDComm id its sender gave it, which is unique per sender and not across senders, since
/// two members of a group may send the same id. Our own rows have `wireId` equal to `id`; an
/// inbound row has a random local `id` and the frame's id in `wireId`.
///
/// `senderId` is who the message is attributed to on this device (ours or a peer's), and it can be
/// rewritten: when we join a group again, our messages from before the leave move to the new group
/// DID. `wireSenderId` is never rewritten, because peers still hold those messages under the DID
/// they were sent from, and a quote or a delete from a peer names that one.
///
/// The foreign key to `conversations` deletes the message with its conversation, and the message's
/// `attachments`, `message_recipients` and `link_preview_thumbs` rows go with it by theirs. The enum columns hold the
/// Kotlin name: `status` a `MessageStatus`, `type` a `MessageType`.
public struct MessageRecord: Codable, Sendable, Hashable, FetchableRecord, PersistableRecord {
  public static let databaseTableName = "messages"

  public var id: String
  /// The DIDComm id this message travels under, unique per `wireSenderId`.
  public var wireId: String
  public var conversationId: String
  public var senderId: String
  public var content: String
  public var timestamp: Int64
  /// A `MessageStatus` name.
  public var status: String
  /// A `MessageType` name.
  public var type: String
  /// A JSON array of attachment references, from before the `attachments` table: kept in the
  /// schema, neither written nor read (`MessageMapper`).
  public var attachmentReferences: String?
  public var replyToMessageId: String?
  /// The `reply_to` JSON a reply carried (id, from, kind, snippet), kept so the quote survives the
  /// original being gone; `replyToMessageId` mirrors its id for lookups.
  public var replyQuote: String?
  /// The link preview the message carries (url, title, description, whether it has a thumbnail) as
  /// JSON, nil for a message with none. The thumbnail itself is a `LinkPreviewThumbRecord`.
  public var linkPreview: String?
  /// The DID the message travelled under: `senderId` when the row is written, and `senderId` alone
  /// moves afterwards.
  public var wireSenderId: String
  /// The disappearing-message lifetime in seconds the message was sent or received under, nil for a
  /// message that does not disappear.
  public var ttlSecs: Int?
  /// When the message disappears, in milliseconds since 1970: its first display plus `ttlSecs`.
  /// Nil until the clock starts, and for a message that does not disappear.
  public var expiresAt: Int64?
  /// The message is a view-once item: its content is shown once and then removed.
  public var viewOnce: Bool
  /// When the view-once content was opened, nil until it is.
  public var viewedAt: Int64?
  /// When the sender last edited the message, nil for one never edited.
  public var editedAt: Int64?
  /// When the message was deleted for everyone, nil for one that was not.
  public var deletedAt: Int64?
  /// When a scheduled message is to be sent; nil for every other message.
  public var scheduledAt: Int64?
  /// The counter of the newest pin frame about the message, kept after an unpin so an older frame
  /// that arrives late changes nothing; nil for a message never pinned.
  public var pinnedAt: Int64?
  /// When the pin ends in milliseconds since 1970, 0 for a pin that does not end, nil when the
  /// message is not pinned.
  public var pinnedUntil: Int64?
  /// The DID of whoever sent the newest pin frame, also after an unpin.
  public var pinnedBy: String?
  /// The validated `mentions` array of a group message as JSON, nil for a message with none.
  public var mentions: String?
  /// When the reminder on this note first fires, in milliseconds since 1970; nil for a note with
  /// none.
  public var remindAt: Int64?
  /// A `ReminderRepeat` wire name: how the reminder repeats, `none` when it does not or when there is no reminder, as Room's column
  /// is NOT NULL.
  public var remindRepeat: String
  /// When the row left the device: first taken by the mediator, or moved to `SENT` or beyond. Nil
  /// until then. Unlike `timestamp`, it is when the copy left, not when it was composed.
  public var sentAt: Int64?
  /// A message our other device sent, which a `sync sent` item filed here. That device holds its
  /// session with the peer, so it resends the message after the peer restored, never this one.
  public var fromSync: Bool

  public init(
    id: String,
    wireId: String,
    conversationId: String,
    senderId: String,
    content: String,
    timestamp: Int64,
    status: String,
    type: String,
    attachmentReferences: String? = nil,
    replyToMessageId: String? = nil,
    replyQuote: String? = nil,
    linkPreview: String? = nil,
    wireSenderId: String? = nil,
    ttlSecs: Int? = nil,
    expiresAt: Int64? = nil,
    viewOnce: Bool = false,
    viewedAt: Int64? = nil,
    editedAt: Int64? = nil,
    deletedAt: Int64? = nil,
    scheduledAt: Int64? = nil,
    pinnedAt: Int64? = nil,
    pinnedUntil: Int64? = nil,
    pinnedBy: String? = nil,
    mentions: String? = nil,
    remindAt: Int64? = nil,
    remindRepeat: String = "none",
    sentAt: Int64? = nil,
    fromSync: Bool = false
  ) {
    self.id = id
    self.wireId = wireId
    self.conversationId = conversationId
    self.senderId = senderId
    self.content = content
    self.timestamp = timestamp
    self.status = status
    self.type = type
    self.attachmentReferences = attachmentReferences
    self.replyToMessageId = replyToMessageId
    self.replyQuote = replyQuote
    self.linkPreview = linkPreview
    self.wireSenderId = wireSenderId ?? senderId
    self.ttlSecs = ttlSecs
    self.expiresAt = expiresAt
    self.viewOnce = viewOnce
    self.viewedAt = viewedAt
    self.editedAt = editedAt
    self.deletedAt = deletedAt
    self.scheduledAt = scheduledAt
    self.pinnedAt = pinnedAt
    self.pinnedUntil = pinnedUntil
    self.pinnedBy = pinnedBy
    self.mentions = mentions
    self.remindAt = remindAt
    self.remindRepeat = remindRepeat
    self.sentAt = sentAt
    self.fromSync = fromSync
  }

  /// The columns, under Room's names.
  enum CodingKeys: String, CodingKey, CaseIterable {
    case id
    case wireId = "wire_id"
    case conversationId = "conversation_id"
    case senderId = "sender_id"
    case content
    case timestamp
    case status
    case type
    case attachmentReferences = "attachment_references"
    case replyToMessageId = "reply_to_message_id"
    case replyQuote = "reply_quote"
    case linkPreview = "link_preview"
    case wireSenderId = "wire_sender_id"
    case ttlSecs = "ttl_secs"
    case expiresAt = "expires_at"
    case viewOnce = "view_once"
    case viewedAt = "viewed_at"
    case editedAt = "edited_at"
    case deletedAt = "deleted_at"
    case scheduledAt = "scheduled_at"
    case pinnedAt = "pinned_at"
    case pinnedUntil = "pinned_until"
    case pinnedBy = "pinned_by"
    case mentions
    case remindAt = "remind_at"
    case remindRepeat = "repeat"
    case sentAt = "sent_at"
    case fromSync = "from_sync"
  }
}
