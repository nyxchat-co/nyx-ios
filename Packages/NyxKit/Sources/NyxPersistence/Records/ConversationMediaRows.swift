import GRDB

/// An item the Media or Files tab lists, with the columns of its message that the tab needs: the
/// display columns of `attachments` as `AttachmentSummary` reads them, and the message's time,
/// sender, status and `expires_at`. The blob key, the digest, the blob id and the file names stay
/// out; the text description leaves out the file name.
public struct ConversationItemRow: Decodable, Sendable, Hashable, FetchableRecord,
  CustomStringConvertible
{
  public var id: String
  public var messageId: String
  public var itemIndex: Int
  public var kind: String
  public var mediaType: String
  public var sniffedType: String?
  public var filename: String?
  public var size: Int64
  public var width: Int?
  public var height: Int?
  public var durationMs: Int64?
  public var transferState: String
  public var transferredBytes: Int64
  public var peerFetchState: String?
  public var timestamp: Int64
  public var senderId: String
  public var messageStatus: String
  public var expiresAt: Int64?

  public init(
    id: String, messageId: String, itemIndex: Int, kind: String, mediaType: String,
    sniffedType: String?, filename: String?, size: Int64, width: Int?, height: Int?,
    durationMs: Int64?, transferState: String, transferredBytes: Int64, peerFetchState: String?,
    timestamp: Int64, senderId: String, messageStatus: String, expiresAt: Int64? = nil
  ) {
    self.id = id
    self.messageId = messageId
    self.itemIndex = itemIndex
    self.kind = kind
    self.mediaType = mediaType
    self.sniffedType = sniffedType
    self.filename = filename
    self.size = size
    self.width = width
    self.height = height
    self.durationMs = durationMs
    self.transferState = transferState
    self.transferredBytes = transferredBytes
    self.peerFetchState = peerFetchState
    self.timestamp = timestamp
    self.senderId = senderId
    self.messageStatus = messageStatus
    self.expiresAt = expiresAt
  }

  public var description: String {
    "ConversationItemRow(itemIndex: \(itemIndex), kind: \(kind), transferState: \(transferState))"
  }
}

/// A message the Links tab reads links out of, from
/// `AttachmentStore.observeLinkMessages(conversationId:now:limit:)`.
/// The text description leaves out the text.
public struct LinkMessageRow: Decodable, Sendable, Hashable, FetchableRecord,
  CustomStringConvertible
{
  public var id: String
  public var content: String
  public var timestamp: Int64
  public var expiresAt: Int64?
  public var linkPreview: String?

  public init(
    id: String, content: String, timestamp: Int64, expiresAt: Int64? = nil, linkPreview: String?
  ) {
    self.id = id
    self.content = content
    self.timestamp = timestamp
    self.expiresAt = expiresAt
    self.linkPreview = linkPreview
  }

  public var description: String { "LinkMessageRow(hasPreview: \(linkPreview != nil))" }
}
