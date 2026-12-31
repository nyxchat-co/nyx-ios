import CoreGraphics
import Foundation
import ImageIO
import NyxBlobCrypto
import NyxDomain
import NyxFoundation
import NyxPersistence
import NyxProtocol
import os

/// Step 2 of the send pipeline (`docs/protocols/attachments.md`, "On the device") for a plain file:
/// the source is streamed from its source URI, or from this device's own copy (below), into
/// `nyx-blob-1` and written to the item's file, with no plaintext copy. The size is enforced while
/// streaming: a source that turns out longer or shorter than it was measured fails. The first bytes
/// are sniffed on the way through, for `sniffed_type`.
///
/// The item's file is named in its row before the file is created, so the orphan sweep never takes
/// a live item's file for an orphan, and the row becomes `ENCRYPTED` with the key, the digest and
/// the padded size once the object is complete. Its source is then cleared from the row and its
/// lasting grant given back. Any failure deletes the partial file and clears its name
/// again. Every write goes by compare-and-set from `PREPARING` (`TransferStore.update`), so an item
/// that a permanent failure or a cancel moved meanwhile stays as it was moved.
///
/// **Stopping.** The source is read in a blocking loop, so each read first checks that the task is
/// not cancelled and the session still usable: the app lock, a cancel or a logout stops the
/// read there, by a `CancellationError`, rather than at the end of the item. The partial file
/// goes, and the key and the sniffed head are zeroed.
///
/// **Failures.** A grant that is gone, a source that changed while it was read, and anything a
/// source throws other than an I/O error (`isIoError(_:)`) fail for good; an I/O error is tried
/// again.
///
/// **Media quality**: a photo or video of a direct or group conversation is prepared at the
/// level Settings holds when its preparation starts (`quality(for:_:)`); one of a whistle thread
/// always at `MediaQuality.standard`, so every source's media looks alike. Either level
/// re-encodes and strips; neither sends the source's bytes. A photo that `MediaQuality.hd` encodes
/// to more than the 10 MiB a photo may come to is encoded again at `MediaQuality.standard`, from
/// its source, so the level never fails an item the other level would have sent. A level that
/// cannot be read is tried again later, as a failing source is.
///
/// **A picked photo** is re-encoded first (`ImageReencoder`), in memory, read from its
/// source under the same checks; the output is checked by `ContainerMetadataGuard`, its thumbnail
/// made (`Thumbnailer`) and stored with the `ENCRYPTED` row (`TransferStore.update`), and its
/// dimensions are the output's. Only that output is encrypted, as a file's content is, straight
/// from memory: it never rests on disk as plaintext, and its bytes are zeroed however
/// preparing it ends. An animated GIF, WebP or PNG of at most `AnimatedImageTypes.maxBytes` is not
/// re-encoded: `AnimatedImageSanitizer` rewrites its bytes without metadata, the rewrite is
/// checked to be what it would rewrite to again, its first frame becomes the thumbnail, and it is
/// sent as an `image` under its animated media type. Whatever the reencoder refuses fails as
/// "Couldn't prepare this item", and the item stays an image: a source that is not an image, an
/// animation over the cap, which the caller sends as a file before the item exists, a header over
/// 100 MP, a decode or encode failure. So does a guard rejection of the photo or its thumbnail.
///
/// **A picked video** is probed first (`VideoTranscoder.probe(_:)`): one over 15 minutes is
/// refused there with `SendFailure.tooLong`, before anything is transcoded. It is then transcoded
/// into a file under `tmp/` (`AttachmentFileStore.newTmpVideoFile()`), the only place a video
/// exists as plaintext; the output is checked by `ContainerMetadataGuard` and by its first
/// bytes, its first frame made into the thumbnail (`Thumbnailer`), its dimensions and length are
/// the output's, and only the output is encrypted, streamed from `tmp/`. The file in `tmp/` is
/// deleted however preparing it ends: encrypted, refused, failed or stopped. The transcode runs the
/// task's and the session's checks as it goes, so the app lock stops it as it stops a read; the
/// probe's answer is read only after those checks, so a probe the app lock broke off stops the
/// item rather than failing it. A refusal of the transcoder fails the item as "Couldn't prepare
/// this item", or "Source no longer available" for a source that is gone; so does a guard
/// rejection. A voice note is not prepared here (it is encrypted as a draft as soon as it is
/// recorded): a picked item of that kind fails the same way.
///
/// **This device's own copy.** An item of a message sent again past its replay window
/// names, in place of a picked URI, the file this device kept of the item it replaces, with
/// that file's key. Its content is read back chunk by chunk, each chunk authenticated, and
/// encrypted again under a fresh key into the item's own file, whatever its kind: it was
/// re-encoded before it was first encrypted. Once the item is `ENCRYPTED` the copy is deleted, as a
/// picked source's grant is given back. A copy that is gone fails as "Source no longer available";
/// one that does not open fails for good.
///
/// No URI, file name, key or digest reaches a log, nor a photo's or a video's dimensions, length or
/// thumbnail.
public final class ItemPreparer: Sendable {
  private static let octetStream = "application/octet-stream"
  private static let countBufferBytes = 64 * 1024

  /// The first frame of an animation is decoded no larger than this before it is made a thumbnail.
  private static let thumbnailSourceEdge = 512

  /// A source or the storage that failed gets this long before the next try.
  static let retryAfterMs: Int64 = 5_000

  /// What a transcoded video is sent as.
  static let videoMediaType = "video/mp4"

  /// The kinds a picked source is prepared as here: a voice note is recorded and encrypted as a
  /// draft instead.
  private static let pickedKinds: [AttachmentKind] = [.file, .image, .video]

  private let store: TransferStore
  private let sources: any AttachmentSources
  private let files: AttachmentFileStore
  private let cipher: BlobCipher
  private let reencoder: ImageReencoder
  private let thumbnailer: Thumbnailer
  private let transcoder: any VideoTranscoder
  private let session: any SessionUsableCheck
  private let mediaQuality: any MediaQualityRepository
  private let maximum: @Sendable () -> Bool
  private let drawClass: @Sendable (Int) -> Int
  private let log = NyxLog(.attachments)

  /// One preparation at a time reads a picked source, whichever lane or job asks for it.
  let reading = KeyedSerialExecutor<CodeUnitKey>()

  public init(
    store: TransferStore,
    sources: any AttachmentSources,
    files: AttachmentFileStore,
    cipher: BlobCipher = BlobCipher(),
    reencoder: ImageReencoder = ImageReencoder(),
    thumbnailer: Thumbnailer = Thumbnailer(),
    transcoder: any VideoTranscoder,
    session: any SessionUsableCheck,
    mediaQuality: any MediaQualityRepository,
    maximum: @escaping @Sendable () -> Bool = { false },
    drawClass: @escaping @Sendable (Int) -> Int = { Int.random(in: 0..<$0) }
  ) {
    self.store = store
    self.sources = sources
    self.files = files
    self.cipher = cipher
    self.reencoder = reencoder
    self.thumbnailer = thumbnailer
    self.transcoder = transcoder
    self.session = session
    self.mediaQuality = mediaQuality
    self.maximum = maximum
    self.drawClass = drawClass
  }

  /// Prepares `item`, a `PREPARING` row.
  ///
  /// The items of one share sent to several chats name one picked source. It is read and prepared
  /// for the first of them, and the transaction that makes that one `ENCRYPTED` points the others at
  /// copies of its ciphertext, which each encrypts again under its own key, as this device's own
  /// copy. Their passes can run side by side, since a chat with a mailbox has a lane and locks of
  /// its own, so a picked source is held by one preparation from the read of its row to its release.
  ///
  /// - Throws: `CancellationError` when cancelled, or once the session is not usable; what the
  ///   store throws.
  public func prepare(_ item: AttachmentRecord) async throws -> PrepareOutcome {
    guard let source = TransferStore.pickedSourceOf(item) else { return try await prepareRow(item) }
    return try await reading.run(CodeUnitKey(source)) {
      // As it is now: the preparation this one waited for may have given it a copy to read
      guard let row = try await store.item(item.id), row.isIn(.preparing) else {
        return .failed(.prepareFailed)
      }
      return try await prepareRow(row)
    }
  }

  private func prepareRow(_ item: AttachmentRecord) async throws -> PrepareOutcome {
    let sourceUri = item.sourceUri
    let ownCopy = sourceUri.map(AttachmentFileStore.isLocalFileName) ?? false
    // This device's own copy was prepared once already, whatever its kind: it is only encrypted
    // again
    if !ownCopy && !Self.pickedKinds.contains(where: { KotlinText.equals($0.rawValue, item.kind) })
    {
      return .failed(.prepareFailed)
    }
    guard let sourceUri else { return .failed(.sourceGone) }

    var named = item
    let localFile = item.localFile ?? files.newLocalFileName()
    named.localFile = localFile
    if item.localFile == nil,
      try await !store.update(named, from: TransferState.preparing.rawValue)
    {
      return .failed(.prepareFailed)
    }
    let file = try files.fileFor(localFile)
    // The task this preparation runs in: the checks between reads go by it from whatever thread
    // a transcode calls them on
    let pass = PassCheck(session: session)

    var outcome: PrepareOutcome
    do {
      outcome = try await withTaskCancellationHandler {
        if !ownCopy && KotlinText.equals(named.kind, AttachmentKind.image.rawValue) {
          return try await preparePhoto(sourceUri, file, named, pass)
        }
        if !ownCopy && KotlinText.equals(named.kind, AttachmentKind.video.rawValue) {
          return try await prepareVideo(sourceUri, file, named, pass)
        }
        let source: any PreparedSource =
          ownCopy
          ? OwnCopy(try files.fileFor(sourceUri), localFile: sourceUri, item: named, owner: self)
          : Picked(sourceUri, owner: self)
        return try await encrypt(source, file, named, pass)
      } onCancel: {
        pass.cancel()
      }
    } catch is CancellationError {
      // Stopped mid-read: the partial file goes, and the row keeps its name for the resume
      Self.delete(file)
      throw CancellationError()
    } catch is SourceGoneError {
      outcome = .failed(.sourceGone)
    } catch is ContentSizeMismatchError {
      // The source changed while it was read
      outcome = .failed(.prepareFailed)
    } catch is DamagedCopyError {
      log.warning("Own copy of an item does not open")
      outcome = .failed(.localFile)
    } catch is MediaQualityUnreadableError {
      // The encrypted preferences refused the level for now: not a reason to fail the item
      outcome = .retry(afterMs: Self.retryAfterMs)
    } catch  where Self.isIoError(error) {
      // A source or the storage failed for now; the type only: a message can name the file
      log.warning("Preparation failed for now: \(errorTypeName(error))")
      outcome = .retry(afterMs: Self.retryAfterMs)
    } catch {
      // A source that throws anything else (a document that is online only, a bug of its own)
      // does so again on the next try. The type only.
      log.warning("Preparation failed: \(errorTypeName(error))")
      outcome = .failed(.prepareFailed)
    }
    if case .prepared = outcome { return outcome }
    Self.delete(file)
    var unnamed = named
    unnamed.localFile = nil
    _ = try await store.update(unnamed, from: TransferState.preparing.rawValue)
    return outcome
  }

  /// Whether `item` is a copy of a file that may go to other chats too: a copy this device made of
  /// a prepared file (a forward, another chat of a share, a message sent again), or a pick that
  /// other chats' items wait for. A whistle thread's item is left at its own class, which the
  /// organisation's limit is read against.
  private func isOneOfSeveral(_ item: AttachmentRecord, copy: Bool) async throws -> Bool {
    if try await store.conversationTypeOf(item.messageId) == .whistle { return false }
    if copy { return true }
    return try await !store.sameSource(as: item).isEmpty
  }

  /// `own` and the two classes above it: a copy's padded size is drawn from these, so that the
  /// copies of one file do not all have one size on the mediator. None is past the largest object,
  /// and an image small enough for a receiver to fetch by itself stays that small.
  static func classes(from own: Int64, image: Bool) throws -> [Int64] {
    let limit =
      image && own <= AutoDownloadSettings.directImageMaxBytes
      ? AutoDownloadSettings.directImageMaxBytes : NyxBlob.maxPaddedSize
    var classes = [own]
    var largest = own
    while classes.count < 3, largest < limit {
      largest = try BlobBuckets.pad(largest + 1)
      if largest > limit { break }
      classes.append(largest)
    }
    return classes
  }

  /// Streams `source` into `file` as one object under a fresh key and stores the row `ENCRYPTED`,
  /// with `preview` when there is one; each read first checks `pass`.
  private func encrypt(
    _ source: any PreparedSource, _ file: URL, _ item: AttachmentRecord, _ pass: PassCheck,
    preview: AttachmentPreviewRecord? = nil
  ) async throws -> PrepareOutcome {
    let size = try source.size(pass)
    var paddedSize = try BlobBuckets.pad(size)
    if paddedSize > NyxBlob.maxPaddedSize { return .failed(.tooLarge) }
    if maximum(), try await isOneOfSeveral(item, copy: source.pickedUri == nil) {
      let classes = try Self.classes(
        from: paddedSize,
        image: KotlinText.equals(item.kind, AttachmentKind.image.rawValue))
      paddedSize = classes[drawClass(classes.count)]
    }

    try FileManager.default.createDirectory(
      at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    let head = HeadRecorder(try source.open(), pass)
    var key = cipher.newKey()
    let encrypted: EncryptedBlob
    let sniffed: SniffedType
    do {
      defer { head.wipe() }
      guard FileManager.default.createFile(atPath: file.path(percentEncoded: false), contents: nil)
      else { throw CocoaError(.fileWriteUnknown) }
      let output = try FileHandle(forWritingTo: file)
      defer { try? output.close() }
      encrypted = try cipher.encrypt(
        content: head, output: FileByteSink(output), key: key, size: size, paddedSize: paddedSize)
      sniffed = head.sniffed
    } catch {
      // Nothing will name the key: it goes with the partial file
      key.wipe()
      throw error
    }

    var prepared = item
    prepared.mediaType = Self.mediaTypeOf(item.mediaType, sniffed)
    prepared.sniffedType = sniffed.mediaType
    prepared.size = encrypted.size
    prepared.paddedSize = encrypted.paddedSize
    prepared.blobKey = key
    prepared.digest = encrypted.digest
    prepared.sourceUri = nil
    prepared.transferState = TransferState.encrypted.rawValue
    prepared.transferredBytes = 0
    let picked = source.pickedUri
    let stored: Bool
    if let picked {
      stored = try await storeForEveryChat(
        prepared, readFrom: picked, item, pass, preview: preview)
    } else {
      stored = try await store.update(
        prepared, from: TransferState.preparing.rawValue, preview: preview)
    }
    if !stored {
      // Cancelled, deleted or failed meanwhile: nothing will name the file or the key
      prepared.blobKey = nil
      key.wipe()
      Self.delete(file)
      // The other chats may have been the last to need the source
      if picked != nil { await source.release() }
      return .failed(.prepareFailed)
    }
    await source.release()
    return .prepared(prepared)
  }

  /// Stores `prepared`, read from the picked source `picked` for `item`, and in the same
  /// transaction gives a copy of its file to each item of another chat that waits for that source.
  /// A copy that cannot be made leaves its item to read the source itself.
  ///
  /// - Returns: whether `prepared` itself was stored.
  private func storeForEveryChat(
    _ prepared: AttachmentRecord, readFrom picked: String, _ item: AttachmentRecord,
    _ pass: PassCheck, preview: AttachmentPreviewRecord?
  ) async throws -> Bool {
    var copies: [String: String] = [:]
    var unused: [String] = []
    do {
      if let localFile = prepared.localFile {
        for other in try await store.sameSource(as: item) {
          try pass.stopIfEnded()
          if let copy = await files.copyOf(localFile) { copies[other] = copy }
        }
      }
      let result = try await store.encrypted(
        prepared, preview: preview, source: picked, copies: copies)
      unused = result.unused
      // A row names each of the others now
      copies.values.forEach(files.release)
      await files.deleteFiles(unused)
      return result.stored
    } catch {
      await files.deleteFiles(Array(copies.values))
      copies.values.forEach(files.release)
      throw error
    }
  }

  /// Gives a picked source back once no item of any chat is still to be read from it.
  fileprivate func release(picked uri: String) async {
    // Unknown counts as named: the app lock and the next start delete the copy anyway
    if (try? await store.isSourceNamed(uri)) == false { sources.releaseGrant(uri) }
  }

  /// A picked photo: re-encoded in memory to the `ImageGeometry` of its conversation
  ///, checked, given its thumbnail and dimensions, then encrypted from memory into `file`.
  /// The re-encoded bytes are zeroed however this ends; nothing of the photo is written but the
  /// ciphertext. An animated GIF, WebP or PNG of at most `AnimatedImageTypes.maxBytes` is sanitized
  /// instead (`prepareAnimated`). Whatever the reencoder refuses fails, and the item stays an
  /// image: a pick that is not an image, or an animation over the cap, is the caller's to send as
  /// a file.
  private func preparePhoto(
    _ uri: String, _ file: URL, _ item: AttachmentRecord, _ pass: PassCheck
  ) async throws -> PrepareOutcome {
    if !sources.isGranted(uri) { throw SourceGoneError() }
    let sizeHint = sources.describe(uri).size
    // Sized for its conversation: whistle threads take one geometry only, and never an animation
    let conversation = try await store.conversationTypeOf(item.messageId)
    let geometry = ImageGeometry.forConversation(conversation)
    if geometry != .whistle {
      switch try readAnimated(uri, pass) {
      case .ready(let image): return try await prepareAnimated(image, uri, file, item, pass)
      case .broken: return .failed(.prepareFailed)
      case .tooLarge: return .failed(.tooLarge)
      case .still: break
      }
    }
    let quality = try quality(for: conversation, pass)
    var outcome = try reencodePhoto(uri, sizeHint, geometry, quality, pass)
    if quality == .hd, outcome.refusal == .outputTooLarge {
      // The finer encoding came to more than a photo may: the other level sends it
      try pass.stopIfEnded()
      outcome = try reencodePhoto(uri, sizeHint, geometry, .standard, pass)
    }
    let photo: ReencodeOutcome.Reencoded
    switch outcome {
    case .reencoded(let reencoded):
      photo = reencoded
    case .refused(let reason):
      // The reason only: it names no dimension
      log.warning("Photo not re-encoded: \(reason)")
      return .failed(.prepareFailed)
    }
    defer { photo.close() }
    try pass.stopIfEnded()
    let check = ContainerMetadataGuard.checkImage(SecretBytesSource(photo.encoded))
    if case .rejected(let found) = check {
      log.error("Re-encoded photo carries \(found)")
      return .failed(.prepareFailed)
    }
    var thumbnail: Data?
    if let bitmap = photo.bitmap {
      switch thumbnailer.thumbnail(bitmap) {
      case .made(let jpeg): thumbnail = jpeg
      case .none: thumbnail = nil
      case .rejected(let found):
        log.error("Photo thumbnail carries \(found)")
        return .failed(.prepareFailed)
      }
    }
    try pass.stopIfEnded()
    var prepared = item
    prepared.mediaType = photo.mediaType
    prepared.width = photo.width
    prepared.height = photo.height
    return try await encrypt(
      ReencodedPhoto(photo.encoded, uri, owner: self), file, prepared, pass,
      preview: thumbnail.map { AttachmentPreviewRecord(attachmentId: item.id, thumb: $0) })
  }

  /// What a picked image is for the preparer: a still to re-encode, an animation to sanitize, or
  /// one that cannot be sent.
  private enum Animated {
    case still
    case broken
    /// An animation over the cap, whose size the picker did not say: it fails rather than go as a
    /// still.
    case tooLarge
    case ready(SanitizedAnimation)
  }

  /// Reads a GIF, WebP or PNG source whole, up to `AnimatedImageTypes.maxBytes`, to tell an
  /// animation from a still; any other source is read no further than its head.
  private func readAnimated(_ uri: String, _ pass: PassCheck) throws -> Animated {
    let source = Checked(try sources.open(uri), pass)
    var head = [UInt8](repeating: 0, count: MediaSniffer.headSize)
    defer { zero(&head) }
    var filled = 0
    while filled < head.count {
      let count = try head.withUnsafeMutableBytes {
        try source.read(into: UnsafeMutableRawBufferPointer(rebasing: $0[filled...]))
      }
      if count == 0 { break }
      filled += count
    }
    let format = MediaSniffer.sniff(head, length: filled)
    guard format == .gif || format == .webp || format == .png else { return .still }

    let cap = AnimatedImageTypes.maxBytes
    guard let buffer = ZeroingBuffer(capacity: max(filled, 256 * 1024)) else { return .broken }
    defer { buffer.zero() }
    head.withUnsafeBytes { buffer.append(UnsafeRawBufferPointer(rebasing: $0[0..<filled])) }
    while buffer.count <= cap {
      if buffer.free == 0 {
        guard buffer.grow(to: min(buffer.capacity * 2, cap + 1)) else { return .broken }
      }
      if try buffer.read(from: source, limit: buffer.free) == 0 { break }
    }
    var bytes = buffer.withUnsafeBytes { [UInt8]($0) }
    defer { zero(&bytes) }
    guard AnimatedImages.isAnimated(bytes, length: bytes.count, format: format) else {
      return .still
    }
    if bytes.count > cap { return .tooLarge }
    return AnimatedImageSanitizer.sanitize(bytes).map(Animated.ready) ?? .broken
  }

  /// An animation rewritten by `AnimatedImageSanitizer` (`attachments.md`, "Animated images"): its
  /// rewrite must come out unchanged when rewritten again, its first frame becomes the thumbnail,
  /// and the bytes are encrypted from memory under their animated media type. They are zeroed
  /// however this ends.
  private func prepareAnimated(
    _ image: SanitizedAnimation, _ uri: String, _ file: URL, _ item: AttachmentRecord,
    _ pass: PassCheck
  ) async throws -> PrepareOutcome {
    defer { image.wipe() }
    try pass.stopIfEnded()
    let again = AnimatedImageSanitizer.sanitize(image.bytes)
    let stable = again?.bytes == image.bytes
    again?.wipe()
    guard stable else {
      log.error("Sanitized animation is not stable")
      return .failed(.prepareFailed)
    }
    var thumbnail: Data?
    if let frame = Self.firstFrame(of: image.bytes) {
      switch thumbnailer.thumbnail(frame) {
      case .made(let jpeg): thumbnail = jpeg
      case .none: thumbnail = nil
      case .rejected(let found):
        log.error("Animation thumbnail carries \(found)")
        return .failed(.prepareFailed)
      }
    }
    try pass.stopIfEnded()
    var prepared = item
    prepared.mediaType = image.mediaType
    prepared.width = image.width
    prepared.height = image.height
    return try await encrypt(
      ReencodedPhoto(SecretBytes(copying: image.bytes), uri, owner: self), file, prepared, pass,
      preview: thumbnail.map { AttachmentPreviewRecord(attachmentId: item.id, thumb: $0) })
  }

  /// The first frame of `bytes`, decoded at most `thumbnailSourceEdge` px on its long edge.
  private static func firstFrame(of bytes: [UInt8]) -> CGImage? {
    bytes.withUnsafeBytes { raw in
      guard let base = raw.baseAddress,
        let data = CFDataCreateWithBytesNoCopy(
          nil, base.assumingMemoryBound(to: UInt8.self), raw.count, kCFAllocatorNull),
        let source = CGImageSourceCreateWithData(data, nil)
      else { return nil }
      let options: [CFString: Any] = [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceCreateThumbnailWithTransform: true,
        kCGImageSourceThumbnailMaxPixelSize: thumbnailSourceEdge,
      ]
      return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
  }

  private func reencodePhoto(
    _ uri: String, _ sizeHint: Int64?, _ geometry: ImageGeometry, _ quality: MediaQuality,
    _ pass: PassCheck
  ) throws -> ReencodeOutcome {
    try reencoder.reencode(
      Checked(try sources.open(uri), pass), sizeHint: sizeHint, geometry: geometry,
      quality: quality)
  }

  /// The level a photo or video of a message in a `conversation` is prepared at: the user's
  /// choice in a direct or group conversation, and `MediaQuality.standard` in a whistle thread or
  /// one that is not known. The setting is encrypted, so the session is checked first, and a level
  /// that cannot be read is `MediaQualityUnreadableError`, not a default.
  ///
  /// - Throws: `CancellationError` once the session is not usable or the task is cancelled.
  private func quality(for conversation: ConversationType?, _ pass: PassCheck) throws
    -> MediaQuality
  {
    try pass.stopIfEnded()
    switch conversation {
    case .direct, .group, .noteToSelf:
      do {
        return try mediaQuality.quality()
      } catch {
        // The type only: a message can name what the store holds
        log.warning("Media quality not read: \(errorTypeName(error))")
        throw MediaQualityUnreadableError()
      }
    case .whistle, nil:
      return .standard
    }
  }

  /// A picked video: probed first, and refused over 15 minutes before anything is
  /// transcoded; then transcoded into a fresh file under `tmp/`, and checked: by
  /// `ContainerMetadataGuard`, and by its first bytes, which must be the MP4 a receiver plays
  ///. Its thumbnail is made from the output's first frame (`Thumbnailer`); its dimensions
  /// and length are the output's. Only the output is encrypted, streamed from `tmp/` like a file's
  /// content, and the file in `tmp/` is deleted however this ends. The transcode checks the task
  /// and the session as it runs and stops when they end (the app lock, a cancel, a logout); the
  /// probe's answer, which reads a probe they broke off as refused, is taken only once they are
  /// checked. Whatever the transcoder refuses fails, and the item stays a video.
  private func prepareVideo(
    _ uri: String, _ file: URL, _ item: AttachmentRecord, _ pass: PassCheck
  ) async throws -> PrepareOutcome {
    try pass.stopIfEnded()
    if !sources.isGranted(uri) { throw SourceGoneError() }
    let probed = await transcoder.probe(uri)
    // A probe the app lock or a cancel broke off answers refused: the pass is checked before the
    // answer is read, so a stopped one throws, as Android's `withContext` does, rather than
    // failing the item
    try pass.stopIfEnded()
    let video: VideoProbe
    switch probed {
    case .probed(let probe): video = probe
    case .refused(let reason): return refused(reason)
    }
    let quality = try quality(for: try await store.conversationTypeOf(item.messageId), pass)
    let transcoded = try files.newTmpVideoFile()
    // The plaintext goes however this ended
    defer { Self.delete(transcoded) }
    let width: Int
    let height: Int
    let durationMs: Int64
    switch try await transcoder.transcode(
      uri, into: transcoded, video: video, quality: quality,
      checkpoint: { try pass.stopIfEnded() })
    {
    case .transcoded(let outputWidth, let outputHeight, let outputDurationMs):
      (width, height, durationMs) = (outputWidth, outputHeight, outputDurationMs)
    case .failed(let reason):
      return refused(reason)
    }
    try pass.stopIfEnded()
    if case .rejected(let found) = ContainerMetadataGuard.checkMp4(fileAt: transcoded) {
      log.error("Transcoded video carries \(found)")
      return .failed(.prepareFailed)
    }
    if try !Self.playsAsVideo(transcoded) {
      log.error("Transcoded video is not an MP4")
      return .failed(.prepareFailed)
    }
    var thumbnail: Data?
    if let frame = await transcoder.firstFrame(transcoded) {
      switch thumbnailer.thumbnail(frame) {
      case .made(let jpeg): thumbnail = jpeg
      case .none: thumbnail = nil
      case .rejected(let found):
        log.error("Video thumbnail carries \(found)")
        return .failed(.prepareFailed)
      }
    }
    try pass.stopIfEnded()
    var prepared = item
    prepared.mediaType = Self.videoMediaType
    prepared.width = width
    prepared.height = height
    prepared.durationMs = durationMs
    return try await encrypt(
      TranscodedVideo(transcoded, uri, owner: self), file, prepared, pass,
      preview: thumbnail.map { AttachmentPreviewRecord(attachmentId: item.id, thumb: $0) })
  }

  /// The failure a transcoder's refusal comes to; the reason, an enum's name, is all that is
  /// logged.
  private func refused(_ reason: VideoRefusal) -> PrepareOutcome {
    log.warning("Video not prepared: \(reason.rawValue)")
    return switch reason {
    case .tooLong: .failed(.tooLong)
    case .sourceGone: .failed(.sourceGone)
    case .failed: .failed(.prepareFailed)
    }
  }

  /// Whether `video`'s first bytes sniff as the MP4 a receiver plays as a video; the head
  /// is zeroed after.
  private static func playsAsVideo(_ video: URL) throws -> Bool {
    var head = [UInt8](repeating: 0, count: MediaSniffer.headSize)
    defer { zero(&head) }
    let handle = try FileHandle(forReadingFrom: video)
    defer { try? handle.close() }
    let input = FileByteSource(handle)
    var filled = 0
    while filled < head.count {
      let read = try head.withUnsafeMutableBytes { buffer in
        try input.read(into: UnsafeMutableRawBufferPointer(rebasing: buffer[filled...]))
      }
      if read <= 0 { break }
      filled += read
    }
    return MediaSniffer.fitsKind(
      .video, claimedMediaType: videoMediaType, sniffed: MediaSniffer.sniff(head, length: filled))
  }

  /// The length of `uri` when its source does not say: one pass over it, keeping nothing.
  fileprivate func countBytes(_ uri: String, _ pass: PassCheck) throws -> Int64 {
    let input = try sources.open(uri)
    var buffer = [UInt8](repeating: 0, count: Self.countBufferBytes)
    defer { zero(&buffer) }
    var total: Int64 = 0
    while true {
      try pass.stopIfEnded()
      let read = try buffer.withUnsafeMutableBytes { try input.read(into: $0) }
      if read <= 0 { break }
      total += Int64(read)
      if total > NyxBlob.maxPaddedSize { break }
    }
    return total
  }

  /// The claim a file keeps: the source's, or the sniffed type when the source named none.
  private static func mediaTypeOf(_ claimed: String, _ sniffed: SniffedType) -> String {
    KotlinText.equals(claimed, octetStream) && sniffed != .unknown ? sniffed.mediaType : claimed
  }

  /// Whether `error` is an I/O failure, which another try may not meet: Android's `IOException`,
  /// here a POSIX, Cocoa file or URL loading error. Anything else a source throws is its own, and
  /// fails the item for good.
  static func isIoError(_ error: any Error) -> Bool {
    if error is POSIXError || error is CocoaError || error is URLError { return true }
    let domain = (error as NSError).domain
    return domain == NSPOSIXErrorDomain || domain == NSCocoaErrorDomain
      || domain == NSURLErrorDomain
  }

  /// Deletes `file` if it is there: Java's `File.delete()`, which reports nothing.
  private static func delete(_ file: URL) {
    try? FileManager.default.removeItem(at: file)
  }

  /// Java's `File.length()`: 0 for a file that is not there.
  fileprivate static func length(of file: URL) -> Int64 {
    let attributes = try? FileManager.default.attributesOfItem(
      atPath: file.path(percentEncoded: false))
    return (attributes?[.size] as? NSNumber)?.int64Value ?? 0
  }

  /// Whether `file` is a regular file: Java's `File.isFile`.
  fileprivate static func isFile(_ file: URL) -> Bool {
    var isDirectory: ObjCBool = false
    return FileManager.default.fileExists(
      atPath: file.path(percentEncoded: false), isDirectory: &isDirectory) && !isDirectory.boolValue
  }

  // MARK: - Sources

  /// What an item is encrypted from.
  private protocol PreparedSource {
    /// The content's length; `pass` is checked before each read this makes.
    func size(_ pass: PassCheck) throws -> Int64

    /// The content, from its first byte.
    func open() throws -> any BlobByteSource

    /// Gives the source back, once the item is `ENCRYPTED`.
    func release() async

    /// The picked source this content was read from, which the items of other chats may name too;
    /// nil for this device's own copy.
    var pickedUri: String? { get }
  }

  /// A picked source URI: its lasting grant is given back once the item is encrypted.
  private struct Picked: PreparedSource {
    let uri: String
    let owner: ItemPreparer

    init(_ uri: String, owner: ItemPreparer) {
      self.uri = uri
      self.owner = owner
    }

    func size(_ pass: PassCheck) throws -> Int64 {
      if !owner.sources.isGranted(uri) { throw SourceGoneError() }
      return try owner.sources.describe(uri).size ?? owner.countBytes(uri, pass)
    }

    func open() throws -> any BlobByteSource { try owner.sources.open(uri) }

    func release() async { await owner.release(picked: uri) }

    var pickedUri: String? { uri }
  }

  /// A picked photo re-encoded in memory, `photo`; the grant on `uri` is given back once the item
  /// is encrypted.
  private struct ReencodedPhoto: PreparedSource {
    let photo: SecretBytes
    let uri: String
    let owner: ItemPreparer

    init(_ photo: SecretBytes, _ uri: String, owner: ItemPreparer) {
      self.photo = photo
      self.uri = uri
      self.owner = owner
    }

    func size(_ pass: PassCheck) throws -> Int64 { Int64(photo.count) }

    func open() throws -> any BlobByteSource { SecretBytesSource(photo) }

    func release() async { await owner.release(picked: uri) }

    var pickedUri: String? { uri }
  }

  /// A picked video transcoded into `video` under `tmp/`; the grant on `uri` is given back once
  /// the item is encrypted.
  private struct TranscodedVideo: PreparedSource {
    let video: URL
    let uri: String
    let owner: ItemPreparer

    init(_ video: URL, _ uri: String, owner: ItemPreparer) {
      self.video = video
      self.uri = uri
      self.owner = owner
    }

    func size(_ pass: PassCheck) throws -> Int64 { ItemPreparer.length(of: video) }

    func open() throws -> any BlobByteSource { FileSource(try FileHandle(forReadingFrom: video)) }

    func release() async { await owner.release(picked: uri) }

    var pickedUri: String? { uri }
  }

  /// This device's own copy of the item that `item` replaces, the file `localFile` under the key
  /// `item` holds: its content is read back
  /// chunk by chunk (`CopyContent`) and encrypted again under a fresh key, never written out as
  /// plaintext. The copy is deleted once the item is encrypted.
  private struct OwnCopy: PreparedSource {
    let file: URL
    let localFile: String
    let item: AttachmentRecord
    let owner: ItemPreparer

    init(_ file: URL, localFile: String, item: AttachmentRecord, owner: ItemPreparer) {
      self.file = file
      self.localFile = localFile
      self.item = item
      self.owner = owner
    }

    func size(_ pass: PassCheck) throws -> Int64 {
      if item.blobKey == nil || !ItemPreparer.isFile(file) { throw SourceGoneError() }
      return item.size
    }

    func open() throws -> any BlobByteSource {
      guard let key = item.blobKey else { throw SourceGoneError() }
      return try CopyContent(
        file, key: key, size: item.size, paddedSize: item.paddedSize, cipher: owner.cipher)
    }

    func release() async { await owner.files.deleteFiles([localFile]) }

    var pickedUri: String? { nil }
  }
}

/// Whether the preparation may go on: its task not cancelled, its session usable. Kotlin's
/// `stopIfEnded(job)`, which goes by the pass's job from any thread; here the task's cancellation
/// is caught by its handler, so a check made on a transcoder's thread sees it too.
private final class PassCheck: Sendable {
  private let session: any SessionUsableCheck
  private let cancelled = OSAllocatedUnfairLock(initialState: false)

  init(session: any SessionUsableCheck) {
    self.session = session
  }

  func cancel() {
    cancelled.withLock { $0 = true }
  }

  /// Throws a `CancellationError` once the task is cancelled (the app lock, a cancel) or the
  /// session is no longer usable (a logout, the lock deadline): the blocking read goes no further.
  func stopIfEnded() throws {
    if cancelled.withLock({ $0 }) || Task.isCancelled { throw CancellationError() }
    if !session.checkSessionUsable() { throw CancellationError() }
  }
}

/// Passes `source` through, and checks `pass` before each read.
private final class Checked: BlobByteSource {
  private let source: any BlobByteSource
  private let pass: PassCheck

  init(_ source: any BlobByteSource, _ pass: PassCheck) {
    self.source = source
    self.pass = pass
  }

  func read(into buffer: UnsafeMutableRawBufferPointer) throws -> Int {
    try pass.stopIfEnded()
    return try source.read(into: buffer)
  }
}

/// Passes `source` through, keeping a copy of its first `MediaSniffer.headSize` bytes for the
/// sniffer, and checks `pass` before each read.
private final class HeadRecorder: BlobByteSource {
  private let source: any BlobByteSource
  private let pass: PassCheck
  private var head = [UInt8](repeating: 0, count: MediaSniffer.headSize)
  private var headLength = 0

  init(_ source: any BlobByteSource, _ pass: PassCheck) {
    self.source = source
    self.pass = pass
  }

  /// What the first bytes read are.
  var sniffed: SniffedType { MediaSniffer.sniff(head, length: headLength) }

  func read(into buffer: UnsafeMutableRawBufferPointer) throws -> Int {
    try pass.stopIfEnded()
    let read = try source.read(into: buffer)
    if read > 0 && headLength < head.count, let base = buffer.baseAddress {
      let kept = min(read, head.count - headLength)
      let start = headLength
      head.withUnsafeMutableBytes { target in
        target.baseAddress?.advanced(by: start).copyMemory(from: base, byteCount: kept)
      }
      headLength += kept
    }
    return read
  }

  /// Zeroes the head.
  func wipe() {
    zero(&head)
  }
}

/// Reads `bytes` from its first byte; bytes wiped meanwhile read as zeros.
private final class SecretBytesSource: BlobByteSource {
  private let bytes: SecretBytes
  private var position = 0

  init(_ bytes: SecretBytes) {
    self.bytes = bytes
  }

  func read(into buffer: UnsafeMutableRawBufferPointer) throws -> Int {
    bytes.withUnsafeBytes { bytes in
      let count = min(buffer.count, bytes.count - position)
      guard count > 0, let target = buffer.baseAddress, let base = bytes.baseAddress else {
        return 0
      }
      target.copyMemory(from: base + position, byteCount: count)
      position += count
      return count
    }
  }
}

/// The media quality cannot be read for now, as when the encrypted preferences refuse it: another
/// try may read it.
private struct MediaQualityUnreadableError: Error, CustomStringConvertible {
  var description: String { "Media quality not readable" }
}

/// This device's own copy of an item does not open under its key, or ends early: another try
/// cannot fix it.
private struct DamagedCopyError: Error, CustomStringConvertible {
  var description: String { "Own copy does not open" }
}

/// The content of a `nyx-blob-1` object of this device, `file` under `key`, read chunk by chunk
///: the header's commitment is checked when it opens, and each chunk is authenticated
/// under its index and final flag as it is read, the padding-only ones at the end included. Each
/// chunk's plaintext stays in memory and is zeroed once read, and when the source is released. A
/// copy that does not open, or ends early, throws `DamagedCopyError`.
private final class CopyContent: BlobByteSource {
  private let handle: FileHandle
  private let reader: BlobChunkReader
  private var chunk = Data()
  private var position = 0
  private var next = 0

  init(_ file: URL, key: Data, size: Int64, paddedSize: Int64, cipher: BlobCipher) throws {
    let handle = try FileHandle(forReadingFrom: file)
    do {
      reader = try Self.damagedOn {
        try cipher.openChunkReader(
          source: FileRandomAccess(handle), key: key, size: size, paddedSize: paddedSize)
      }
    } catch {
      try? handle.close()
      throw error
    }
    self.handle = handle
  }

  deinit {
    chunk.wipe()
    try? handle.close()
  }

  func read(into buffer: UnsafeMutableRawBufferPointer) throws -> Int {
    guard buffer.count > 0, let target = buffer.baseAddress else { return 0 }
    while position == chunk.count {
      if next == reader.chunkCount { return 0 }
      chunk.wipe()
      chunk = try Self.damagedOn { try reader.readChunk(next) }
      next += 1
      position = 0
    }
    let count = min(buffer.count, chunk.count - position)
    let start = position
    chunk.withUnsafeBytes { source in
      if let base = source.baseAddress {
        target.copyMemory(from: base.advanced(by: start), byteCount: count)
      }
    }
    position += count
    return count
  }

  private static func damagedOn<T>(_ block: () throws -> T) throws -> T {
    do {
      return try block()
    } catch is BlobFormatError {
      throw DamagedCopyError()
    } catch is BlobEndOfDataError {
      throw DamagedCopyError()
    }
  }
}

/// Overwrites every byte of `bytes` with zero, through `memset_s`, which the compiler may not drop.
private func zero(_ bytes: inout [UInt8]) {
  bytes.withUnsafeMutableBytes { buffer in
    guard let base = buffer.baseAddress, buffer.count > 0 else { return }
    _ = memset_s(base, buffer.count, 0, buffer.count)
  }
}
