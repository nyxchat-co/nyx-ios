import Foundation
import NyxFoundation

/// How long a caption may be, by conversation kind (`docs/protocols/attachments.md`, "Descriptor:
/// `navia-media/1.0/attachment`", `text`).
public enum CaptionLimit: Sendable {
  /// Direct and group conversations: `AppConstants.Validation.maxMessageLength`.
  case chat
  /// Whistle threads (`docs/protocols/whistles.md`, "Messages, receipts and the ratchet"):
  /// nyx-android's `MessageText.MAX_WHISTLE_TEXT_LENGTH`.
  case whistle

  public var maxLength: Int {
    switch self {
    case .chat: AppConstants.Validation.maxMessageLength
    case .whistle: 16_000
    }
  }
}

/// The rule of the attachments protocol a descriptor broke. It names a member, never its value.
public enum DescriptorRejection: Sendable, Equatable {
  case bodyTooLarge
  case version
  case text
  /// `items` is missing, not an array, or holds no item or more than ten.
  case items
  /// An entry of `items` is not an object.
  case item
  case kind
  case mediaType
  case blob
  case alg
  case key
  case digest
  case size
  case paddedSize
  case dimensions
  case duration
  case thumbnail
  case waveform
  case filename
  /// `view_once` is not a boolean, or is true for a shape a view-once message may not have.
  case viewOnce
}

/// What `AttachmentDescriptorCodec.parse` made of a body.
public enum DescriptorParseResult: Sendable, Equatable {
  case valid(AttachmentDescriptor)
  /// The message is dropped whole: ACKed, no row, no receipt.
  /// `itemIndex` names the item that failed, for an item rule.
  case invalid(DescriptorRejection, itemIndex: Int? = nil)
}

/// What `AttachmentDescriptorCodec.build` made of the items.
public enum DescriptorBuildResult: Sendable, Equatable {
  case built(JSONObject)
  /// Over 24 576 bytes even with every thumbnail dropped, which only a long caption can cause.
  case tooLarge
}

/// Why `AttachmentDescriptorCodec.build` would not build a body: each is a bug in the caller,
/// because the composer and the preparation step enforce them first. nyx-android throws an
/// `IllegalArgumentException` for each.
public enum DescriptorBuildError: Error, Sendable, Equatable {
  /// Not 1 to 10 items.
  case itemCount
  /// The caption is longer than its limit in UTF-16 units.
  case captionTooLong
  /// Item `index` breaks the member table, by `reason`.
  case item(index: Int, reason: DescriptorRejection)
  /// A view-once descriptor with a caption, more than one item, or an item that is neither an
  /// image nor a video.
  case viewOnce
}

/// Builds, parses and validates the body of `navia-media/1.0/attachment`
/// (`docs/protocols/attachments.md`, "Descriptor: `navia-media/1.0/attachment`").
///
/// `parse` is the receiver's steps 2 and 3: the body, by the size it had on the wire, then every
/// item, against the member table, where one failing item drops the whole message. `isRefused` is
/// step 4. `build` is the sender's side: it holds outgoing items to the same table, so this app
/// never sends what a receiver would drop, and keeps the body to the sender limit
/// (`CompactJsonSize`).
///
/// Readings this code takes where the attachments protocol leaves room, as nyx-android takes them:
/// - A member that is JSON `null` is read as absent. An optional member is then simply missing; a
///   required one fails as missing.
/// - Members that mean nothing for an item's kind (a `thumb` on a voice note, a `filename` on an
///   image, `width` on a file) are ignored without being checked, like unknown members, and are
///   never stored.
/// - Integers must be JSON integers: `1.0`, `1e3`, strings and booleans fail, and so does an
///   integer beyond an `Int64`.
/// - The 127-character limit of a `file` media type covers the whole `type/subtype` string, and its
///   characters are RFC 6838's restricted-name characters in lowercase.
/// - `blob`, `key`, `digest`, `thumb` and `waveform` must be canonical base64url (`Base64Url`).
/// - A thumbnail's "baseline JPEG ... at most 128 px" is checked by reading its frame header
///   (`JpegFrame`); no pixel is decoded here.
/// - On receipt the caption counts Unicode scalar values, as the gateway does; `build` counts
///   UTF-16 units, which is stricter, as the composers do.
/// - An empty caption is read as no caption.
/// - `view_once` is a boolean; `false` is a normal message. `true` needs exactly one image or video
///   item and no caption, and is dropped whole in a whistle thread or for any other shape. A
///   thumbnail on a view-once item is discarded unread, so no preview of it is ever stored.
/// - `timer` is read as a chat message's is (`ChatTimerCodec.ofMessage`): it never fails the
///   descriptor, and is ignored in a whistle thread.
public enum AttachmentDescriptorCodec {
  /// What receivers accept.
  public static let receiverMaxBodyBytes = 65_536
  /// What senders produce.
  public static let senderMaxBodyBytes = 24_576
  public static let maxItems = 10
  /// Every organisation image to a source has exactly this padded size.
  public static let organisationImagePaddedSize: Int64 = 2_097_152
  public static let maxDimension: Int64 = 16_384
  public static let maxVoiceDurationMs: Int64 = 1_800_000
  public static let maxVideoDurationMs: Int64 = 10_800_000
  public static let maxThumbnailBytes = 2_048
  public static let maxThumbnailSide = 128
  public static let maxWaveformBytes = 100
  public static let maxFileMediaTypeLength = 127

  /// `nyx-blob-1`, the only `alg`.
  public static let blobAlgorithm = "nyx-blob-1"
  /// The `nyx-blob-1` key size: `NyxBlob.KEY_SIZE`.
  public static let keySize = 32
  /// The SHA-256 digest size: `NyxBlob.DIGEST_SIZE`.
  public static let digestSize = 32
  /// The largest padded plaintext: `NyxBlob.MAX_PADDED_SIZE`.
  public static let maxPaddedSize: Int64 = 104_857_600

  private static let version: Int64 = 1
  /// 2 048 bytes in unpadded base64url.
  private static let maxThumbnailCharacters = (maxThumbnailBytes * 4 + 2) / 3

  private static let mediaTypeJPEG = "image/jpeg"
  private static let mediaTypePNG = "image/png"
  private static let mediaTypeVideo = "video/mp4"
  private static let mediaTypeVoice = "audio/mp4"

  /// the attachments protocol receiver steps 2 and 3. Never fails otherwise than with `.invalid`.
  ///
  /// `bodyBytes` is the size step 2 holds to 65 536: the UTF-8 length of the body text the Navia
  /// FFI hands over (`DIDCommMessage.body`), which is serde_json's compact form with every number
  /// as the sender wrote it. It has to be taken from that text before anything parses it: no
  /// length measured from `body`, which keeps a long fraction as a `Double`, can stand in. A count
  /// below zero, which no measurement gives, is `.bodyTooLarge` too.
  public static func parse(
    _ body: JSONObject,
    bodyBytes: Int,
    captionLimit: CaptionLimit
  ) -> DescriptorParseResult {
    guard (0...receiverMaxBodyBytes).contains(bodyBytes) else { return .invalid(.bodyTooLarge) }
    guard integer(body, "v") == version else { return .invalid(.version) }

    guard let items = optional(body, "items")?.arrayValue,
      (1...maxItems).contains(items.count)
    else { return .invalid(.items) }

    let text: String?
    switch optional(body, "text") {
    case nil: text = nil
    case .string(let caption)?: text = caption
    default: return .invalid(.text)
    }
    if let text,
      text.unicodeScalars.contains("\u{0}") || text.unicodeScalars.count > captionLimit.maxLength
    {
      return .invalid(.text)
    }

    // A whistle thread's timer is device-local and its messages are never view-once
    let whistle = captionLimit == .whistle
    let viewOnce: Bool
    switch optional(body, "view_once") {
    case nil: viewOnce = false
    case .bool(let flag)?: viewOnce = flag
    default: return .invalid(.viewOnce)
    }
    // Storing a view-once message as a normal photo would break what its sender asked for, so any
    // other shape is dropped whole rather than read as something else
    if viewOnce && (whistle || items.count != 1 || !(text ?? "").isEmpty) {
      return .invalid(.viewOnce)
    }

    var parsed: [AttachmentDescriptorItem] = []
    parsed.reserveCapacity(items.count)
    for (index, item) in items.enumerated() {
      guard let item = item?.objectValue else { return .invalid(.item, itemIndex: index) }
      switch parseItem(item, keepThumbnail: !viewOnce) {
      case .success(let value): parsed.append(value)
      case .failure(let rejected): return .invalid(rejected.reason, itemIndex: index)
      }
    }
    if viewOnce, let only = parsed.first, only.kind != .image, only.kind != .video {
      return .invalid(.viewOnce)
    }

    let timer = whistle ? nil : ChatTimerCodec.ofMessage(optional(body, ChatTimerCodec.fieldTimer))
    return .valid(
      AttachmentDescriptor(
        text: text?.isEmpty == false ? text : nil, items: parsed, timer: timer,
        viewOnce: viewOnce))
  }

  /// the attachments protocol receiver step 4: whether `item` is stored as `REFUSED` rather than
  /// downloaded. That is any kind outside this receiver's own `receivable` list, and, for an
  /// organisation's item to a source, anything but an image of exactly the 2 097 152-byte size
  /// class.
  public static func isRefused(
    _ item: AttachmentDescriptorItem,
    receivable: Set<AttachmentKind>,
    fromOrganisationToSource: Bool
  ) -> Bool {
    !receivable.contains(item.kind)
      || (fromOrganisationToSource
        && (item.kind != .image || item.paddedSize != organisationImagePaddedSize))
  }

  /// The body for `items` and the caption `text`, within the sender limit of 24 576 bytes.
  ///
  /// U+0000 is removed from the caption first, the way every outgoing text loses it, and each
  /// `filename` is sanitised. When the body is over the limit, thumbnails are dropped
  /// last item first until it fits; `includeThumbnails` false leaves them all out, which
  /// senders do in groups of more than 32 members.
  ///
  /// `timer` is the chat's disappearing-messages setting, written as a message's is (`timer`);
  /// `viewOnce` marks the one image or video as view-once (`view_once`), which has no caption and
  /// no thumbnail: a caption or a preview of it would outlive the one look.
  ///
  /// - Throws: `DescriptorBuildError` if there are not 1 to 10 items, the caption is longer than
  ///   `captionLimit` in UTF-16 units, an item breaks the member table, or a view-once descriptor
  ///   has a caption, more than one item, or an item that is neither an image nor a video.
  public static func build(
    text: String?,
    items: [AttachmentDescriptorItem],
    captionLimit: CaptionLimit,
    includeThumbnails: Bool = true,
    timer: ChatTimer? = nil,
    viewOnce: Bool = false
  ) throws(DescriptorBuildError) -> DescriptorBuildResult {
    guard (1...maxItems).contains(items.count) else { throw .itemCount }
    let caption = text.map(AndroidText.withoutNul).flatMap { $0.isEmpty ? nil : $0 }
    if let caption, caption.utf16.count > captionLimit.maxLength { throw .captionTooLong }
    if viewOnce
      && (caption != nil || items.count != 1
        || (items[0].kind != .image && items[0].kind != .video))
    {
      throw .viewOnce
    }

    var itemBodies = items.map { itemBody($0, includeThumbnail: includeThumbnails && !viewOnce) }
    for (index, itemBody) in itemBodies.enumerated() {
      if case .failure(let rejected) = parseItem(itemBody) {
        throw .item(index: index, reason: rejected.reason)
      }
    }

    func body() -> JSONObject {
      var body = JSONObject(["v": .integer(version)])
      body["text"] = caption.map(JSONValue.string)
      body["items"] = .array(JSONArray(itemBodies.map(JSONValue.object)))
      if let timer { body[ChatTimerCodec.fieldTimer] = .object(ChatTimerCodec.toJSON(timer)) }
      if viewOnce { body["view_once"] = .bool(true) }
      return body
    }
    for index in itemBodies.indices.reversed() {
      let candidate = body()
      if fitsSenderLimit(candidate) { return .built(candidate) }
      itemBodies[index]["thumb"] = nil
    }
    let last = body()
    return fitsSenderLimit(last) ? .built(last) : .tooLarge
  }

  /// Whether a `file` item may claim `mediaType`: RFC 6838 restricted names,
  /// lowercase, no parameters, at most 127 characters in all.
  public static func isFileMediaType(_ mediaType: String) -> Bool {
    let bytes = Array(mediaType.utf8)
    guard bytes.count <= maxFileMediaTypeLength, let slash = bytes.firstIndex(of: UInt8(ascii: "/"))
    else { return false }
    return isRestrictedName(bytes[..<slash]) && isRestrictedName(bytes[(slash + 1)...])
  }

  /// `[a-z0-9][a-z0-9!#$&^_.+-]*`.
  private static func isRestrictedName(_ name: ArraySlice<UInt8>) -> Bool {
    guard let first = name.first, isLowerAlphanumeric(first) else { return false }
    return name.dropFirst().allSatisfy { byte in
      isLowerAlphanumeric(byte) || "!#$&^_.+-".utf8.contains(byte)
    }
  }

  private static func isLowerAlphanumeric(_ byte: UInt8) -> Bool {
    (UInt8(ascii: "a")...UInt8(ascii: "z")).contains(byte)
      || (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte)
  }

  /// Exact here: `itemBody` writes only strings and integers.
  private static func fitsSenderLimit(_ body: JSONObject) -> Bool {
    CompactJsonSize.of(body, limit: senderMaxBodyBytes) <= senderMaxBodyBytes
  }

  private static func itemBody(_ item: AttachmentDescriptorItem, includeThumbnail: Bool)
    -> JSONObject
  {
    var body = JSONObject([
      "kind": .string(item.kind.wireName), "media_type": .string(item.mediaType),
    ])
    if item.kind == .file, let filename = item.filename {
      body["filename"] = .string(FilenameSanitizer.sanitize(filename))
    }
    body["blob"] = .string(item.blobId)
    body["alg"] = .string(blobAlgorithm)
    body["key"] = .string(Base64Url.encode(item.key))
    body["digest"] = .string(Base64Url.encode(item.digest))
    body["size"] = .integer(item.size)
    body["padded_size"] = .integer(item.paddedSize)
    if item.kind.hasFrame {
      body["width"] = item.width.map { .integer(Int64($0)) }
      body["height"] = item.height.map { .integer(Int64($0)) }
      if includeThumbnail { body["thumb"] = item.thumbnail.map { .string(Base64Url.encode($0)) } }
    }
    if item.kind == .voice || item.kind == .video {
      body["duration_ms"] = item.durationMs.map(JSONValue.integer)
    }
    if item.kind == .voice {
      body["waveform"] = item.waveform.map { .string(Base64Url.encode($0)) }
    }
    return body
  }

  /// A failed item rule, carried out of `parseItem`.
  private struct Rejected: Error {
    let reason: DescriptorRejection
  }

  /// One item against the member table of the attachments protocol, in table order. A thumbnail is
  /// read only when `keepThumbnail`: a view-once item's is discarded unread.
  private static func parseItem(_ item: JSONObject, keepThumbnail: Bool = true) -> Result<
    AttachmentDescriptorItem, Rejected
  > {
    Result { () throws(Rejected) in try readItem(item, keepThumbnail: keepThumbnail) }
  }

  private static func readItem(_ item: JSONObject, keepThumbnail: Bool) throws(Rejected)
    -> AttachmentDescriptorItem
  {
    guard let kind = optional(item, "kind")?.stringValue.flatMap(AttachmentKind.init(wireName:))
    else { throw Rejected(reason: .kind) }

    guard let mediaType = optional(item, "media_type")?.stringValue,
      isAllowedMediaType(kind, mediaType)
    else { throw Rejected(reason: .mediaType) }

    guard let blobId = optional(item, "blob")?.stringValue, BlobId.isValid(blobId) else {
      throw Rejected(reason: .blob)
    }

    guard optional(item, "alg") == .string(blobAlgorithm) else { throw Rejected(reason: .alg) }

    guard let key = bytes(item, "key", length: keySize) else { throw Rejected(reason: .key) }
    guard let digest = bytes(item, "digest", length: digestSize) else {
      throw Rejected(reason: .digest)
    }

    guard let size = integer(item, "size"), size >= 0 else { throw Rejected(reason: .size) }
    guard let paddedSize = integer(item, "padded_size"), (0...maxPaddedSize).contains(paddedSize)
    else { throw Rejected(reason: .paddedSize) }
    if size > paddedSize { throw Rejected(reason: .size) }

    let width = kind.hasFrame ? try dimension(item, "width") : nil
    let height = kind.hasFrame ? try dimension(item, "height") : nil
    let durationMs: Int64?
    switch kind {
    case .voice: durationMs = try duration(item, max: maxVoiceDurationMs)
    case .video: durationMs = try duration(item, max: maxVideoDurationMs)
    case .image, .file: durationMs = nil
    }

    let thumbnail =
      kind.hasFrame && keepThumbnail ? try optional(item, "thumb").map(thumbnail) : nil
    let waveform = kind == .voice ? try optional(item, "waveform").map(waveform) : nil
    var filename: String?
    if kind == .file, let value = optional(item, "filename") {
      guard let name = value.stringValue else { throw Rejected(reason: .filename) }
      filename = FilenameSanitizer.sanitize(name)
    }

    return AttachmentDescriptorItem(
      kind: kind,
      mediaType: mediaType,
      blobId: blobId,
      key: key,
      digest: digest,
      size: size,
      paddedSize: paddedSize,
      width: width,
      height: height,
      durationMs: durationMs,
      thumbnail: thumbnail,
      waveform: waveform,
      filename: filename
    )
  }

  private static func isAllowedMediaType(_ kind: AttachmentKind, _ mediaType: String) -> Bool {
    switch kind {
    case .image:
      mediaType == mediaTypeJPEG || mediaType == mediaTypePNG
        || AnimatedImageTypes.isAnimated(mediaType)
    case .video: mediaType == mediaTypeVideo
    case .voice: mediaType == mediaTypeVoice
    case .file: isFileMediaType(mediaType)
    }
  }

  /// A baseline JPEG of at most 2 048 bytes, starting `FF D8 FF`, whose frame header says at most
  /// 128 px on either side.
  private static func thumbnail(_ value: JSONValue) throws(Rejected) -> Data {
    guard let text = value.stringValue, text.utf16.count <= maxThumbnailCharacters,
      let bytes = Base64Url.decode(text), bytes.count <= maxThumbnailBytes,
      let frame = JpegFrame.read(Array(bytes)), frame.isBaseline,
      (1...maxThumbnailSide).contains(frame.width), (1...maxThumbnailSide).contains(frame.height)
    else { throw Rejected(reason: .thumbnail) }
    return bytes
  }

  private static func waveform(_ value: JSONValue) throws(Rejected) -> Data {
    guard let text = value.stringValue, let bytes = Base64Url.decode(text),
      (1...maxWaveformBytes).contains(bytes.count)
    else { throw Rejected(reason: .waveform) }
    return bytes
  }

  private static func dimension(_ object: JSONObject, _ name: String) throws(Rejected) -> Int {
    guard let value = integer(object, name), (1...maxDimension).contains(value) else {
      throw Rejected(reason: .dimensions)
    }
    return Int(value)
  }

  private static func duration(_ object: JSONObject, max: Int64) throws(Rejected) -> Int64 {
    guard let value = integer(object, "duration_ms"), (1...max).contains(value) else {
      throw Rejected(reason: .duration)
    }
    return value
  }

  private static func bytes(_ object: JSONObject, _ name: String, length: Int) -> Data? {
    optional(object, name)?.stringValue.flatMap { Base64Url.decode($0, length: length) }
  }

  /// The member `name`, with JSON `null` read as absent.
  private static func optional(_ object: JSONObject, _ name: String) -> JSONValue? {
    object[name]?.nonNull
  }

  /// The member `name` when it is a JSON integer that fits an `Int64`.
  private static func integer(_ object: JSONObject, _ name: String) -> Int64? {
    object[name]?.integerValue
  }
}

extension AttachmentKind {
  fileprivate var hasFrame: Bool { self == .image || self == .video }
}
