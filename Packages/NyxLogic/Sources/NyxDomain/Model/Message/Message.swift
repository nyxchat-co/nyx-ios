import Foundation
import NyxFoundation
public import NyxProtocol

/// A message in a conversation, as the domain and the UI see it.
///
/// Times are milliseconds since 1970-01-01 00:00 UTC, as nyx-android stores them.
public struct Message: Sendable, Hashable {
  /// Identifier of the message on this device. It is a local key, never compared with an id read
  /// from a frame; the message's identity is (`wireSenderId`, `wireId`) (`MessageRef`).
  public var id: String
  /// The conversation this message belongs to.
  public var conversationId: String
  /// The user who sent the message, as this device attributes it: when we join a group again our
  /// earlier messages move to our new group DID, so it can differ from `wireSenderId`.
  public var senderId: String
  /// Text content of the message; an attachment message's caption.
  public var content: String
  /// When the message was sent.
  public var timestamp: Int64
  /// Delivery status.
  public var status: MessageStatus
  /// Type of content.
  public var type: MessageType
  /// The message's attachment items, in item order; empty for a text message.
  public var attachments: [Attachment]
  /// What this message replies to, if it is a reply.
  public var replyTo: ReplyTo?
  /// The preview of the link in the text that the sender built, if there is one. Whether there is
  /// a thumbnail is `LinkPreview.hasThumb`; the thumbnail itself is read from its own table.
  public var linkPreview: LinkPreview?
  /// The members a group message names, in text order; empty for any other message.
  public var mentions: [Mention]
  /// When the message was last edited, if it was.
  public var editedAt: Int64?
  /// When the message was deleted, if it was.
  public var deletedAt: Int64?
  /// When a `scheduled` message is to be sent. Nil for every other message, except a scheduled
  /// message that failed before its time, which keeps it so the outbox does not send it early.
  /// While it is scheduled `timestamp` holds the same time, which puts the bubble at the bottom of
  /// the chat, and the send replaces it with the send's own time.
  public var scheduledAt: Int64?
  /// The reminder on this note, only ever on a note of the Note to self chat.
  public var reminder: NoteReminder?
  /// The lifetime in seconds the message was sent or received under, nil for one that does not
  /// disappear.
  public var ttlSecs: Int?
  /// When the message disappears (milliseconds), nil until its clock starts and for a message that
  /// does not disappear.
  public var expiresAt: Int64?
  /// The message's attachment is a view-once item.
  public var viewOnce: Bool
  /// When the view-once content was opened, nil until it is.
  public var viewedAt: Int64?
  /// The DIDComm id the message travels under, unique per sender. Our own message has the same
  /// value as `id`; a received one has the id of its frame, and a local `id` of its own.
  public var wireId: String
  /// The DID the message travelled under, which peers know it by and which a quote or a delete of
  /// it names: `senderId` at creation, and unlike it never rewritten.
  public var wireSenderId: String

  public init(
    id: String,
    conversationId: String,
    senderId: String,
    content: String,
    timestamp: Int64,
    status: MessageStatus,
    type: MessageType,
    attachments: [Attachment] = [],
    replyTo: ReplyTo? = nil,
    linkPreview: LinkPreview? = nil,
    mentions: [Mention] = [],
    editedAt: Int64? = nil,
    deletedAt: Int64? = nil,
    wireId: String? = nil,
    wireSenderId: String? = nil,
    ttlSecs: Int? = nil,
    expiresAt: Int64? = nil,
    viewOnce: Bool = false,
    viewedAt: Int64? = nil,
    scheduledAt: Int64? = nil,
    reminder: NoteReminder? = nil
  ) {
    self.id = id
    self.conversationId = conversationId
    self.senderId = senderId
    self.content = content
    self.timestamp = timestamp
    self.status = status
    self.type = type
    self.attachments = attachments
    self.replyTo = replyTo
    self.linkPreview = linkPreview
    self.mentions = mentions
    self.editedAt = editedAt
    self.deletedAt = deletedAt
    self.wireId = wireId ?? id
    self.wireSenderId = wireSenderId ?? senderId
    self.ttlSecs = ttlSecs
    self.expiresAt = expiresAt
    self.viewOnce = viewOnce
    self.viewedAt = viewedAt
    self.scheduledAt = scheduledAt
    self.reminder = reminder
  }

  /// The message's identity: the DID it travelled under and the id its sender gave it.
  public var ref: MessageRef { MessageRef(senderId: wireSenderId, wireId: wireId) }

  public var isDeleted: Bool { deletedAt != nil }

  /// A new text message from `senderId` in `conversationId`: a fresh UUID v4 id in lowercase, as
  /// Android's `UUID.toString()` writes it, the wall clock's time, `sending`.
  public static func createTextMessage(
    conversationId: String,
    senderId: String,
    content: String,
    clock: any NyxClock = SystemClock()
  ) -> Message {
    Message(
      id: UUID().uuidString.lowercased(),
      conversationId: conversationId,
      senderId: senderId,
      content: content,
      timestamp: clock.currentTimeMillis,
      status: .sending,
      type: .text
    )
  }
}

/// Message delivery status. The raw value is the name nyx-android stores.
public enum MessageStatus: String, Sendable, Hashable, CaseIterable {
  /// The message is being sent to the server.
  case sending = "SENDING"
  /// The message reached the server.
  case sent = "SENT"
  /// The message reached the recipient's device.
  case delivered = "DELIVERED"
  /// The recipient read the message.
  case read = "READ"
  /// The message failed to send.
  case failed = "FAILED"
  /// The message is held on this device until its time (`Message.scheduledAt`): nothing of it has
  /// reached the mediator or the blob store, and it leaves through the normal send path once the
  /// time has come and the session is unlocked.
  case scheduled = "SCHEDULED"
}

/// Type of message content. The raw value is the name nyx-android stores.
public enum MessageType: String, Sendable, Hashable, CaseIterable {
  /// Plain text.
  case text = "TEXT"
  /// An image attachment.
  case image = "IMAGE"
  /// A video attachment.
  case video = "VIDEO"
  /// An audio or voice message.
  case audio = "AUDIO"
  /// A generic file attachment.
  case file = "FILE"
  /// A shared location.
  case location = "LOCATION"
  /// A message the system wrote (such as "User joined").
  case system = "SYSTEM"
}
