import Foundation
import NyxBlobCrypto
import NyxDomain
import NyxFoundation
import NyxPersistence
import NyxProtocol

/// Step 3 of the send pipeline (`docs/protocols/attachments.md`, "On the device") for one item: an
/// upload grant from the mediator, then the resumable upload of its file to what the grant names.
///
/// - **The grant.** Asked for over `[relay]` alone, for the exact `ct_size`, on the
///   connection that is open: the request never dials. The blob id and the upload target are stored with the
///   row `UPLOADING` before a byte is sent.
/// - **A whistle thread's limits.** Before its grant, an item of a whistle thread is held to what
///   the thread's organisation takes: its kind in the thread's `receive`, its padded size,
///   known now that it is prepared, within `max_bytes`. Otherwise it fails for good
///   (`SendFailure.notAccepted`) and nothing is uploaded.
/// - **The upload.** One PUT for an object of up to 8 MiB, otherwise chunks of 8 MiB, each a
///   multiple of 256 KiB but the last. After each `308` the next chunk starts at what the host says
///   it persisted, and that offset is stored, so an upload stored as `UPLOADING` resumes from the
///   status query (an empty PUT naming the total) rather than from zero. Complete, the row becomes
///   `UPLOADED` with `uploaded_at` on the local clock, and its upload target is cleared.
/// - **What a failure is**: `UploadOutcome.failed` for good,
///   `UploadOutcome.retry` for now, `UploadOutcome.waitForConnection` for a connection newer than
///   this one, as `BlobControlFailure.retry` says for the grant. A target the host no longer knows
///   (`401`, `404`, `410`) is dropped, and the item asks for a new grant, at once.
/// - **What it writes** goes by compare-and-set from the state it last stored
///   (`TransferStore.update(_:from:preview:)`): an item that a permanent failure, a cancel or a
///   delete moved meanwhile is `UploadOutcome.gone`, and no further chunk is sent for it.
/// - **The session** is checked again before each chunk: once it is not usable, at a logout
///   or past the lock deadline, the upload stops by a `CancellationError`, with the grant and the
///   offset stored to resume after the next PIN.
/// - **Its progress** goes, as each offset is stored, to the continued task the upload runs in
///   (`TransferProgress.current`), which the system expires if it stalls. Android's uploader
///   reports none: its job's notification shows no progress.
///
/// Each call is one attempt; the back-off between attempts is the transfer runner's. No blob id,
/// URL, handle or token reaches a log: only codes and types do.
public final class ItemUploader: Sendable {
  /// Every transfer is `relay`.
  private static let transports: [BlobTransport] = [.relay]

  /// 8 MiB, a multiple of 256 KiB.
  static let chunkBytes: Int64 = 8 * 1024 * 1024

  /// How many times one attempt starts again with a new grant before it backs off.
  private static let maxNewGrants = 2

  /// The wait before the next attempt when nothing names one.
  static let retryAfterMs: Int64 = 2_000

  /// The wait before asking a host that timed out or disagreed where it stands.
  static let retrySoonMs: Int64 = 500

  private static let httpUnauthorized = 401
  private static let httpNotFound = 404
  private static let httpTimeout = 408
  private static let httpConflict = 409
  private static let httpGone = 410
  private static let httpTooManyRequests = 429
  private static let httpServerErrors = 500...599

  private let store: TransferStore
  private let grants: any BlobGrants
  private let uploads: any BlobUploads
  private let files: AttachmentFileStore
  private let session: any SessionUsableCheck
  private let whistles: any WhistleAttachmentsRepository
  private let whistleLanes: any WhistleBlobLanes
  private let clock: @Sendable () -> Int64
  private let log = NyxLog(.attachments)

  /// The uploader, stamping `uploaded_at` with the wall clock.
  public convenience init(
    store: TransferStore,
    grants: any BlobGrants,
    uploads: any BlobUploads,
    files: AttachmentFileStore,
    session: any SessionUsableCheck,
    whistles: any WhistleAttachmentsRepository,
    whistleLanes: any WhistleBlobLanes
  ) {
    let clock = SystemClock()
    self.init(
      store: store, grants: grants, uploads: uploads, files: files, session: session,
      whistles: whistles, whistleLanes: whistleLanes, clock: { clock.currentTimeMillis })
  }

  /// The uploader with `clock`, milliseconds since 1970, which tests set.
  init(
    store: TransferStore,
    grants: any BlobGrants,
    uploads: any BlobUploads,
    files: AttachmentFileStore,
    session: any SessionUsableCheck,
    whistles: any WhistleAttachmentsRepository,
    whistleLanes: any WhistleBlobLanes = NoWhistleBlobLanes(),
    clock: @escaping @Sendable () -> Int64
  ) {
    self.store = store
    self.grants = grants
    self.uploads = uploads
    self.files = files
    self.session = session
    self.whistles = whistles
    self.whistleLanes = whistleLanes
    self.clock = clock
  }

  /// Uploads `item`, an `ENCRYPTED` or `UPLOADING` row.
  ///
  /// - Throws: `CancellationError` when cancelled, or once the session is not usable; what the
  ///   store, the grants and the uploads throw.
  public func upload(_ item: AttachmentRecord) async throws -> UploadOutcome {
    guard let localFile = item.localFile else { return .failed(.localFile) }
    let file = try files.fileFor(localFile)
    let ciphertextSize = try NyxBlob.ciphertextSize(paddedSize: item.paddedSize)
    guard Self.isFile(file, ofSize: ciphertextSize) else { return .failed(.localFile) }
    // Deleted meanwhile, with its message and conversation: nothing left to send for it
    guard let conversationType = try await store.conversationTypeOf(item.messageId) else {
      if try await store.message(item.messageId) == nil {
        log.warning("Item's message is gone; nothing to upload")
        return .gone
      }
      // Failed for good: left ENCRYPTED, the re-arm would offer it again on every connection
      log.warning("Item's conversation type is unknown; not uploaded")
      return .failed(.notAccepted)
    }
    // The note to self of an account of one device never leaves it: no grant is asked for, no byte
    // is sent
    if try await store.staysLocal(item.messageId) {
      log.warning("Item belongs to the note to self; not uploaded")
      return .gone
    }
    if conversationType == .whistle, try await !takenByWhistle(item) {
      log.warning("Item not taken by the whistle thread's organisation")
      return .failed(.notAccepted)
    }
    // A whistle thread's blob goes by its own lane, over the account's link and Tor, never the
    // main account's
    let lane: UploadLane
    if try await store.laneOf(item.messageId) == .whistle {
      guard let whistle = try await whistleLanes.laneOf(conversationId: item.conversationId) else {
        // A chat waiting for a DID of this device: nothing is asked for it
        if try await store.waitsForOwnDid(conversation: item.conversationId) {
          return .waitForConnection
        }
        log.warning("Item's whistle thread has no blob lane; not uploaded")
        return .failed(.notAccepted)
      }
      lane = UploadLane(grants: whistle.grants, uploads: whistle.uploads, mailbox: whistle.mailbox)
    } else {
      lane = UploadLane(grants: grants, uploads: uploads)
    }
    let transports = Self.transports

    var current = item
    // A fresh grant starts at zero; anything stored asks the host where it stands first
    var queryFirst = true
    for _ in 0..<Self.maxNewGrants {
      let target = current.isIn(.uploading) ? UploadSession.decode(current.uploadUrl) : nil
      if target == nil {
        switch try await grant(lane, current, ciphertextSize, transports) {
        case .stored(let granted): current = granted
        case .refused(let outcome): return outcome
        }
        queryFirst = false
      }
      switch try await send(lane, current, file, ciphertextSize, queryFirst: queryFirst) {
      case .done(let outcome):
        return outcome
      case .newGrant(let forgotten):
        current = forgotten
        queryFirst = true
      }
    }
    return .retry(afterMs: Self.retryAfterMs)
  }

  /// The grants and the upload calls an item goes by: the main account's, or its whistle thread's.
  private struct UploadLane {
    let grants: any BlobGrants
    let uploads: any BlobUploads
    var mailbox = false
  }

  private enum Granted {
    case stored(AttachmentRecord)
    case refused(UploadOutcome)
  }

  private enum Sent {
    case done(UploadOutcome)
    /// The host forgot the target: the item is stored `ENCRYPTED` again, for a new grant.
    case newGrant(AttachmentRecord)
  }

  /// Whether `item`, of a whistle thread, is of a kind and a padded size the thread's organisation
  /// takes.
  private func takenByWhistle(_ item: AttachmentRecord) async throws -> Bool {
    guard let conversationId = try await store.message(item.messageId)?.conversationId else {
      return false
    }
    let support = try await whistles.support(conversationId: conversationId)
    guard case .supported = support,
      let kind = AttachmentKind.allCases.first(where: { KotlinText.equals($0.rawValue, item.kind) })
    else { return false }
    return support.accepts(kind, paddedSize: item.paddedSize)
  }

  private func grant(
    _ lane: UploadLane, _ item: AttachmentRecord, _ ciphertextSize: Int64,
    _ transports: [BlobTransport]
  ) async throws -> Granted {
    let grant: BlobUploadGrant
    switch try await lane.grants.requestUpload(
      ciphertextSize: ciphertextSize, transports: transports)
    {
    case .success(let value): grant = value
    case .failed(let failure): return .refused(outcomeOf(failure))
    }
    var granted = item
    granted.blobId = grant.blobId
    granted.uploadUrl = UploadSession.encode(grant.target, mailbox: lane.mailbox)
    granted.transferState = TransferState.uploading.rawValue
    granted.transferredBytes = 0
    guard try await store.update(granted, from: item.transferState) else { return .refused(.gone) }
    return .stored(granted)
  }

  /// Sends `item`'s object from where the host stands: the status query first when `queryFirst`.
  private func send(
    _ lane: UploadLane, _ item: AttachmentRecord, _ file: URL, _ ciphertextSize: Int64,
    queryFirst: Bool
  ) async throws -> Sent {
    guard let target = UploadSession.decode(item.uploadUrl) else {
      guard let forgotten = try await forgetTarget(item) else { return .done(.gone) }
      return .newGrant(forgotten)
    }
    var current = item
    var offset: Int64 = 0
    if queryFirst {
      switch try await lane.uploads.queryUpload(target: target, ciphertextSize: ciphertextSize) {
      case .complete: return .done(try await uploaded(lane, current, ciphertextSize))
      case .incomplete(let persistedBytes):
        offset = persistedBytes
        TransferProgress.current?.moved(item.id, offset, of: ciphertextSize)
      case .failed(let failure): return try await failedSend(current, failure)
      }
    }
    while offset < ciphertextSize {
      // A logout or the lock deadline stops it between chunks; what is stored resumes it
      guard session.checkSessionUsable() else { throw CancellationError() }
      let length = min(Self.chunkBytes, ciphertextSize - offset)
      switch try await lane.uploads.put(
        target: target, ciphertextSize: ciphertextSize, file: file, offset: offset, length: length)
      {
      case .complete:
        return .done(try await uploaded(lane, current, ciphertextSize))
      case .incomplete(let persistedBytes):
        offset = persistedBytes
        var next = current
        next.transferredBytes = offset
        guard try await store.update(next, from: current.transferState) else { return .done(.gone) }
        current = next
        TransferProgress.current?.moved(item.id, offset, of: ciphertextSize)
      case .failed(let failure):
        return try await failedSend(current, failure)
      }
    }
    // Every byte sent and still no completion: ask again where it stands, from the next attempt
    return .done(.retry(afterMs: Self.retryAfterMs))
  }

  private func uploaded(_ lane: UploadLane, _ item: AttachmentRecord, _ ciphertextSize: Int64)
    async throws -> UploadOutcome
  {
    var done = item
    done.transferState = TransferState.uploaded.rawValue
    done.transferredBytes = ciphertextSize
    done.uploadUrl = UploadSession.complete(mailbox: lane.mailbox)
    done.uploadedAt = clock()
    guard try await store.update(done, from: item.transferState) else { return .gone }
    TransferProgress.current?.moved(item.id, ciphertextSize, of: ciphertextSize)
    return .uploaded(done)
  }

  /// What a failed PUT or status query means for the item.
  private func failedSend(_ item: AttachmentRecord, _ failure: BlobHttpFailure) async throws
    -> Sent
  {
    switch failure {
    case .status(let code, let retryAfterSeconds):
      switch code {
      // The token or the session is gone: start again with a new grant
      case Self.httpUnauthorized, Self.httpNotFound, Self.httpGone:
        guard let forgotten = try await forgetTarget(item) else { return .done(.gone) }
        return .newGrant(forgotten)
      // Too slow, or an offset the host disagrees with: ask where it stands, next attempt
      case Self.httpTimeout, Self.httpConflict:
        return .done(.retry(afterMs: Self.retrySoonMs))
      case Self.httpTooManyRequests, Self.httpServerErrors:
        return .done(.retry(afterMs: Self.retryAfterMs(retryAfterSeconds)))
      default:
        log.warning("Upload refused by the host: \(code)")
        return .done(.failed(.uploadRefused))
      }
    case .network, .timeout, .tls, .malformed:
      return .done(.retry(afterMs: Self.retryAfterMs))
    case .localIo:
      return .done(.failed(.localFile))
    case .refused, .badRequest, .tooLarge:
      log.warning("Upload not sent: \(failure)")
      return .done(.failed(.uploadRefused))
    }
  }

  /// Drops the target the host no longer knows; the item goes back to `ENCRYPTED`. Nil when its
  /// row is gone.
  private func forgetTarget(_ item: AttachmentRecord) async throws -> AttachmentRecord? {
    var forgotten = item
    forgotten.transferState = TransferState.encrypted.rawValue
    forgotten.blobId = nil
    forgotten.uploadUrl = nil
    forgotten.transferredBytes = 0
    return try await store.update(forgotten, from: item.transferState) ? forgotten : nil
  }

  /// What a refused grant request means for the item.
  private func outcomeOf(_ failure: BlobControlFailure) -> UploadOutcome {
    switch failure.retry {
    case .nextConnection:
      return .waitForConnection
    case .later:
      if case .refused(_, let retryAfterSeconds) = failure {
        return .retry(afterMs: Self.retryAfterMs(retryAfterSeconds))
      }
      return .retry(afterMs: Self.retryAfterMs(nil))
    case .never:
      switch failure {
      case .featureMissing:
        return .failed(.attachmentsUnavailable)
      case .refused(let code, let retryAfterSeconds):
        switch code {
        case .rateLimited: return .failed(.dailyLimit, retryAfterSeconds: retryAfterSeconds)
        case .tooLarge: return .failed(.tooLarge)
        default: return .failed(.refused)
        }
      default:
        return .failed(.refused)
      }
    }
  }

  /// `seconds` in milliseconds when it is above zero, `retryAfterMs` otherwise. Past what a
  /// `Long` holds in milliseconds, it wraps as Kotlin's `it * 1_000` does.
  private static func retryAfterMs(_ seconds: Int64?) -> Int64 {
    guard let seconds, seconds > 0 else { return retryAfterMs }
    return seconds &* 1_000
  }

  /// Whether `file` is a regular file of exactly `size` bytes: Java's `isFile` and `length()`.
  private static func isFile(_ file: URL, ofSize size: Int64) -> Bool {
    guard
      let attributes = try? FileManager.default.attributesOfItem(
        atPath: file.path(percentEncoded: false)),
      attributes[.type] as? FileAttributeType == .typeRegular,
      let fileSize = (attributes[.size] as? NSNumber)?.int64Value
    else { return false }
    return fileSize == size
  }
}
