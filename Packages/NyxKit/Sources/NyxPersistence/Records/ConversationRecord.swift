import GRDB

/// A row of `conversations`: nyx-android's `ConversationEntity`
/// (`data/local/database/entity/ConversationEntity.kt`), a conversation's metadata with its
/// participants serialized as JSON (`ConversationMapper.serializeParticipants(_:)`).
///
/// The last message is not on the row: the message queries give it. The enum columns hold the
/// Kotlin name: `type` a `ConversationType`, `status` a `ConversationStatus`.
public struct ConversationRecord: Codable, Sendable, Hashable, FetchableRecord,
  PersistableRecord
{
  public static let databaseTableName = "conversations"

  public var id: String
  public var displayName: String?
  /// The participants, a JSON array (`ConversationMapper`).
  public var participants: String
  public var unreadCount: Int
  public var isPinned: Bool
  /// When the mute ends, in milliseconds since 1970: nil while not muted, `Int64.max` for always.
  public var mutedUntil: Int64?
  public var timestamp: Int64
  /// A `ConversationType` name.
  public var type: String
  /// A `ConversationStatus` name; `ACTIVE` unless given.
  public var status: String
  /// The directory id of the organisation behind a `WHISTLE` conversation, nil for every other
  /// type.
  ///
  /// Kept beside the participants because the organisation's DID is rebound from the public opener
  /// DID to a per-thread DID when the whistle is accepted, and the directory id is the only stable
  /// handle left afterwards.
  public var orgId: String?
  /// The absolute logo URL on the mediator origin of a `WHISTLE` conversation, nil otherwise.
  ///
  /// Direct and group avatars are generated locally and stored elsewhere; only organisations have
  /// an image that is fetched, and it is only ever fetched from the mediator host.
  public var logoUrl: String?
  /// The lifetime in seconds new messages of the chat are given, 0 for none.
  public var disappearSecs: Int
  /// The revision of the chat's timer: a timer replaces the stored one only with a higher revision.
  /// 64 bits wide, as the timer frame's `rev` is.
  public var disappearRev: Int64
  /// The revision of the name a peer or a group's creator set: a direct chat's peer name, a
  /// group's name. 0 until one arrives or is set.
  public var nameRev: Int64
  /// The revision of the picture a direct chat's peer set (0 until one arrives): a higher one
  /// replaces it.
  public var avatarRev: Int64
  /// Whether `conversation_avatars` holds a picture for the chat, so a list never reads the table.
  public var hasAvatar: Bool
  /// Whether our own picture goes to the peer of this direct chat: on until the user turns it off.
  public var shareAvatar: Bool
  /// How the contact was verified (the name of the method), nil while it is not.
  public var verifiedVia: String?
  /// When the contact was verified, in milliseconds since 1970, nil while it is not.
  public var verifiedAt: Int64?
  /// How the chat's scan handshake reached this device, nil for a chat that did not start from a
  /// scan.
  public var scanIntake: String?
  /// The nonce of the scan the chat started from, nil for a chat that did not start from one.
  public var scanNonce: String?
  /// The 32-byte secret only the two ends of this direct chat hold, in unpadded base64url: the key
  /// of the recognition tags (`ContactFingerprint.knownTag`). Nil for a chat without one, which is
  /// never tagged and never recognised. It goes with the row.
  public var pairSecret: String?
  /// The conversation is hidden: every list, search and count leaves it out until the secret code
  /// reveals the hidden list. Its routing and wire behaviour are unchanged. An archive made before
  /// the column existed imports with the chat visible (the column's default).
  public var isHidden: Bool
  /// The user marked the conversation unread by hand: the list shows a dot and the badge counts it
  /// as one.
  public var markedUnread: Bool
  /// The user blocked the contact: nothing they send is kept, shown or notified, and no call is
  /// taken from or placed to them.
  public var blocked: Bool
  /// The conversation sits in the archive, out of the main list.
  public var isArchived: Bool
  /// The text left in the chat's composer, nil while there is none. Never leaves the phone.
  public var draftText: String?
  /// The local id of the message the draft replies to, nil for a draft that replies to none.
  public var draftReplyToId: String?
  /// When the draft was last written, in milliseconds since 1970, nil while there is no draft.
  public var draftAt: Int64?
  /// A message that mentions us is among the unread ones. Meaningful only while `unreadCount` is
  /// above zero: the next unread message starts the flag afresh.
  public var unreadMention: Bool
  /// Unused: no mention gets through a mute any more. The column stays because the schema mirrors
  /// Android's Room export (`SchemaParityTests`).
  public var mentionAlerted: Bool

  public init(
    id: String,
    displayName: String?,
    participants: String,
    unreadCount: Int = 0,
    isPinned: Bool = false,
    mutedUntil: Int64? = nil,
    timestamp: Int64,
    type: String,
    status: String = "ACTIVE",
    orgId: String? = nil,
    logoUrl: String? = nil,
    disappearSecs: Int = 0,
    disappearRev: Int64 = 0,
    nameRev: Int64 = 0,
    avatarRev: Int64 = 0,
    hasAvatar: Bool = false,
    shareAvatar: Bool = true,
    verifiedVia: String? = nil,
    verifiedAt: Int64? = nil,
    scanIntake: String? = nil,
    scanNonce: String? = nil,
    pairSecret: String? = nil,
    isHidden: Bool = false,
    markedUnread: Bool = false,
    blocked: Bool = false,
    isArchived: Bool = false,
    draftText: String? = nil,
    draftReplyToId: String? = nil,
    draftAt: Int64? = nil,
    unreadMention: Bool = false,
    mentionAlerted: Bool = false
  ) {
    self.id = id
    self.displayName = displayName
    self.participants = participants
    self.unreadCount = unreadCount
    self.isPinned = isPinned
    self.mutedUntil = mutedUntil
    self.timestamp = timestamp
    self.type = type
    self.status = status
    self.orgId = orgId
    self.logoUrl = logoUrl
    self.disappearSecs = disappearSecs
    self.disappearRev = disappearRev
    self.nameRev = nameRev
    self.avatarRev = avatarRev
    self.hasAvatar = hasAvatar
    self.shareAvatar = shareAvatar
    self.verifiedVia = verifiedVia
    self.verifiedAt = verifiedAt
    self.scanIntake = scanIntake
    self.scanNonce = scanNonce
    self.pairSecret = pairSecret
    self.isHidden = isHidden
    self.markedUnread = markedUnread
    self.blocked = blocked
    self.isArchived = isArchived
    self.draftText = draftText
    self.draftReplyToId = draftReplyToId
    self.draftAt = draftAt
    self.unreadMention = unreadMention
    self.mentionAlerted = mentionAlerted
  }

  /// The columns, under Room's names.
  enum CodingKeys: String, CodingKey, CaseIterable {
    case id
    case displayName = "display_name"
    case participants
    case unreadCount = "unread_count"
    case isPinned = "is_pinned"
    case mutedUntil = "muted_until"
    case timestamp
    case type
    case status
    case orgId = "org_id"
    case logoUrl = "logo_url"
    case disappearSecs = "disappear_secs"
    case disappearRev = "disappear_rev"
    case nameRev = "name_rev"
    case avatarRev = "avatar_rev"
    case hasAvatar = "has_avatar"
    case shareAvatar = "share_avatar"
    case verifiedVia = "verified_via"
    case verifiedAt = "verified_at"
    case scanIntake = "scan_intake"
    case scanNonce = "scan_nonce"
    case pairSecret = "pair_secret"
    case isHidden = "is_hidden"
    case markedUnread = "marked_unread"
    case blocked
    case isArchived = "is_archived"
    case draftText = "draft_text"
    case draftReplyToId = "draft_reply_to_id"
    case draftAt = "draft_at"
    case unreadMention = "unread_mention"
    case mentionAlerted = "mention_alerted"
  }
}
