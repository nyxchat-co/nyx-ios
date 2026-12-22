import NyxFoundation
public import NyxProtocol

/// Why a whistle thread takes no attachment message of this shape
/// (`docs/protocols/attachments.md`). The send use case refuses it before anything is stored, with
/// the `AppError.validationError` of `error()`, whose `field` names the reason; `of(_:)` reads it
/// back, so the composer can say which rule the message broke. The raw value is the Kotlin name.
public enum AttachmentRefusal: String, Sendable, Hashable, CaseIterable {
  /// The thread lists no `attachments/1`, or has said nothing yet: its organisation takes no
  /// attachment.
  case notAccepted = "NOT_ACCEPTED"

  /// An item's kind is not in the thread's `receive` list.
  case kindNotAccepted = "KIND_NOT_ACCEPTED"

  /// An item's padded size is over the thread's `max_bytes`.
  case tooLarge = "TOO_LARGE"

  /// A photo or video sent as a file: in a whistle every photo is re-encoded, and there is no "send
  /// as file".
  case photoAsFile = "PHOTO_AS_FILE"

  /// The `field` of the validation error that carries this reason.
  public var field: String {
    switch self {
    case .notAccepted: "whistle_attachments"
    case .kindNotAccepted: "whistle_attachment_kind"
    case .tooLarge: "whistle_attachment_size"
    case .photoAsFile: "whistle_photo_as_file"
    }
  }

  /// The error the refusal is thrown as; its message names the rule and no value.
  public func error() -> AppError {
    .validationError(message: "Whistle refuses this attachment: \(rawValue)", field: field)
  }

  /// The reason `error` carries, or nil when it is not an attachment refusal.
  public static func of(_ error: AppError) -> AttachmentRefusal? {
    guard case .validationError(_, _, let field?, _) = error else { return nil }
    return allCases.first { $0.field == field }
  }
}

/// Why one of this device's attachment messages failed for good, as its bubble tells the user
/// beside Retry (`docs/protocols/attachments.md`, "On the device"). Only the reasons the
/// attachments protocol gives a line for are here: a refusal the user cannot act on, or retries
/// that ran out, leave the row at "Not sent". The raw value is the Kotlin name.
///
/// The transfer layer keeps the reason in memory while the process lives; the `attachments` table
/// has no column for it.
public enum AttachmentSendFailure: String, Sendable, Hashable, CaseIterable {
  /// The source is gone, or so is the right to read it: "Source no longer available".
  case sourceGone = "SOURCE_GONE"

  /// Over the padded size cap: "This file is too large (max 100 MB)".
  case tooLarge = "TOO_LARGE"

  /// A video over 15 minutes, refused before it was transcoded: "This video is too long (max 15
  /// min)".
  case tooLong = "TOO_LONG"

  /// Reading, re-encoding or encrypting the source failed for good: "Couldn't prepare this item".
  case prepareFailed = "PREPARE_FAILED"

  /// `blob/1` was missing on two connections in a row: "Attachments aren't available on this server
  /// yet."
  case serverUnavailable = "SERVER_UNAVAILABLE"

  /// A `rate_limited` above 60 s, a daily limit: "Daily attachment limit reached".
  case dailyLimit = "DAILY_LIMIT"

  /// A whistle thread's organisation does not take the item, by the thread's record once the item
  /// was prepared: "The organisation doesn't accept this file".
  case notAccepted = "NOT_ACCEPTED"
}

/// What one cell of the auto-download settings says (`docs/protocols/attachments.md`, "On the
/// device"): when an item of a kind downloads with no tap. The raw value is the Kotlin name, which
/// nyx-android stores.
public enum AutoDownloadRule: String, Sendable, Hashable, CaseIterable {
  /// On any network.
  case always = "ALWAYS"

  /// On a network marked unmetered only.
  case unmeteredOnly = "UNMETERED_ONLY"

  /// Never: it waits for a tap.
  case never = "NEVER"
}

/// The auto-download settings (`docs/protocols/attachments.md`, "On the device"): a rule for each
/// kind of item, in direct conversations and in groups. Whistle threads have none: an
/// organisation's image waits for the source's tap, whatever the settings say.
///
/// | Conversation | voice | image | video | file |
/// |---|---|---|---|---|
/// | Direct | Always | Always if ≤ 10 MiB | Never | Never |
/// | Group | Always | Unmetered only | Never | Never |
///
/// Those are the `defaults`. The 10 MiB of a direct image is a bound of its own, outside the
/// settings: a direct image larger than that never downloads on its own, whatever its rule.
public struct AutoDownloadSettings: Sendable, Hashable {
  public var direct: [AttachmentKind: AutoDownloadRule]
  public var group: [AttachmentKind: AutoDownloadRule]

  public init(direct: [AttachmentKind: AutoDownloadRule], group: [AttachmentKind: AutoDownloadRule])
  {
    self.direct = direct
    self.group = group
  }

  /// The rule for `kind` in a conversation of `type`: its default when the settings name none, and
  /// `never` in a whistle thread, and `always` in the note to self, whose attachments reach only the
  /// account's own devices.
  public func rule(type: ConversationType, kind: AttachmentKind) -> AutoDownloadRule {
    switch type {
    case .direct: direct[kind] ?? Self.defaultDirect(kind)
    case .group: group[kind] ?? Self.defaultGroup(kind)
    case .noteToSelf: .always
    case .whistle: .never
    }
  }

  private static func defaultDirect(_ kind: AttachmentKind) -> AutoDownloadRule {
    switch kind {
    case .voice, .image: .always
    case .video, .file: .never
    }
  }

  private static func defaultGroup(_ kind: AttachmentKind) -> AutoDownloadRule {
    switch kind {
    case .voice: .always
    case .image: .unmeteredOnly
    case .video, .file: .never
    }
  }

  /// The defaults of the attachments protocol.
  public static let defaults = AutoDownloadSettings(
    direct: Dictionary(
      uniqueKeysWithValues: AttachmentKind.allCases.map { ($0, defaultDirect($0)) }),
    group: Dictionary(uniqueKeysWithValues: AttachmentKind.allCases.map { ($0, defaultGroup($0)) })
  )

  /// The largest direct image that downloads on its own, 10 MiB of `padded_size`.
  public static let directImageMaxBytes: Int64 = 10 * 1_024 * 1_024
}

/// What storing a received descriptor came to (`docs/protocols/attachments.md`, "Descriptor:
/// `navia-media/1.0/attachment`"). The raw value is the Kotlin name.
public enum DescriptorStoreResult: String, Sendable, Hashable, CaseIterable {
  /// The message, its items and their previews are stored.
  case stored = "STORED"

  /// The body failed the attachments protocol: nothing was stored. The frame is dropped like every
  /// invalid frame, ACKed and with no receipt.
  case invalid = "INVALID"

  /// A message with this id is already stored: nothing was written.
  case duplicate = "DUPLICATE"

  /// This device deleted or let expire a message with this id from this sender, and its tombstone
  /// still gates: nothing was written, and the frame gets no receipt and starts no download.
  case tombstoned = "TOMBSTONED"
}

/// What an outbox replay of a `failed` message needs (`docs/protocols/attachments.md`,
/// "Lifetimes"). The raw value is the Kotlin name.
public enum OutboxReplay: String, Sendable, Hashable, CaseIterable {
  /// A text, or an attachment message whose items are all uploaded within their replay window: its
  /// descriptor goes with the outbox, the way a text does, and no transfer job is needed.
  case send = "SEND"

  /// An item still has to be prepared or uploaded: a transfer job takes it, and such a job can be
  /// scheduled only while the app is visible.
  case transfer = "TRANSFER"

  /// An uploaded blob is past `uploaded_at + R − 1 day` by the local clock: the message stays
  /// `failed`, its items `TransferState.expiredBeforeSending`, and only the user's Resend sends it
  /// again, as a new message.
  case expired = "EXPIRED"
}

/// One item the user picked to send, as the composer hands it over
/// (`docs/protocols/attachments.md`, "On the device" step 1).
///
/// Nothing about the item has been read yet: its name, type and size are read from the source when
/// the rows are written, and its bytes when it is prepared.
///
/// Its description leaves the source URI out, so an item never leaks its source into a log.
public struct OutgoingAttachment: Sendable, Hashable, CustomStringConvertible,
  CustomDebugStringConvertible
{
  /// The source the picker or the camera handed over, as a URI string. It is kept in the item's
  /// row until the item is encrypted.
  public var sourceUri: String
  /// What the item is sent as.
  public var kind: AttachmentKind
  /// A photo or video from the photo picker or the camera that goes as a `file` instead of being
  /// re-encoded: the user's "send as file", or an animated picture. A whistle thread refuses
  /// it; a document picked as a document is not one.
  public var sentAsFile: Bool
  /// In a whistle thread, the user chose to send a file under its picked name rather than
  /// `document.<ext>`. Direct and group conversations always keep it.
  public var keepOriginalName: Bool

  public init(
    sourceUri: String,
    kind: AttachmentKind,
    sentAsFile: Bool = false,
    keepOriginalName: Bool = false
  ) {
    self.sourceUri = sourceUri
    self.kind = kind
    self.sentAsFile = sentAsFile
    self.keepOriginalName = keepOriginalName
  }

  public var description: String {
    "OutgoingAttachment(kind=\(kind.rawValue), sentAsFile=\(sentAsFile), "
      + "keepOriginalName=\(keepOriginalName))"
  }

  public var debugDescription: String { description }
}

/// Which names the items of an outgoing message carry in its descriptor
/// (`docs/protocols/attachments.md`, "Descriptor: `navia-media/1.0/attachment`", the attachments
/// protocol). The raw value is the Kotlin name.
public enum OutgoingNames: String, Sendable, Hashable, CaseIterable {
  /// Direct and group conversations: a file carries its picked name, sanitised.
  case picked = "PICKED"

  /// Whistle threads: a file carries `document.<ext>`, the extension from its sniffed type, unless
  /// the user kept its picked name (`OutgoingAttachment.keepOriginalName`). The picked name of any
  /// other item is never stored.
  case generic = "GENERIC"
}

/// What a picked source is, read from its own bytes before any item exists for it
/// (`docs/protocols/attachments.md`, "On the device": an animated image over the cap, and "send as
/// file", go as `file`, and the attach sheet decides that before the row is created). The raw
/// value is the Kotlin name.
public enum PickedSourceKind: String, Sendable, Hashable, CaseIterable {
  /// A still JPEG, PNG, GIF, WebP, HEIF or AVIF: it is re-encoded and sent as an `image`.
  case stillImage = "STILL_IMAGE"

  /// An animated GIF, WebP or PNG: sent as an animated `image` when it is within the cap, else as
  /// a `file`, as picked.
  case animatedImage = "ANIMATED_IMAGE"

  /// A video: an MP4 or QuickTime file by its bytes, or one the provider types `video/…`. A photo
  /// picker pick of this kind is a `video` item, which the preparer transcodes; a document is
  /// a `file` whatever its bytes say.
  case video = "VIDEO"

  /// Not a still-image or a video format, or a source that could not be read. A photo picker pick
  /// of this kind still goes as an `image`, so the preparer re-encodes it or refuses it ("Couldn't
  /// prepare this item"): what the bytes are is never a reason to send them as picked. A document
  /// is a `file` whatever its bytes say.
  case other = "OTHER"
}

/// A picked source as the attach sheet sees it: its `kind`, its `size` in bytes when the provider
/// says, so an item that could never be sent is refused before its row exists, and the provider's
/// `displayName` for it, which only the composer's chip shows.
///
/// Its description leaves the name out, so a source never leaks it into a log.
public struct PickedSource: Sendable, Hashable, CustomStringConvertible,
  CustomDebugStringConvertible
{
  public var kind: PickedSourceKind
  public var size: Int64?
  public var displayName: String?

  public init(kind: PickedSourceKind, size: Int64?, displayName: String? = nil) {
    self.kind = kind
    self.size = size
    self.displayName = displayName
  }

  public var description: String {
    "PickedSource(kind=\(kind.rawValue), size=\(size.map(String.init) ?? "null"))"
  }

  public var debugDescription: String { description }
}

/// Where the in-app camera records one video (`docs/protocols/attachments.md`, "On the device").
///
/// Its description is its type name only, so a target never leaks a path into a log.
public struct CameraVideoTarget: Sendable, CustomStringConvertible, CustomDebugStringConvertible {
  /// What the recording is addressed by from then on: the composer's item, the item's row and the
  /// preparer all name it so.
  public let sourceUri: String
  /// The file under the app's `tmp/` the camera writes, for the camera only.
  public let filePath: String

  public init(sourceUri: String, filePath: String) {
    self.sourceUri = sourceUri
    self.filePath = filePath
  }

  public var description: String { "CameraVideoTarget" }

  public var debugDescription: String { description }
}

/// A warning the source app shows before an attachment goes into a whistle thread
/// (`docs/protocols/attachments.md`). Re-encoding removes a photo's metadata and a voice note's
/// clock, not what the picture, the voice or a document's content still give away. The raw value is
/// the Kotlin name.
public enum WhistleAttachmentWarning: String, Sendable, Hashable, CaseIterable {
  /// Before the first photo in a thread: a photo can identify the phone and where it was taken, a
  /// screenshot the screen size.
  case photo = "PHOTO"

  /// On the sheet before each document: what survives inside the file.
  case document = "DOCUMENT"

  /// With every voice note: a voice can identify its speaker.
  case voice = "VOICE"

  /// The warning before an item of `kind` goes into a whistle thread, where the source
  /// `hasSentImage` there already or not; nil when there is none to show.
  public static func of(_ kind: AttachmentKind, hasSentImage: Bool) -> WhistleAttachmentWarning? {
    switch kind {
    case .image: hasSentImage ? nil : .photo
    case .file: .document
    case .voice: .voice
    // Whistles do not offer video
    case .video: nil
    }
  }
}
