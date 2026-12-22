import NyxDomain
import NyxProtocol

/// Where a pending attachment came from: it decides the chip's label, and whether a camera frame is
/// kept in memory or a camera recording on disk for it.
public enum AttachmentOrigin: String, Sendable, Hashable, CaseIterable {
  /// The in-app camera: a photo, kept in memory, or a video (`AttachmentKind.video`), recorded raw
  /// into `tmp/`; either until it is sent or removed.
  case camera = "CAMERA"
  /// A pick from the photo picker.
  case photoPicker = "PHOTO_PICKER"
  /// A photo the editor wrote from a pick: a frame kept in memory, like the camera's, with no
  /// original behind it.
  case edited = "EDITED"
  /// A pick from the document picker.
  case document = "DOCUMENT"
}

/// One item the composer holds to send, before any row exists for it
/// (`docs/protocols/attachments.md`, "On the device" step 1): nyx-android's `PendingAttachment`.
/// The attach sheet decided its `kind` when it was picked , and "Send as file" on its chip may
/// still turn a picked photo into a file when the message leaves (`sendAsFile`).
///
/// The chip that draws it is S12.7's; the view model holds the selection here.
public struct PendingAttachment: Sendable, Hashable, CustomStringConvertible,
  CustomDebugStringConvertible
{
  /// The picker's URI, or the kept camera frame's or recording's, as text.
  public var sourceUri: String
  public var kind: AttachmentKind
  public var origin: AttachmentOrigin
  /// The provider's name for a pick, shown on its chip; nil for what the camera made, and for a
  /// provider that names nothing.
  public var displayName: String?
  /// The item's length in bytes, when known.
  public var size: Int64?
  /// The user's "send as file" for this photo: it leaves as a file, as picked, instead of
  /// being re-encoded. Only a photo picker photo offers it (`offersSendAsFile`).
  public var sendAsFile: Bool
  /// In a whistle thread, the user kept this document's picked name on its warning sheet rather
  /// than `document.<ext>`. Only a file carries it out.
  public var keepOriginalName: Bool
  /// An animated GIF, WebP or PNG that leaves as an animated `image`, whose bytes are sanitized
  /// rather than re-encoded; the media editor would flatten it, so it is not editable.
  public var animated: Bool

  public init(
    sourceUri: String,
    kind: AttachmentKind,
    origin: AttachmentOrigin,
    displayName: String? = nil,
    size: Int64? = nil,
    sendAsFile: Bool = false,
    keepOriginalName: Bool = false,
    animated: Bool = false
  ) {
    self.sourceUri = sourceUri
    self.kind = kind
    self.origin = origin
    self.displayName = displayName
    self.size = size
    self.sendAsFile = sendAsFile
    self.keepOriginalName = keepOriginalName
    self.animated = animated
  }

  /// Whether a frame of this item is kept in memory (or, for a recording, a file of the camera's
  /// own), rather than a copy staged for a pick.
  public var isKeptByApp: Bool { origin == .camera || origin == .edited }

  /// Whether the chip offers "send as file": a still photo from the photo picker. A camera frame is
  /// already the metadata-free picture the camera produced, with no original to keep, and an
  /// animated picture or a document is a file already.
  public var offersSendAsFile: Bool {
    origin == .photoPicker && kind == .image
  }

  /// The item as the send use case takes it. A photo the user sends as a file, and an animated
  /// picture the sheet made a file of, carry `OutgoingAttachment.sentAsFile`, which a whistle
  /// thread refuses; a document is a file without it, and carries the name choice of its
  /// whistle warning sheet (`keepOriginalName`).
  public func toOutgoing() -> OutgoingAttachment {
    let asFile = sendAsFile || (kind == .file && origin == .photoPicker)
    return OutgoingAttachment(
      sourceUri: sourceUri,
      kind: asFile ? .file : kind,
      sentAsFile: asFile,
      keepOriginalName: keepOriginalName && kind == .file && !asFile
    )
  }

  /// The URI and the name stay out, so an item never leaks its source into a log.
  public var description: String {
    "PendingAttachment(kind=\(kind.rawValue), origin=\(origin.rawValue), "
      + "size=\(size.map(String.init) ?? "null"), sendAsFile=\(sendAsFile), "
      + "keepOriginalName=\(keepOriginalName), animated=\(animated))"
  }

  public var debugDescription: String { description }
}

/// The recorded voice note the composer holds to send (`docs/protocols/attachments.md`, "On the
/// device"), as its chip shows it: nyx-android's `PendingVoiceNote`. The draft itself, with its
/// key, stays in the view model; this carries only what the chip shows and the player needs to name
/// it.
public struct PendingVoiceNote: Sendable, Hashable {
  /// How long the note is, 1 s to 30 min.
  public var durationMs: Int64
  /// What the player opens the draft by, and what `PlaybackUi.attachmentId` reads while it plays.
  public var id: String
  /// The levels the recording made, 0 to 255, fitted to the bars the strip draws; nil for none.
  public var waveform: [Int]?

  public init(durationMs: Int64, id: String = "", waveform: [Int]? = nil) {
    self.durationMs = durationMs
    self.id = id
    self.waveform = waveform
  }
}
