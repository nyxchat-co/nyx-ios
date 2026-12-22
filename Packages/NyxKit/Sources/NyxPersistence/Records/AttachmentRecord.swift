import Foundation
import GRDB

/// One item of an attachment message (`docs/protocols/attachments.md`, "On the device"): a row of
/// `attachments`, nyx-android's `AttachmentEntity`.
///
/// The row holds the item's only copy of its blob key and digest, so it lives exactly as long as
/// its message: the foreign key deletes it with the message, and with the conversation through the
/// message. The ciphertext itself is a file under the attachments directory, named by `localFile`;
/// a file no row names is deleted by the orphan sweep.
///
/// (`message_id`, `item_index`) is unique (`index_attachments_message_id_item_index`), an index
/// that also serves the lookups by message; `blob_id` has an index of its own.
///
/// `conversationId` and `messageTimestamp` repeat the message's own, which never change for a
/// message (a resend is a new message with its own rows), so a conversation's media screen reads
/// its items newest first by the `(conversation_id, message_timestamp DESC, message_id DESC,
/// item_index)` index alone and stops at its limit, however many text messages lie between the
/// items. Folding one conversation into another moves the rows with the messages
/// (`MessageStore.moveMessagesToConversation`).
///
/// The enum columns hold the Kotlin name: `kind` an `AttachmentKind`, `transferState` a
/// `TransferState`, `peerFetchState` a `PeerFetchState`, `peerDeleteState` a `PeerDeleteState`.
///
/// Two records are equal when every column is, the bytes compared by content. The hash is the
/// id's, and the description and the mirror leave out the blob id, the key, the digest, the upload
/// session, the source and the file names, so a record never leaks them into a log.
public struct AttachmentRecord: Codable, Sendable, Equatable, FetchableRecord, PersistableRecord {
  public static let databaseTableName = "attachments"

  /// A local UUID, never the blob id.
  public var id: String
  public var messageId: String
  /// The message's conversation.
  public var conversationId: String
  /// The message's timestamp, epoch millis.
  public var messageTimestamp: Int64
  /// The item's position in its descriptor, from 0.
  public var itemIndex: Int
  public var kind: String
  /// The media type the descriptor claims.
  public var mediaType: String
  /// The media type the decrypted bytes were recognised as; nil until they were sniffed.
  public var sniffedType: String?
  /// A sanitised display name, files only.
  public var filename: String?
  /// The true plaintext length.
  public var size: Int64
  public var paddedSize: Int64
  public var width: Int?
  public var height: Int?
  public var durationMs: Int64?
  /// The mediator-minted blob id; nil on the sender until the upload grant.
  public var blobId: String?
  /// `K`, the 32-byte `nyx-blob-1` key. On a `PREPARING` item encrypted again from this device's
  /// own copy, the copy's key, until the item is `ENCRYPTED` under a fresh one.
  public var blobKey: Data?
  /// SHA-256 of the whole uploaded object, 32 bytes.
  public var digest: Data?
  /// The ciphertext's file name under the attachments directory.
  public var localFile: String?
  /// What the item is prepared from, kept until it is encrypted: the picked source, or,
  /// for an item of a message sent again past its replay window, the file name of this device's
  /// own copy of the item it replaces.
  public var sourceUri: String?
  public var transferState: String
  public var transferredBytes: Int64
  /// The upload session or relay handle, so an upload resumes.
  public var uploadUrl: String?
  /// When the upload finished, on the local clock; local use only.
  public var uploadedAt: Int64?
  /// Whistle threads only; nil everywhere else.
  public var peerFetchState: String?
  /// Whistle threads only: whether this item's blob is still to delete on the mediator once the
  /// gateway fetched it (`PENDING`), or was (`DONE`); nil, as everywhere else, when nothing is owed
  ///.
  public var peerDeleteState: String?

  public init(
    id: String,
    messageId: String,
    conversationId: String,
    messageTimestamp: Int64,
    itemIndex: Int,
    kind: String,
    mediaType: String,
    sniffedType: String? = nil,
    filename: String? = nil,
    size: Int64,
    paddedSize: Int64,
    width: Int? = nil,
    height: Int? = nil,
    durationMs: Int64? = nil,
    blobId: String? = nil,
    blobKey: Data? = nil,
    digest: Data? = nil,
    localFile: String? = nil,
    sourceUri: String? = nil,
    transferState: String,
    transferredBytes: Int64 = 0,
    uploadUrl: String? = nil,
    uploadedAt: Int64? = nil,
    peerFetchState: String? = nil,
    peerDeleteState: String? = nil
  ) {
    self.id = id
    self.messageId = messageId
    self.conversationId = conversationId
    self.messageTimestamp = messageTimestamp
    self.itemIndex = itemIndex
    self.kind = kind
    self.mediaType = mediaType
    self.sniffedType = sniffedType
    self.filename = filename
    self.size = size
    self.paddedSize = paddedSize
    self.width = width
    self.height = height
    self.durationMs = durationMs
    self.blobId = blobId
    self.blobKey = blobKey
    self.digest = digest
    self.localFile = localFile
    self.sourceUri = sourceUri
    self.transferState = transferState
    self.transferredBytes = transferredBytes
    self.uploadUrl = uploadUrl
    self.uploadedAt = uploadedAt
    self.peerFetchState = peerFetchState
    self.peerDeleteState = peerDeleteState
  }

  /// The columns, under Room's names.
  enum CodingKeys: String, CodingKey, CaseIterable {
    case id
    case messageId = "message_id"
    case conversationId = "conversation_id"
    case messageTimestamp = "message_timestamp"
    case itemIndex = "item_index"
    case kind
    case mediaType = "media_type"
    case sniffedType = "sniffed_type"
    case filename
    case size
    case paddedSize = "padded_size"
    case width
    case height
    case durationMs = "duration_ms"
    case blobId = "blob_id"
    case blobKey = "blob_key"
    case digest
    case localFile = "local_file"
    case sourceUri = "source_uri"
    case transferState = "transfer_state"
    case transferredBytes = "transferred_bytes"
    case uploadUrl = "upload_url"
    case uploadedAt = "uploaded_at"
    case peerFetchState = "peer_fetch_state"
    case peerDeleteState = "peer_delete_state"
  }
}

extension AttachmentRecord: Hashable {
  public func hash(into hasher: inout Hasher) {
    hasher.combine(id)
  }
}

extension AttachmentRecord: CustomStringConvertible, CustomReflectable {
  /// The columns that open nothing.
  public var description: String {
    "AttachmentRecord(id: \(id), itemIndex: \(itemIndex), kind: \(kind), mediaType: \(mediaType), "
      + "size: \(size), paddedSize: \(paddedSize), transferState: \(transferState), "
      + "transferredBytes: \(transferredBytes))"
  }

  /// The columns of `description`, for `dump` and the debugger.
  public var customMirror: Mirror {
    Mirror(
      self,
      children: [
        "id": id, "itemIndex": itemIndex, "kind": kind, "mediaType": mediaType, "size": size,
        "paddedSize": paddedSize, "transferState": transferState,
        "transferredBytes": transferredBytes,
      ],
      displayStyle: .struct)
  }
}
