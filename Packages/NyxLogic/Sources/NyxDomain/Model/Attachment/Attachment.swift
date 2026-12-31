public import NyxProtocol

/// One item of an attachment message, as the domain and the UI see it
/// (`docs/protocols/attachments.md`, "On the device").
///
/// It carries what a bubble draws and nothing that opens the blob: the key, the digest, the blob
/// id, the upload session and the local file name stay in the data layer, in the item's
/// `attachments` row. A thumbnail is read separately, so a message list never loads one; the
/// waveform of a voice note is at most 100 bytes and comes with the item, since its bubble draws it
/// at rest.
public struct Attachment: Sendable, Hashable {
  /// The local id of the item, unique on this device; never the blob id.
  public var id: String
  /// The item's position in its message, from 0.
  public var index: Int
  /// What the item is, which decides how it is shown.
  public var kind: AttachmentKind
  /// The media type the descriptor claims.
  public var mediaType: String
  /// The media type the bytes were recognised as, once they were; nil before.
  public var sniffedType: String?
  /// A display string for a file, already sanitised; never a path.
  public var filename: String?
  /// The plaintext length in bytes.
  public var size: Int64
  /// Width in pixels, for images and video.
  public var width: Int?
  /// Height in pixels, for images and video.
  public var height: Int?
  /// Duration in milliseconds, for voice and video.
  public var durationMs: Int64?
  /// Where the item is in its send or receive pipeline.
  public var transferState: TransferState
  /// How much of the upload or download is done, in bytes.
  public var transferredBytes: Int64
  /// What the gateway reported about its download, in whistle threads only; nil everywhere else.
  public var peerFetchState: PeerFetchState?
  /// The voice note's amplitude levels, 0 (silence) to 255 (full scale), sampled evenly over its
  /// length; nil for every other kind, and for a voice note whose sender sent
  /// none.
  public var waveform: [Int]?
  /// Whether the bytes are what `mediaType` says, by the data layer's sniffer: nil
  /// before the bytes were sniffed, and when the sniffer recognised nothing in them, so there is
  /// nothing to hold the claim against.
  public var matchesClaim: Bool?

  public init(
    id: String,
    index: Int,
    kind: AttachmentKind,
    mediaType: String,
    sniffedType: String?,
    filename: String?,
    size: Int64,
    width: Int?,
    height: Int?,
    durationMs: Int64?,
    transferState: TransferState,
    transferredBytes: Int64,
    peerFetchState: PeerFetchState?,
    waveform: [Int]? = nil,
    matchesClaim: Bool? = nil
  ) {
    self.id = id
    self.index = index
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
    self.waveform = waveform
    self.matchesClaim = matchesClaim
  }
}

/// Where an attachment item is in its pipeline (`docs/protocols/attachments.md`, "On the device").
/// The raw value is the Kotlin name, which nyx-android stores.
///
/// The sender's item moves `preparing → encrypted → uploading → uploaded`, or ends in `failed`;
/// the items of a `failed` message whose blob outlived its replay window end in
/// `expiredBeforeSending`. The receiver's item moves `remote → downloading → available`,
/// or ends in `expired`, `corrupt` or `refused`.
public enum TransferState: String, Sendable, Hashable, CaseIterable {
  /// Being re-encoded, transcoded or encrypted from its source.
  case preparing = "PREPARING"
  /// Encrypted into its local file, waiting for an upload grant.
  case encrypted = "ENCRYPTED"
  /// Uploading; the session is kept so the upload resumes.
  case uploading = "UPLOADING"
  /// Uploaded; the descriptor can go out once every item of the message is here.
  case uploaded = "UPLOADED"
  /// The send failed for good (a permanent refusal, a lost source, a failed preparation).
  case failed = "FAILED"
  /// An item of a `failed` message that can no longer go under that message: a blob of it is past
  /// `uploaded_at + R − 1 day` by the local clock. Shown as "Expired before sending"; a
  /// Resend sends the message again as a new one.
  case expiredBeforeSending = "EXPIRED_BEFORE_SENDING"
  /// Known from a descriptor, not downloaded yet.
  case remote = "REMOTE"
  /// Downloading; each chunk is verified as it lands.
  case downloading = "DOWNLOADING"
  /// Downloaded, and the digest and the padding checked: ready to show or export.
  case available = "AVAILABLE"
  /// The blob is gone from the server: its lifetime ran out before the download.
  case expired = "EXPIRED"
  /// The download failed verification; the file was deleted.
  case corrupt = "CORRUPT"
  /// Not accepted: a kind or size this device does not take from this sender.
  case refused = "REFUSED"
}

/// What the organisation's gateway reported about fetching an item a source sent (`fetch-status`,
/// `docs/protocols/attachments.md`, "`delivered` and `fetch-status`"). Only whistle threads track
/// it. The raw value is the Kotlin name, which nyx-android stores.
public enum PeerFetchState: String, Sendable, Hashable, CaseIterable {
  /// No report yet.
  case none = "NONE"
  /// The gateway downloaded and stored the item; the source deletes its blob.
  case fetched = "FETCHED"
  /// The blob was gone before the gateway fetched it.
  case expired = "EXPIRED"
  /// The gateway's download failed verification.
  case corrupt = "CORRUPT"
  /// The gateway did not accept the item.
  case refused = "REFUSED"
}

/// The Coil model of an attachment image on Android, and the request of `AttachmentImageLoading`
/// here (`docs/protocols/attachments.md`, "On the device"): one item, or its preview, named by the
/// item's local id. It carries no path, no blob id and no key: the loader looks the item up when a
/// request runs, so a reference the UI holds opens nothing by itself.
///
/// The third part is Android's `LinkPreviewImageRef`: the thumbnail of a message's link preview,
/// named by the message's id, which `attachmentId` then holds.
public struct AttachmentImageRef: Sendable, Hashable {
  /// The item's local id, `attachments.id`; never the blob id.
  public var attachmentId: String
  public var part: Part

  public init(attachmentId: String, part: Part) {
    self.attachmentId = attachmentId
    self.part = part
  }

  /// Which image of the item. The raw value is the Kotlin name.
  public enum Part: String, Sendable, Hashable, CaseIterable {
    /// The item itself: a received image once it is `available`, or one this device sent.
    case item = "ITEM"

    /// The descriptor's thumbnail, `attachment_previews.thumb`, shown until the item is here.
    case preview = "PREVIEW"

    /// An animated item, played and looping: read through `AttachmentImageLoading.animation(for:)`.
    case animated = "ANIMATED"

    /// An animated item's first frame, for a person who has turned animations off.
    case firstFrame = "FIRST_FRAME"

    /// The thumbnail of a message's link preview, `link_preview_thumb.thumb`, read by the id of
    /// the message it belongs to.
    case linkPreview = "LINK_PREVIEW"

    /// A profile or group picture: `attachmentId` holds the picture's revision, a colon and the
    /// id of the conversation that holds it, empty for our own (`avatar(of:rev:)`).
    case avatar = "AVATAR"

    /// The picture the user put on a contact, named as `avatar` names theirs, by its own revision.
    case localAvatar = "LOCAL_AVATAR"
  }

  /// The picture at revision `rev` of the conversation `conversationId`, or our own when that is
  /// nil. The revision is part of the reference, so a changed picture is a new image.
  public static func avatar(of conversationId: String?, rev: Int64) -> AttachmentImageRef {
    AttachmentImageRef(attachmentId: "\(rev):\(conversationId ?? "")", part: .avatar)
  }

  /// The picture a direct chat's contact is drawn with: the one the user put on them, else the one
  /// they set, else none. The only way to a contact's picture.
  public static func contactAvatar(
    of conversationId: String, localRev: Int64?, hasAvatar: Bool, avatarRev: Int64
  ) -> AttachmentImageRef? {
    if let localRev {
      return AttachmentImageRef(
        attachmentId: "\(localRev):\(conversationId)", part: .localAvatar)
    }
    return hasAvatar ? .avatar(of: conversationId, rev: avatarRev) : nil
  }

  /// The conversation id an `avatar` or `localAvatar` reference names, nil for our own picture or
  /// a reference that is neither.
  public var avatarConversationId: String? {
    guard part == .avatar || part == .localAvatar, let colon = attachmentId.firstIndex(of: ":")
    else { return nil }
    let id = attachmentId[attachmentId.index(after: colon)...]
    return id.isEmpty ? nil : String(id)
  }

  /// The item `attachmentId` itself.
  public static func item(_ attachmentId: String) -> AttachmentImageRef {
    AttachmentImageRef(attachmentId: attachmentId, part: .item)
  }

  /// The preview of the item `attachmentId`.
  public static func preview(_ attachmentId: String) -> AttachmentImageRef {
    AttachmentImageRef(attachmentId: attachmentId, part: .preview)
  }

  /// The animated item `attachmentId`, played, or as its first frame when not `playing`.
  public static func animated(_ attachmentId: String, playing: Bool) -> AttachmentImageRef {
    AttachmentImageRef(attachmentId: attachmentId, part: playing ? .animated : .firstFrame)
  }

  /// The link preview thumbnail of the message `messageId`.
  public static func linkPreview(messageId: String) -> AttachmentImageRef {
    AttachmentImageRef(attachmentId: messageId, part: .linkPreview)
  }
}

extension AttachmentKind {
  /// `messages.type` is the kind of the first item.
  public var messageType: MessageType {
    switch self {
    case .image: .image
    case .video: .video
    case .voice: .audio
    case .file: .file
    }
  }
}
