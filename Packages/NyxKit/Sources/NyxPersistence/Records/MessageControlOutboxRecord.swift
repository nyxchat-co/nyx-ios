import GRDB

/// A row of `message_control_outbox`: nyx-android's `MessageControlOutboxEntity`, one recipient who
/// is owed the current state of one thing: "recipient R is owed the chat's timer" (`TIMER`), our
/// reaction to a message (`REACTION`), the text of a message of ours (`EDIT`) or the delete of one
/// (`DELETE`).
///
/// The row records the obligation, not the frame: the frame is built from the current rows when it
/// goes out, under a fresh message id. Queuing the key again moves `queuedAt` on, and a pass
/// removes a row only while `queuedAt` is what it read (`MessageControlOutboxStore.removeIfUnchanged`),
/// so a change queued while a frame was in flight stays owed.
///
/// Primary key (`kind`, `conversationId`, `targetSenderDid`, `targetWireId`, `recipientDid`). A
/// `TIMER` or `CONFIRM` row names no message, so its two target columns are empty text.
///
/// Its description names the kind only: the other columns are ids and DIDs.
public struct MessageControlOutboxRecord: Codable, Hashable, Sendable, FetchableRecord,
  PersistableRecord, CustomStringConvertible, CustomDebugStringConvertible
{
  public static let databaseTableName = "message_control_outbox"

  /// A `ControlOutboxKind` name.
  public var kind: String
  public var conversationId: String
  /// The DID the target message travelled under; empty for a row that names no message.
  public var targetSenderDid: String
  /// The wire id of the target message; empty for a row that names no message.
  public var targetWireId: String
  public var recipientDid: String
  public var queuedAt: Int64
  /// What a kind keeps with its row: the proof of a `CONFIRM`, as base64url; nil for the kinds
  /// rebuilt from the chat or the message.
  public var payload: String?
  /// For a `DEVICES` row, whether it tells of a removed linked device (`RemovalTelling`).
  public var removal: Int

  public init(
    kind: String,
    conversationId: String,
    targetSenderDid: String = "",
    targetWireId: String = "",
    recipientDid: String,
    queuedAt: Int64,
    payload: String? = nil,
    removal: Int = RemovalTelling.none
  ) {
    self.kind = kind
    self.conversationId = conversationId
    self.targetSenderDid = targetSenderDid
    self.targetWireId = targetWireId
    self.recipientDid = recipientDid
    self.queuedAt = queuedAt
    self.payload = payload
    self.removal = removal
  }

  /// The columns, in Room's order, under Room's names.
  enum CodingKeys: String, CodingKey, CaseIterable {
    case kind
    case conversationId = "conversation_id"
    case targetSenderDid = "target_sender_did"
    case targetWireId = "target_wire_id"
    case recipientDid = "recipient_did"
    case queuedAt = "queued_at"
    case payload
    case removal
  }

  public var description: String { "MessageControlOutboxRecord(kind=\(kind))" }

  public var debugDescription: String { description }
}

/// What `MessageControlOutboxRecord.removal` holds, the higher winning when a row is queued again.
public enum RemovalTelling {
  public static let none = 0
  /// The list dropped a removed device, and goes like any list: behind the next frame to its
  /// recipient.
  public static let quiet = 1
  /// The person said the removed device was lost or stolen: the row goes at once, also after a
  /// restart.
  public static let atOnce = 2
}

/// What a `message_control_outbox` row owes.
public enum ControlOutboxKind: String, Sendable, CaseIterable {
  /// The chat's disappearing-messages setting, built from the conversation row at flush time.
  case timer = "TIMER"

  /// Our reaction to a message, built from the reaction row at flush time.
  case reaction = "REACTION"

  /// The pin of a message, or its removal, built from the pin row at flush time.
  case pin = "PIN"

  /// The text of a message of ours, built from the message row at flush time.
  case edit = "EDIT"

  /// The `contact-confirm` of a contact who read this device's code in person, its proof kept in `payload`.
  case confirm = "CONFIRM"

  /// The `contact-merge` that asks the peer to fold a newer chat with the same person into this
  /// one, its body kept in `payload`.
  case merge = "MERGE"

  /// "Recipient R is owed the delete of this message of ours": the row names the message, and the
  /// frame lists the ids of every such row the recipient is owed in the chat.
  case delete = "DELETE"

  /// "Recipient R is owed our current display name", built from the account row at flush time.
  case profileName = "PROFILE_NAME"

  /// "Recipient R is owed the name of this group", which only its creator sends; built from the
  /// conversation row at flush time.
  case groupName = "GROUP_NAME"

  /// "Recipient R is owed our current picture", or its removal when we have none or hide it from
  /// R: built from the account and the chat at flush time.
  case profileAvatar = "PROFILE_AVATAR"

  /// "Recipient R is owed the picture of this group", which only its creator sends.
  case groupAvatar = "GROUP_AVATAR"

  /// "Recipient R is owed the start of this group call": the `gcall-start` body, secret included,
  /// kept in `payload` until the frame is ACKed. Never carried in a backup.
  case gcallStart = "GCALL_START"

  /// "Recipient R is owed the end of this group call", `target_wire_id` the call id. Held like a
  /// name: it goes only behind a frame that wakes the recipient anyway.
  case gcallEnd = "GCALL_END"

  /// "Recipient R is owed the ring key of our DID in this group", built from our row of
  /// `group_ring_keys` at flush time. Held like a name: a lone frame would wake the recipient and
  /// a burst of them would show the group's shape.
  case gcallRingKey = "GCALL_RING_KEY"

  /// "Recipient R is owed our signed device list", with the spare bundles of the devices it adds,
  /// as a `DevicesBody` in `payload`. A newer list replaces the one queued. Held like a name:
  /// nothing is sent for it alone.
  case devices = "DEVICES"

  /// "Recipient R is owed a spare bundle of ours", as a `SpareBundle` in `payload`; a new one
  /// replaces the one queued. Held like `devices`.
  case spare = "SPARE"
}
