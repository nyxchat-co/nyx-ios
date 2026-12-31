import Foundation
import NyxBlobCrypto
import NyxDomain
import NyxPersistence
import NyxProtocol

/// What `NyxAttachmentFetcher` hands on for an `AttachmentImageRef`: the bytes to decode, the kind
/// they are decoded as and the format they sniffed as. The port of nyx-android's `SourceResult`
/// with its `AttachmentImageMetadata`.
struct FetchedImage: Sendable {
  let kind: DecodeKind
  /// The bytes, opened afresh on each call from the first one.
  let source: ImageSource

  var format: ImageFormat { source.format }
  var mediaType: String { source.format.mediaType }
}

/// The fetch of `AttachmentImageLoader` (`docs/protocols/attachments.md`, "On the device"): it
/// hands the hardened decoder an image's bytes, and never a byte that is not a JPEG or a PNG.
///
/// - **An item** is read from its file, whose whole object is on this device: a received image
///   once `AVAILABLE`, or one this device encrypted and sent. The file is decrypted through
///   `BlobCipher`'s chunk reader into a `BlobPlaintextSource`, each chunk authenticated as it is
///   read, ending at the item's `size`. Nothing is decrypted into a file.
/// - **A preview** is the thumbnail stored with the descriptor, read from the database.
/// - **The sniff.** The first bytes are sniffed before the bytes are handed on: an item only as the
///   JPEG or PNG it claims to be, of the `image` kind; a preview as a JPEG or a PNG. Anything else
///   fails with `AttachmentViewError.Reason.typeMismatch`, before any decoder sees it.
///
/// The head of an item is read through a source of its own, closed once it is sniffed; the
/// result's source opens the file again for the decoder, which reads it from its first chunk.
///
/// Every read goes through `AttachmentViewStore`, which checks the session first, and an item's
/// source checks it again before each chunk it decrypts, so a request that outlives the app lock,
/// queued behind other decodes, decrypts nothing past it.
struct NyxAttachmentFetcher: Sendable {
  let store: AttachmentViewStore
  let cipher: BlobCipher

  /// The bytes `ref` names, sniffed.
  ///
  /// - Throws: `AttachmentViewError`; what the store throws.
  func fetch(_ ref: AttachmentImageRef) async throws -> FetchedImage {
    switch ref.part {
    case .item: try await item(ref.attachmentId)
    case .preview: try await preview(ref.attachmentId)
    case .linkPreview: try await linkPreview(ref.attachmentId)
    case .avatar: try picture(try await store.avatar(ref.avatarConversationId))
    case .localAvatar: try await contactPicture(ref)
    // An animation is not a still for the hardened decoder: `animation(_:)` reads it
    case .animated, .firstFrame: throw AttachmentViewError(.typeMismatch)
    }
  }

  /// An animated item, read whole (at most `AnimatedImageTypes.maxBytes`) and rewritten by
  /// `AnimatedImageSanitizer` before any decoder sees it: bytes that are not the GIF, WebP or PNG
  /// the item claims, or whose structure breaks off, fail the request. The caller wipes what it
  /// gets.
  ///
  /// - Throws: `AttachmentViewError`; what the store throws.
  func animation(_ attachmentId: String) async throws -> SanitizedAnimation {
    guard let item = try await store.item(attachmentId) else {
      throw AttachmentViewError(.missing)
    }
    if item.kind != AttachmentKind.image.rawValue || !AnimatedImageTypes.isAnimated(item.mediaType)
      || item.size > Int64(AnimatedImageTypes.maxBytes)
    {
      throw AttachmentViewError(.typeMismatch)
    }
    if item.readability != .whole { throw AttachmentViewError(.notAvailable) }

    var bytes = [UInt8](repeating: 0, count: Int(item.size))
    defer { bytes.withUnsafeMutableBytes { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) } }
    let length = try Self.read(
      try BlobPlaintextSource.open(item, store: store, cipher: cipher), into: &bytes)
    bytes.removeLast(bytes.count - length)
    guard
      MediaSniffer.fitsKind(
        .image, claimedMediaType: item.mediaType, sniffed: MediaSniffer.sniff(bytes))
    else { throw AttachmentViewError(.typeMismatch) }
    guard let sanitized = AnimatedImageSanitizer.sanitize(bytes, claimedMediaType: item.mediaType)
    else {
      throw AttachmentViewError(.undecodable)
    }
    return sanitized
  }

  private func item(_ attachmentId: String) async throws -> FetchedImage {
    guard let item = try await store.item(attachmentId) else {
      throw AttachmentViewError(.missing)
    }
    if item.kind != AttachmentKind.image.rawValue { throw AttachmentViewError(.typeMismatch) }
    if item.readability != .whole { throw AttachmentViewError(.notAvailable) }

    let store = store
    let cipher = cipher
    var head = [UInt8](repeating: 0, count: Int(min(item.size, Int64(MediaSniffer.headSize))))
    let length = try Self.read(
      try BlobPlaintextSource.open(item, store: store, cipher: cipher), into: &head)
    let sniffed = MediaSniffer.sniff(head, length: length)
    head.withUnsafeMutableBytes { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) }
    guard let format = ImageFormat.of(sniffed),
      MediaSniffer.fitsKind(.image, claimedMediaType: item.mediaType, sniffed: sniffed)
    else { throw AttachmentViewError(.typeMismatch) }
    return FetchedImage(
      kind: .image,
      source: .sniffed(format) { try BlobPlaintextSource.open(item, store: store, cipher: cipher) })
  }

  private func preview(_ attachmentId: String) async throws -> FetchedImage {
    guard let thumbnail = try await store.thumbnail(attachmentId) else {
      throw AttachmentViewError(.missing)
    }
    guard
      let format = ImageFormat.of(
        MediaSniffer.sniff([UInt8](thumbnail.prefix(MediaSniffer.headSize))))
    else { throw AttachmentViewError(.typeMismatch) }
    return FetchedImage(kind: .thumbnail, source: .sniffed(format) { DataByteSource(thumbnail) })
  }

  /// A link preview's thumbnail, from its message's row: the bytes came from the sender, or from a
  /// page the sender's phone loaded, so only a JPEG is passed on, and the hardened decoder refuses
  /// anything else for this kind again. Nothing here decodes a pixel.
  private func linkPreview(_ messageId: String) async throws -> FetchedImage {
    guard let thumb = try await store.linkPreviewThumb(messageId) else {
      throw AttachmentViewError(.missing)
    }
    guard
      let format = ImageFormat.of(MediaSniffer.sniff([UInt8](thumb.prefix(MediaSniffer.headSize)))),
      format == .jpeg
    else { throw AttachmentViewError(.typeMismatch) }
    return FetchedImage(kind: .linkPreview, source: .sniffed(format) { DataByteSource(thumb) })
  }

  /// The picture the user put on a contact, from its own table: never theirs in its place.
  private func contactPicture(_ ref: AttachmentImageRef) async throws -> FetchedImage {
    guard let conversationId = ref.avatarConversationId else {
      throw AttachmentViewError(.missing)
    }
    return try picture(try await store.contactPicture(conversationId))
  }

  /// A profile, group or contact picture: the bytes came from a peer or a backup, so only a JPEG
  /// is passed on, and the hardened decoder refuses anything else for this kind again.
  private func picture(_ stored: Data?) throws -> FetchedImage {
    guard let jpeg = stored else { throw AttachmentViewError(.missing) }
    guard
      let format = ImageFormat.of(MediaSniffer.sniff([UInt8](jpeg.prefix(MediaSniffer.headSize)))),
      format == .jpeg
    else { throw AttachmentViewError(.typeMismatch) }
    return FetchedImage(kind: .linkPreview, source: .sniffed(format) { DataByteSource(jpeg) })
  }

  /// Fills `bytes` from the start of `source`, or as much of it as `source` holds, and closes
  /// `source`; returns how many bytes it filled.
  private static func read(_ source: BlobPlaintextSource, into bytes: inout [UInt8]) throws -> Int {
    defer { source.close() }
    var filled = 0
    while filled < bytes.count {
      let read = try bytes.withUnsafeMutableBytes {
        try source.read(into: UnsafeMutableRawBufferPointer(rebasing: $0[filled...]))
      }
      if read <= 0 { break }
      filled += read
    }
    return filled
  }
}
