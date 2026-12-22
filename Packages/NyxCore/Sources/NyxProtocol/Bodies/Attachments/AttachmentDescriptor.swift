import Foundation

/// The body of a `navia-media/1.0/attachment` message (`docs/protocols/attachments.md`,
/// "Descriptor: `navia-media/1.0/attachment`"), validated: a caption and one to ten items. `v` is
/// always 1 here; a later version is a different shape.
///
/// It carries the blob ids, keys and digests, which stay out of the domain model and the UI state
///. Its description and mirror leave them out, and the caption with them.
public struct AttachmentDescriptor: Sendable, Equatable {
  /// The caption, or nil when there is none.
  public var text: String?
  public var items: [AttachmentDescriptorItem]
  /// The message's `timer`: its own lifetime and the sender's view of the chat's setting, read as a
  /// chat message's is (`ChatTimerCodec.ofMessage`). Nil when absent or unreadable, and always nil
  /// in a whistle thread, where a timer is device-local.
  public var timer: ChatTimer?
  /// Whether the message is view-once: exactly one image or video, no caption, no thumbnail kept.
  /// Never true for a whistle thread.
  public var viewOnce: Bool

  public init(
    text: String?, items: [AttachmentDescriptorItem], timer: ChatTimer? = nil,
    viewOnce: Bool = false
  ) {
    self.text = text
    self.items = items
    self.timer = timer
    self.viewOnce = viewOnce
  }
}

extension AttachmentDescriptor: CustomStringConvertible, CustomReflectable {
  public var description: String {
    "AttachmentDescriptor(caption=\(text != nil), viewOnce=\(viewOnce), items=\(items))"
  }

  public var customMirror: Mirror {
    Mirror(
      self, children: ["caption": text != nil, "viewOnce": viewOnce, "items": items],
      displayStyle: .struct)
  }
}

/// One item of a descriptor. Members that do not apply to `kind` are nil: `width` and `height`
/// for images and video, `durationMs` for voice and video, `thumbnail` for images and video,
/// `waveform` for voice, `filename` for files.
///
/// Its description and mirror leave out the blob id, the key, the digest and the filename, so an
/// item can never leak them into a log.
public struct AttachmentDescriptorItem: Sendable, Equatable {
  public var kind: AttachmentKind
  /// The claimed type; receivers sniff the decrypted bytes before trusting it.
  public var mediaType: String
  /// The mediator-minted blob id: base64url of 16 bytes, 22 characters (`BlobId`).
  public var blobId: String
  /// `K`, the 32-byte `nyx-blob-1` key.
  public var key: Data
  /// SHA-256 of the whole uploaded object.
  public var digest: Data
  /// The true plaintext length.
  public var size: Int64
  public var paddedSize: Int64
  public var width: Int?
  public var height: Int?
  public var durationMs: Int64?
  /// A baseline JPEG of at most 2 048 bytes and 128 px, shown blurred as a placeholder.
  public var thumbnail: Data?
  /// 1 to 100 amplitude bytes.
  public var waveform: Data?
  /// Sanitised per the attachments protocol (`FilenameSanitizer`). A display string only, never a
  /// path.
  public var filename: String?

  public init(
    kind: AttachmentKind,
    mediaType: String,
    blobId: String,
    key: Data,
    digest: Data,
    size: Int64,
    paddedSize: Int64,
    width: Int? = nil,
    height: Int? = nil,
    durationMs: Int64? = nil,
    thumbnail: Data? = nil,
    waveform: Data? = nil,
    filename: String? = nil
  ) {
    self.kind = kind
    self.mediaType = mediaType
    self.blobId = blobId
    self.key = key
    self.digest = digest
    self.size = size
    self.paddedSize = paddedSize
    self.width = width
    self.height = height
    self.durationMs = durationMs
    self.thumbnail = thumbnail
    self.waveform = waveform
    self.filename = filename
  }

  /// The exact object length: `72 + padded_size + 16 · max(1, ⌈padded_size / 65 536⌉)`
  /// (`NyxBlob.ciphertextSize`).
  public var ciphertextSize: Int64 {
    let chunkSize: Int64 = 65_536
    let chunks = max(1, (paddedSize + chunkSize - 1) / chunkSize)
    return 72 + paddedSize + 16 * chunks
  }
}

extension AttachmentDescriptorItem: CustomStringConvertible, CustomReflectable {
  public var description: String {
    "AttachmentDescriptorItem(kind=\(kind), mediaType=\(mediaType), size=\(size), "
      + "paddedSize=\(paddedSize))"
  }

  public var customMirror: Mirror {
    Mirror(
      self,
      children: ["kind": kind, "mediaType": mediaType, "size": size, "paddedSize": paddedSize],
      displayStyle: .struct
    )
  }
}
