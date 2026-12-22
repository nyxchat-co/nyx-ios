import Foundation
import NyxBlobCrypto
import NyxDomain
import NyxFoundation
import NyxPersistence
import NyxProtocol
import os

/// A voice note recorded and encrypted, not sent yet (`docs/protocols/attachments.md`, "On the
/// device"): the ciphertext `localFile` under `attachments/`, exactly as it will go on the wire,
/// and its key, in memory only, with the composer state that holds this draft. The port of
/// nyx-android's `VoiceDraft`.
///
/// Sending takes it (`take()`) for the item row, which then owns the file and a copy of the key
/// (`sent()`); `discard()` deletes the file and zeroes the key, and so does the app lock, through
/// `VoiceDrafts.discardAll()`. Nothing on disk names the file until it is sent: the file store's
/// hold keeps the sweep away from it meanwhile, and a draft the process drops is an orphan the
/// next process's sweep deletes. The composer or the lock may discard while a send is storing the
/// rows, and then the draft goes if the rows are not stored.
///
/// `@unchecked Sendable`: the key, the state and `discardAsked` are read and written under `lock`
/// only; everything else is immutable. Its description leaves out the file and the key.
public final class VoiceDraft: VoiceNoteDraft, @unchecked Sendable, CustomStringConvertible,
  CustomDebugStringConvertible
{
  private enum State { case open, sending, sent, discarded }

  /// The file's name under `attachments/`.
  package let localFile: String

  /// The plaintext length.
  package let size: Int64

  public let paddedSize: Int64
  public let durationMs: Int64
  public let playbackId = VoiceDraft.playbackPrefix + UUID().uuidString

  private let file: URL
  private let digest: Data
  private let waveformBytes: [UInt8]
  private let onGone: @Sendable (VoiceDraft) -> Void
  private let lock = NSLock()

  /// The ciphertext's key; nil once sent or discarded, zeroed first.
  private var key: SecretBytes?
  private var state = State.open
  private var discardAsked = false

  /// A draft that owns `key` from now on; `onGone` runs once, under the draft's lock, when it is
  /// sent or discarded.
  package init(
    localFile: String, file: URL, key: SecretBytes, size: Int64, paddedSize: Int64,
    digest: Data, durationMs: Int64, waveform: [UInt8],
    onGone: @escaping @Sendable (VoiceDraft) -> Void = { _ in }
  ) {
    self.localFile = localFile
    self.file = file
    self.key = key
    self.size = size
    self.paddedSize = paddedSize
    self.digest = digest
    self.durationMs = durationMs
    waveformBytes = waveform
    self.onGone = onGone
  }

  public var waveform: [UInt8] { waveformBytes }

  /// Keeps a draft's playback id apart from every item's, which is a bare UUID; what follows is
  /// random, never the file's name.
  package static let playbackPrefix = "draft-"

  /// What every voice note is recorded as; the data source sniffs the file against it.
  private static let voiceMediaType = "audio/mp4"

  /// What the player reads this draft through, shaped as an item row so the one data source
  /// serves both: the file under `attachments/` and a copy of the key, for the open that follows.
  /// Nil once the draft was sent or discarded, so a player that opens late finds nothing. A draft
  /// being sent still plays; its rows then own the file.
  package func playbackItem() -> AttachmentRecord? {
    lock.withLock {
      guard let key, state == .open || state == .sending else { return nil }
      return AttachmentRecord(
        id: playbackId, messageId: "", conversationId: "", messageTimestamp: 0, itemIndex: 0,
        kind: AttachmentKind.voice.rawValue,
        mediaType: Self.voiceMediaType, size: size, paddedSize: paddedSize, durationMs: durationMs,
        blobKey: key.withUnsafeBytes { Data($0) }, localFile: localFile,
        transferState: TransferState.encrypted.rawValue)
    }
  }

  /// What a send takes from a draft, for the item row; `key` is a copy the caller wipes once the
  /// row is stored. Its description names the sizes and the length only.
  package final class Taken: CustomStringConvertible {
    package let localFile: String
    package let key: SecretBytes
    package let digest: Data
    package let size: Int64
    package let paddedSize: Int64
    package let durationMs: Int64
    package let waveform: [UInt8]

    init(
      localFile: String, key: SecretBytes, digest: Data, size: Int64, paddedSize: Int64,
      durationMs: Int64, waveform: [UInt8]
    ) {
      self.localFile = localFile
      self.key = key
      self.digest = digest
      self.size = size
      self.paddedSize = paddedSize
      self.durationMs = durationMs
      self.waveform = waveform
    }

    package var description: String {
      "Taken(size=\(size), paddedSize=\(paddedSize), durationMs=\(durationMs))"
    }
  }

  /// Takes the draft for a send, which then stores the rows and calls `sent()` or `notSent()`. A
  /// draft whose file is gone is discarded here, its key zeroed.
  ///
  /// - Returns: nil when it was sent, discarded, or is being sent, or when its file is gone.
  package func take() -> Taken? {
    lock.withLock {
      guard let key, state == .open else { return nil }
      guard Self.isFile(file) else {
        discardNow()
        return nil
      }
      state = .sending
      return Taken(
        localFile: localFile, key: key.withUnsafeBytes { SecretBytes(copying: $0) },
        digest: digest, size: size, paddedSize: paddedSize, durationMs: durationMs,
        waveform: waveformBytes)
    }
  }

  /// The rows that name the file and hold the key are stored: the draft's own key goes, and the
  /// file is theirs.
  ///
  /// - Throws: `VoiceDraftStateError` when the draft is not being sent.
  package func sent() throws {
    try lock.withLock {
      guard state == .sending else { throw VoiceDraftStateError() }
      state = .sent
      dropKey()
      onGone(self)
    }
  }

  /// The rows were not stored: the draft is the composer's again, or goes when `discard()` came
  /// meanwhile.
  ///
  /// - Throws: `VoiceDraftStateError` when the draft is not being sent.
  package func notSent() throws {
    try lock.withLock {
      guard state == .sending else { throw VoiceDraftStateError() }
      state = .open
      if discardAsked { discardNow() }
    }
  }

  public func discard() {
    lock.withLock {
      switch state {
      case .open: discardNow()
      case .sending: discardAsked = true
      case .sent, .discarded: break
      }
    }
  }

  /// Under `lock`.
  private func discardNow() {
    state = .discarded
    dropKey()
    try? FileManager.default.removeItem(at: file)
    onGone(self)
  }

  /// Under `lock`.
  private func dropKey() {
    key?.wipe()
    key = nil
  }

  private static func isFile(_ url: URL) -> Bool {
    var isDirectory: ObjCBool = false
    return FileManager.default.fileExists(
      atPath: url.path(percentEncoded: false), isDirectory: &isDirectory) && !isDirectory.boolValue
  }

  public var description: String { "VoiceDraft(durationMs=\(durationMs), size=\(size))" }

  public var debugDescription: String { description }
}

/// `VoiceDraft.sent()` or `notSent()` on a draft that is not being sent: Android's
/// `IllegalStateException("Not being sent")`.
package struct VoiceDraftStateError: Error, Equatable, Sendable, CustomStringConvertible {
  package init() {}

  package var description: String { "Not being sent" }
}

/// What `VoiceDrafts.finalise(_:)` came to.
public enum VoiceDraftResult: Sendable, CustomStringConvertible {
  case ready(VoiceDraft)

  /// No draft: the plaintext is deleted, and nothing was kept.
  case failed(VoiceDraftFailure)

  public var description: String {
    switch self {
    case .ready(let draft): "Ready(\(draft))"
    case .failed(let reason): "Failed(reason=\(reason.rawValue))"
    }
  }
}

/// Why a recording did not become a draft. The user sees "Couldn't prepare this item" for each
/// but `locked`, which the lock screen covers. The raw value is the Kotlin name.
public enum VoiceDraftFailure: String, Sendable, Hashable, CaseIterable {
  /// `ContainerMetadataGuard` refused the file: the writer regressed.
  case guardRejected = "GUARD"

  /// A duration or a waveform outside the attachments protocol, or a file over the largest padded
  /// size.
  case invalid = "INVALID"

  /// The file could not be read, or the ciphertext not written.
  case storage = "STORAGE"

  /// The session is locked or closed, or the app locked while the note was being encrypted
  ///.
  case locked = "LOCKED"
}

/// Turns a finished recording into a `VoiceDraft` at once (`docs/protocols/attachments.md`, "On the
/// device").
///
/// 1. `ContainerMetadataGuard.checkMp4(fileAt:)` checks the file: every container time zero, no
///    `udta`, `meta` or `uuid` box. A rejection means the writer regressed.
/// 2. The file is encrypted into `attachments/<local uuid>.nyxb` under a fresh key, through
///    `BlobCipher`, which computes the digest; the padded size is the size class of the length
///    (`BlobBuckets.pad`).
/// 3. The plaintext in `tmp/` is deleted, however this ends: a failure, a rejection and a
///    cancellation included. On any of them the partial ciphertext goes too and the key is zeroed.
///
/// The draft holds the key in memory only. Nothing names its file on disk until it is sent, so the
/// file store holds its name from before the file exists until the draft is sent or discarded
/// (`MediaFileStore.hold(_:)`), and a PIN's sweep leaves it alone; a process that dies leaves the
/// file to the next process's sweep. The read stops at the next block once the task is
/// cancelled. No file name, key or digest reaches a log.
///
/// **The app lock** calls `discardAll()`, which discards every draft handed out and not
/// sent. A note being finalised then is not kept, and neither is one finalised while the session is
/// locked or closed (`.locked`), so no draft key outlives a lock.
public final class VoiceDrafts: Sendable {
  private let files: any MediaFileStore
  private let cipher: BlobCipher
  private let sessionOpen: @Sendable () -> Bool
  private let newKey: @Sendable () -> SecretBytes
  private let log = NyxLog(.attachments)

  /// The drafts handed out and neither sent nor discarded, or being sent, and how often
  /// `discardAll()` ran, so a finalise it overlapped can tell.
  private let tracked = OSAllocatedUnfairLock(
    initialState: (open: [ObjectIdentifier: VoiceDraft](), locks: Int64(0)))

  /// `sessionOpen` says whether a session a PIN opened runs unlocked; Navia may still be opening.
  init(
    files: any MediaFileStore, cipher: BlobCipher = BlobCipher(),
    sessionOpen: @escaping @Sendable () -> Bool,
    newKey: (@Sendable () -> SecretBytes)? = nil
  ) {
    self.files = files
    self.cipher = cipher
    self.sessionOpen = sessionOpen
    self.newKey =
      newKey ?? {
        var key = cipher.newKey()
        defer { key.wipe() }
        return SecretBytes(copying: key)
      }
  }

  /// The drafts of the app, kept while `authentication` says the session runs unlocked.
  public convenience init(files: any MediaFileStore, authentication: AuthenticationStateManager) {
    self.init(
      files: files,
      sessionOpen: { authentication.isFullyAuthenticated() && !authentication.isLocked })
  }

  /// Discards every draft handed out (`docs/protocols/attachments.md`, "On the device"):
  /// each one's key is zeroed and its file deleted at once; one being sent goes if its rows are
  /// not stored (`VoiceDraft.notSent()`), and belongs to its message if they are. A `finalise(_:)`
  /// under way keeps nothing. Not async, so the app lock runs it in its `onLocked()`.
  public func discardAll() {
    let drafts = tracked.withLock { tracked in
      tracked.locks += 1
      return Array(tracked.open.values)
    }
    for draft in drafts { draft.discard() }
  }

  /// Guards, encrypts and holds `recording` as a draft; its plaintext is deleted whatever this
  /// comes to.
  ///
  /// - Throws: `CancellationError` when the task is cancelled, and a `BlobArgumentError` for a
  ///   key the cipher refuses; nothing is kept then either.
  public func finalise(_ recording: VoiceRecording) async throws -> VoiceDraftResult {
    let since = tracked.withLock { $0.locks }
    let localFile = files.newLocalFileName()
    var key: SecretBytes?
    var target: URL?
    var result: VoiceDraftResult?
    var thrown: (any Error)?
    // Before the file exists, so a sweep running meanwhile leaves it alone
    files.hold(localFile)
    do {
      let file = try files.fileFor(localFile)
      target = file
      result = try await encrypt(recording, into: file, localFile: localFile) { key = $0 }
    } catch let error as CancellationError {
      thrown = error
    } catch let error as BlobArgumentError {
      thrown = error
    } catch {
      // The type only: a description can name the file
      log.warning("Voice note not encrypted: \(errorTypeName(error))")
      result = .failed(.storage)
    }
    var ready: VoiceDraft?
    if case .ready(let draft) = result { ready = draft }
    let kept = ready.map { keep($0, since: since) } ?? false
    try? FileManager.default.removeItem(at: recording.file)
    if !kept {
      key?.wipe()
      if let target { try? FileManager.default.removeItem(at: target) }
      files.release(localFile)
    }
    if ready != nil && !kept { result = .failed(.locked) }
    if let thrown { throw thrown }
    return result ?? .failed(.storage)
  }

  /// The checks and the encryption; `madeKey` gets the key as soon as it is made.
  private func encrypt(
    _ recording: VoiceRecording, into target: URL, localFile: String,
    madeKey: (SecretBytes) -> Void
  ) async throws -> VoiceDraftResult {
    if !sessionOpen() { return .failed(.locked) }
    guard (1...AttachmentDescriptorCodec.maxVoiceDurationMs).contains(recording.durationMs),
      (1...AttachmentDescriptorCodec.maxWaveformBytes).contains(recording.waveform.count)
    else { return .failed(.invalid) }
    if case .rejected(let found) = ContainerMetadataGuard.checkMp4(fileAt: recording.file) {
      log.error("Voice note carries \(found)")
      return .failed(.guardRejected)
    }
    let size = try Self.length(of: recording.file)
    let paddedSize = try BlobBuckets.pad(size)
    if paddedSize > NyxBlob.maxPaddedSize { return .failed(.invalid) }

    // As `mkdirs()`: a folder that cannot be made fails the write below
    try? FileManager.default.createDirectory(
      at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
    let fresh = newKey()
    madeKey(fresh)
    let input = try FileHandle(forReadingFrom: recording.file)
    defer { try? input.close() }
    guard FileManager.default.createFile(atPath: target.path(percentEncoded: false), contents: nil)
    else { throw CocoaError(.fileWriteUnknown) }
    let output = try FileHandle(forWritingTo: target)
    defer { try? output.close() }
    let sealed = try await fresh.withUnsafeData { key in
      try cipher.encrypt(
        content: CancellableSource(FileByteSource(input)), output: FileByteSink(output), key: key,
        size: size, paddedSize: paddedSize)
    }
    try output.synchronize()
    let draft = VoiceDraft(
      localFile: localFile, file: target, key: fresh, size: sealed.size,
      paddedSize: sealed.paddedSize, digest: sealed.digest, durationMs: recording.durationMs,
      waveform: recording.waveform,
      onGone: { [weak self, files] draft in
        self?.untrack(draft)
        files.release(draft.localFile)
      })
    return .ready(draft)
  }

  /// The draft `playbackId` names, as a row for the data source to read; nil when it is no draft of
  /// this process, or was sent or discarded.
  package func playbackItem(_ playbackId: String) -> AttachmentRecord? {
    guard playbackId.hasPrefix(VoiceDraft.playbackPrefix) else { return nil }
    let draft = tracked.withLock { $0.open.values.first { $0.playbackId == playbackId } }
    return draft?.playbackItem()
  }

  /// Tracks `draft` for `discardAll()`, unless the app locked since `since` or the session is not
  /// open now. Under the tracking lock, so a lock either finds the draft tracked or is seen here.
  ///
  /// - Returns: false when the draft must go.
  private func keep(_ draft: VoiceDraft, since: Int64) -> Bool {
    tracked.withLock { tracked in
      if tracked.locks != since || !sessionOpen() { return false }
      tracked.open[ObjectIdentifier(draft)] = draft
      return true
    }
  }

  /// `draft` was sent, and a row names its file, or discarded, and its file is gone: it is tracked
  /// no longer. Its hold ends beside this, also once this value is gone.
  private func untrack(_ draft: VoiceDraft) {
    _ = tracked.withLock { $0.open.removeValue(forKey: ObjectIdentifier(draft)) }
  }

  private static func length(of url: URL) throws -> Int64 {
    let attributes = try FileManager.default.attributesOfItem(
      atPath: url.path(percentEncoded: false))
    return (attributes[.size] as? NSNumber)?.int64Value ?? 0
  }
}

/// Passes `source` through, and stops at the next read once the task is cancelled: nyx-android's
/// `Checked` stream, which stops once its job is.
private final class CancellableSource: BlobByteSource {
  private let source: any BlobByteSource

  init(_ source: any BlobByteSource) {
    self.source = source
  }

  func read(into buffer: UnsafeMutableRawBufferPointer) throws -> Int {
    try Task.checkCancellation()
    return try source.read(into: buffer)
  }
}
