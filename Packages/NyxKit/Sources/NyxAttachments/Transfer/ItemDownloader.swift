import Foundation
import NyxBlobCrypto
import NyxDomain
import NyxFoundation
import NyxPersistence
import NyxProtocol
import os

/// The download of one received item (`docs/protocols/attachments.md`, "On the device"), for the
/// download job's pass (an item the user tapped) and for the automatic downloads.
///
/// - **What is never asked for**. An item whose blob this device
///   already found `EXPIRED` under another row, or `CORRUPT` under a row with the same descriptor
///   values, takes that state with no grant (`DownloadStore.heldCopy(_:)`). One whose blob is
///   `AVAILABLE` under another row gets a copy of that file, checked under its own descriptor: the
///   same blob id with another key or digest is `CORRUPT`. Each row keeps a file of its own, so
///   deleting one message never takes another's.
/// - **The grant**. Asked for over `[relay]`, for the descriptor's `ct_size`, on the
/// connection that is open: the request never dials. `gone` makes the item `EXPIRED`; nothing is
/// reported to the sender. A missing `blob/1`, on this connection or for good, waits for the next
/// connection: a receiver has no `FAILED`. Any other refusal is sorted by
/// `BlobControlFailure.retry`, and one for good leaves the item `REMOTE` again, for a tap to try
/// once more.
/// - **Grants kept**. The mediator grants an account at most 16 downloads of one blob over
///   the blob's lifetime, and charges `ct_size` to the day's download bytes for each, so an item's
///   grant is kept in memory and used again by its next attempt while it lasts: a relay token
///   until `grantReuseMarginMs` before its `valid_for` ends, as long as what the host served under it and the rest of the object
///   stay within `ct_size` + 8 MiB. A host that refuses it drops it. One run of an item asks for at
///   most `grantBudget` grants: then it stops, `REMOTE` again, and a tap starts a new run.
/// - **The GET**. From the start, or with `Range` from the end of the `.part` an earlier
///   attempt stored, appending to it. A host that refuses the grant it has (`401`, `403`, `404`,
///   `410`) gets a fresh one at once, a few times.
/// - **The checks**, made by `BlobVerifier` as the bytes land: what the `.part` holds is
///   checked again first; then each piece from the network before it is written, the header as soon
///   as it is there, each chunk under its expected final flag as its last byte lands, and the
///   transfer aborted the moment it would pass `ct_size`. The host's whole answer ending short of it
///   is a truncated object. At the end, the digest and the padding; then the `.part`, synced to the
///   device and exactly `ct_size` long, is renamed to the item's file, its first bytes are sniffed
///   for `sniffed_type` and the row becomes `AVAILABLE`.
///   Any check that fails makes the item `CORRUPT` and deletes its file.
/// - **What the `.part` holds** is always a prefix of what the checks took, in order: a write that
///   fails ends the writing of that GET there, and what it held in its buffer is never written
///   again. Each GET ends by flushing its writes; one that cannot, or a file whose length is not
///   what was checked, ends the attempt, and the next one checks the file again and resumes from
///   its end. The device, not the object: never `CORRUPT`.
/// - **The file** is named in the row before it is written, by a random local id.
/// - **What it writes** goes by compare-and-set from `DOWNLOADING` (`DownloadStore.update`): a row
///   deleted meanwhile is `DownloadOutcome.gone`, with its files deleted.
/// - **The session** is checked before anything, before the grant and before each GET: once
///   it is not usable the download stops by a `CancellationError`, with what landed kept for the
///   resume after the next PIN.
/// - **Its progress** goes, as each GET's bytes are stored, to the continued task the download
///   runs in (`TransferProgress.current`), which the system expires if it stalls. Android's
///   downloader reports none: its job's notification shows no progress.
///
/// One download per item at a time: a second call for an item already downloading waits for the
/// first and then finds it settled. Each call is one attempt; the back-off between attempts is its
/// caller's. No blob id, URL, handle, token, key or digest reaches a log: only codes and types do.
public final class ItemDownloader: Sendable {
  /// Every transfer is `relay`.
  private static let transports: [BlobTransport] = [.relay]

  /// Grants one attempt may ask for: the first, and fresh ones for a host that refused the one it
  /// had.
  static let maxGrants = 3

  /// Grants one run of an item may ask for, of the 16 the mediator gives an account for one blob
  /// over its lifetime; the rest are left to a tap.
  static let grantBudget = 12

  /// How long before its `valid_for` ends a kept grant is no longer used: a GET must start in
  /// time.
  static let grantReuseMarginMs: Int64 = 20_000

  /// What a relay token serves beyond `ct_size`.
  static let relayAllowanceSlackBytes: Int64 = 8 * 1024 * 1024

  /// GETs under one grant; a relay serves at most 8 MiB a range, so 100 MiB takes 13.
  static let maxGetsPerGrant = 32

  static let copyBufferBytes = 64 * 1024

  /// The wait before the next attempt when nothing names one.
  static let retryAfterMs: Int64 = 2_000

  private static let httpUnauthorized = 401
  private static let httpForbidden = 403
  private static let httpNotFound = 404
  private static let httpTimeout = 408
  private static let httpGone = 410
  private static let httpRangeNotSatisfiable = 416
  private static let httpTooManyRequests = 429
  private static let httpServerErrors = 500...599

  private let store: DownloadStore
  private let grants: any BlobGrants
  private let downloads: any BlobDownloads
  private let files: AttachmentFileStore
  private let session: any SessionUsableCheck
  private let openPart: @Sendable (URL, Bool) throws -> any PartFileOutput
  private let clock: @Sendable () -> Int64
  private let cipher: BlobCipher
  private let whistleLanes: any WhistleBlobLanes
  private let log = NyxLog(.attachments)

  /// One download per item at a time, in this process.
  private let locks = KeyedSerialExecutor<CodeUnitKey>()

  /// The grants and the GET an item is fetched by: the main account's, or its whistle thread's.
  private struct DownloadLane {
    let grants: any BlobGrants
    let downloads: any BlobDownloads
  }

  private struct State {
    /// The grant each item was last given, kept for its next GET while it lasts; by item id.
    var heldGrants: [CodeUnitKey: HeldGrant] = [:]
    /// The grants each item asked for in its current run; by item id.
    var grantsAsked: [CodeUnitKey: Int] = [:]
  }

  private let state = OSAllocatedUnfairLock(initialState: State())

  /// The downloader, keeping grants by the monotonic clock: a grant's validity runs from when it
  /// came, whatever the wall clock does meanwhile.
  public convenience init(
    store: DownloadStore,
    grants: any BlobGrants,
    downloads: any BlobDownloads,
    files: AttachmentFileStore,
    session: any SessionUsableCheck,
    whistleLanes: any WhistleBlobLanes,
    cipher: BlobCipher = BlobCipher()
  ) {
    let origin = ContinuousClock.now
    self.init(
      store: store, grants: grants, downloads: downloads, files: files, session: session,
      whistleLanes: whistleLanes, openPart: Self.openPartFile,
      clock: { origin.duration(to: .now).wholeMilliseconds }, cipher: cipher)
  }

  /// The downloader with `openPart`, which opens the `.part`, appending when told to, and lets a
  /// test make the device fail; and `clock`, the milliseconds grants are kept by.
  init(
    store: DownloadStore,
    grants: any BlobGrants,
    downloads: any BlobDownloads,
    files: AttachmentFileStore,
    session: any SessionUsableCheck,
    whistleLanes: any WhistleBlobLanes = NoWhistleBlobLanes(),
    openPart: @escaping @Sendable (URL, Bool) throws -> any PartFileOutput = ItemDownloader
      .openPartFile,
    clock: @escaping @Sendable () -> Int64,
    cipher: BlobCipher = BlobCipher()
  ) {
    self.store = store
    self.grants = grants
    self.downloads = downloads
    self.files = files
    self.session = session
    self.openPart = openPart
    self.clock = clock
    self.cipher = cipher
    self.whistleLanes = whistleLanes
  }

  /// Downloads `itemId`, a `DOWNLOADING` row.
  ///
  /// - Throws: `CancellationError` when cancelled, or once the session is not usable; what the
  ///   store, the grants, the downloads and opening the `.part` throw.
  public func download(_ itemId: String) async throws -> DownloadOutcome {
    try await locks.run(CodeUnitKey(itemId)) { try await downloadLocked(itemId) }
  }

  private func downloadLocked(_ itemId: String) async throws -> DownloadOutcome {
    try ensureSession()
    guard let item = try await store.item(itemId), item.isIn(.downloading) else { return .gone }
    guard let origin = try await store.origin(item.messageId) else { return .gone }
    // A whistle thread's blob is fetched by its own lane, over the account's link and Tor, never
    // the main account's
    let lane: DownloadLane?
    if origin.lane == .whistle {
      if let whistle = try await whistleLanes.laneOf(conversationId: item.conversationId) {
        lane = DownloadLane(grants: whistle.grants, downloads: whistle.downloads)
      } else if origin.waits {
        // A chat waiting for a DID of this device: nothing is asked for it
        lane = nil
      } else {
        log.warning("Item's whistle thread has no blob lane; not downloaded")
        return try await stop(item)
      }
    } else {
      lane = DownloadLane(grants: grants, downloads: downloads)
    }
    if item.blobId == nil || item.blobKey == nil || item.digest == nil {
      return try await settle(item, .corrupt)
    }

    let held = try await store.heldCopy(item)
    if let held, !held.isIn(.available), let state = held.storedTransferState {
      return try await settle(item, state)
    }
    guard let named = try await named(item) else { return .gone }
    if let heldName = held?.localFile {
      let heldFile = try files.fileFor(heldName)
      if Self.isFile(heldFile) { return try await copy(named, heldFile) }
    }
    guard let lane else { return .waitForConnection }
    return try await fetch(lane, named)
  }

  /// `item` with a file named in its row, which it gets now if it has none; nil when its row is
  /// gone.
  private func named(_ item: AttachmentRecord) async throws -> AttachmentRecord? {
    if item.localFile != nil { return item }
    var named = item
    named.localFile = files.newLocalFileName()
    return try await store.update(named, from: .downloading) ? named : nil
  }

  /// Makes `item` a checked copy of `source`, the file of another row of the same blob.
  private func copy(_ item: AttachmentRecord, _ source: URL) async throws -> DownloadOutcome {
    guard let verifier = verifierFor(item), let localFile = item.localFile else {
      return try await settle(item, .corrupt)
    }
    let finished = try files.fileFor(localFile)
    let part = try files.partialFileFor(localFile)
    do {
      Self.delete(finished)
      try Self.makeParent(of: part)
      let input = try FileHandle(forReadingFrom: source)
      defer { try? input.close() }
      let sink = VerifyingSink(verifier, try openPart(part, false), log: log)
      defer { sink.close() }
      let reader = FileByteSource(input)
      var buffer = [UInt8](repeating: 0, count: Self.copyBufferBytes)
      while true {
        let read = try buffer.withUnsafeMutableBytes { try reader.read(into: $0) }
        if read <= 0 { break }
        try buffer.withUnsafeBytes {
          try sink.write(UnsafeRawBufferPointer(rebasing: $0[0..<read]))
        }
      }
      if !sink.flushToFile() { throw PartWriteError() }
      try verifier.finish()
    } catch is VerificationFailedError {
      return try await settle(item, .corrupt)
    } catch is BlobFormatError {
      return try await settle(item, .corrupt)
    } catch {
      // The device, not the object: try again later. The type only.
      log.warning("Copying a held attachment failed: \(errorTypeName(error))")
      return .retry(afterMs: Self.retryAfterMs)
    }
    return try await complete(item, part)
  }

  /// Fetches `item`'s object from the host, from what its `.part` already holds.
  private func fetch(_ lane: DownloadLane, _ item: AttachmentRecord) async throws
    -> DownloadOutcome
  {
    guard let blobId = item.blobId, let localFile = item.localFile else {
      return try await settle(item, .corrupt)
    }
    let ciphertextSize = try NyxBlob.ciphertextSize(paddedSize: item.paddedSize)
    let part = try files.partialFileFor(localFile)
    guard let verifier = verifierFor(item) else { return try await settle(item, .corrupt) }
    do {
      try resumeFrom(item, part, verifier)
    } catch is BlobFormatError {
      return try await settle(item, .corrupt)
    } catch {
      log.warning("Reading a partial download failed: \(errorTypeName(error))")
      return .retry(afterMs: Self.retryAfterMs)
    }

    let key = CodeUnitKey(item.id)
    var current = item
    var grantsLeft = Self.maxGrants
    grants: while verifier.received < ciphertextSize {
      try ensureSession()
      let held: HeldGrant
      if let reusable = reusableGrant(key, ciphertextSize - verifier.received) {
        held = reusable
      } else {
        if grantsLeft == 0 { return .retry(afterMs: Self.retryAfterMs) }
        grantsLeft -= 1
        if !takeFromBudget(key) {
          log.warning("Download stopped: its grants were spent")
          return try await stop(current)
        }
        switch try await lane.grants.requestDownload(
          blobId: blobId, ciphertextSize: ciphertextSize,
          transports: Self.transports)
        {
        case .success(let grant):
          held = HeldGrant(grant, issuedAt: clock())
          state.withLock { $0.heldGrants[key] = held }
        case .failed(let failure):
          // A grant that was never asked for does not count against the item's
          if case .notSent = failure { returnToBudget(key) }
          return try await refused(current, failure)
        }
      }
      var gets = 0
      while verifier.received < ciphertextSize {
        try ensureSession()
        if gets == Self.maxGetsPerGrant { return .retry(afterMs: Self.retryAfterMs) }
        gets += 1
        let offset = verifier.received
        try Self.makeParent(of: part)
        let sink = VerifyingSink(verifier, try openPart(part, true), log: log)
        let result: BlobGetResult
        do {
          result = try await lane.downloads.get(
            target: held.grant.target, blobId: blobId, ciphertextSize: ciphertextSize,
            offset: offset, sink: sink)
        } catch {
          // Cancelled, or what nobody expected: what landed goes to the part as far as it can,
          // for the next attempt to check
          sink.closeQuietly()
          throw error
        }
        held.serve(verifier.received - offset)
        if sink.failure != nil {
          sink.closeQuietly()
          return try await settle(current, .corrupt)
        }
        // Every byte checked is in the part, or this attempt ends and the next one goes by the
        // file
        if !(sink.flushToFile() && Self.length(of: part) == verifier.received) {
          log.warning("A download's part does not hold what landed")
          return .retry(afterMs: Self.retryAfterMs)
        }
        guard let progressed = try await progressed(current, verifier.received) else {
          return try await gone(current)
        }
        current = progressed
        TransferProgress.current?.moved(item.id, verifier.received, of: ciphertextSize)
        switch result {
        case .received(let bytes):
          // The host's whole answer ended short of the object, or it ended a range with nothing
          let endedShort = offset == 0 || bytes == 0
          if verifier.received < ciphertextSize && endedShort {
            return try await settle(current, .corrupt)
          }
        case .failed(let failure):
          switch afterFailedGet(failure) {
          case .newGrant:
            state.withLock { state in
              if state.heldGrants[key] === held { state.heldGrants[key] = nil }
            }
            continue grants
          case .corrupt:
            return try await settle(current, .corrupt)
          case .stopped:
            return try await stop(current)
          case .retry:
            var retryAfterSeconds: Int64?
            if case .status(_, let seconds) = failure { retryAfterSeconds = seconds }
            return .retry(afterMs: Self.retryAfterMs(retryAfterSeconds))
          }
        }
      }
    }

    do {
      try verifier.finish()
    } catch is BlobFormatError {
      return try await settle(current, .corrupt)
    }
    return try await complete(current, part)
  }

  /// Feeds `verifier` what `part` holds. A finished file whose row write never landed, with no
  /// part beside it, becomes the part again and is checked like one.
  private func resumeFrom(_ item: AttachmentRecord, _ part: URL, _ verifier: BlobVerifier) throws {
    guard let localFile = item.localFile else { return }
    let finished = try files.fileFor(localFile)
    if Self.exists(finished) {
      if Self.exists(part) {
        Self.delete(finished)
      } else {
        _ = Self.rename(finished, to: part)
      }
    }
    guard Self.isFile(part) else { return }
    let input = try FileHandle(forReadingFrom: part)
    defer { try? input.close() }
    let reader = FileByteSource(input)
    var buffer = [UInt8](repeating: 0, count: Self.copyBufferBytes)
    while true {
      let read = try buffer.withUnsafeMutableBytes { try reader.read(into: $0) }
      if read <= 0 { break }
      try buffer.withUnsafeBytes {
        try verifier.update(UnsafeRawBufferPointer(rebasing: $0[0..<read]))
      }
    }
  }

  /// Renames `part`, once it is on the device and exactly the object's length, to `item`'s file,
  /// sniffs the object's first bytes, and stores the item `AVAILABLE`. A part that is not, or a
  /// sync or a rename that fails, leaves it to the next attempt, which checks the part again.
  private func complete(_ item: AttachmentRecord, _ part: URL) async throws -> DownloadOutcome {
    guard let localFile = item.localFile else { return try await settle(item, .corrupt) }
    let finished = try files.fileFor(localFile)
    let ciphertextSize = try NyxBlob.ciphertextSize(paddedSize: item.paddedSize)
    let renamed: Bool
    do {
      // The bytes reach the device before a name or a row says they are there
      let output = try openPart(part, true)
      defer { output.close() }
      try output.synchronize()
      renamed = Self.length(of: part) == ciphertextSize && Self.rename(part, to: finished)
    } catch {
      log.warning("Storing a download failed: \(errorTypeName(error))")
      renamed = false
    }
    if !renamed { return .retry(afterMs: Self.retryAfterMs) }
    let sniffed = sniff(finished, item)
    var available = item
    available.transferState = TransferState.available.rawValue
    available.transferredBytes = ciphertextSize
    available.sniffedType = sniffed ?? item.sniffedType
    guard try await store.update(available, from: .downloading) else { return try await gone(item) }
    forget(CodeUnitKey(item.id))
    return .settled(.available)
  }

  /// What the object's first bytes are, from its first chunk once the whole object is
  /// verified, so the bubble can hold them against the claimed type. The sniffer reads headers
  /// only and decodes nothing, so this is safe on peer bytes in this process. Nil, leaving the
  /// column as it was, when the chunk does not open or the file cannot be read, which the next
  /// open of the item reports on its own.
  private func sniff(_ file: URL, _ item: AttachmentRecord) -> String? {
    if item.size == 0 { return SniffedType.unknown.mediaType }
    guard let key = item.blobKey, let handle = try? FileHandle(forReadingFrom: file) else {
      return nil
    }
    defer { try? handle.close() }
    guard
      var head = try? cipher.openChunkReader(
        source: FileRandomAccess(handle), key: key, size: item.size, paddedSize: item.paddedSize
      ).readChunk(0)
    else { return nil }
    var bytes = [UInt8](head.prefix(MediaSniffer.headSize))
    defer {
      head.wipe()
      bytes.withUnsafeMutableBytes { buffer in
        if let base = buffer.baseAddress { _ = memset_s(base, buffer.count, 0, buffer.count) }
      }
    }
    return MediaSniffer.sniff(bytes).mediaType
  }

  /// Ends `item` in `state` for good, with its files deleted first, so a row that does not hold a
  /// verified object never names one.
  private func settle(_ item: AttachmentRecord, _ settled: TransferState) async throws
    -> DownloadOutcome
  {
    forget(CodeUnitKey(item.id))
    deleteFiles(item)
    var ended = item
    ended.transferState = settled.rawValue
    ended.localFile = nil
    ended.transferredBytes = 0
    guard try await store.update(ended, from: .downloading) else { return .gone }
    // The state only: never the blob or the item
    log.debug("Attachment download ended \(settled.rawValue)")
    return .settled(settled)
  }

  /// Leaves `item` `REMOTE` again after a refusal for good, with what landed kept for a later tap.
  private func stop(_ item: AttachmentRecord) async throws -> DownloadOutcome {
    forget(CodeUnitKey(item.id))
    var remote = item
    remote.transferState = TransferState.remote.rawValue
    guard try await store.update(remote, from: .downloading) else { return try await gone(item) }
    return .stopped
  }

  /// The row is gone, or no longer this download's: its files go when the row did.
  private func gone(_ item: AttachmentRecord) async throws -> DownloadOutcome {
    forget(CodeUnitKey(item.id))
    if try await store.item(item.id) == nil { deleteFiles(item) }
    return .gone
  }

  /// Stores how much of the object has landed; nil when the row is gone or no longer this
  /// download's.
  private func progressed(_ item: AttachmentRecord, _ received: Int64) async throws
    -> AttachmentRecord?
  {
    if received == item.transferredBytes {
      return try await store.item(item.id)?.isIn(.downloading) == true ? item : nil
    }
    var next = item
    next.transferredBytes = received
    return try await store.update(next, from: .downloading) ? next : nil
  }

  private func deleteFiles(_ item: AttachmentRecord) {
    guard let name = item.localFile else { return }
    if let file = try? files.fileFor(name) { Self.delete(file) }
    if let part = try? files.partialFileFor(name) { Self.delete(part) }
  }

  /// `key`'s kept grant, when it still covers a GET of the `remaining` bytes now: a relay token
  /// that is still valid and whose bytes allowance (`ct_size` + 8 MiB) holds them. One that
  /// does not is dropped.
  private func reusableGrant(_ key: CodeUnitKey, _ remaining: Int64) -> HeldGrant? {
    let now = clock()
    return state.withLock { state in
      guard let held = state.heldGrants[key] else { return nil }
      let age = now &- held.issuedAt
      let inTime =
        age >= 0 && age < (held.grant.validForSeconds &* 1_000) &- Self.grantReuseMarginMs
      let inAllowance =
        held.served &+ remaining <= held.grant.ciphertextSize &+ Self.relayAllowanceSlackBytes
      if inTime && inAllowance { return held }
      state.heldGrants[key] = nil
      return nil
    }
  }

  /// Counts a grant `key` is about to ask for; false, counting nothing, once its run spent
  /// `grantBudget`.
  private func takeFromBudget(_ key: CodeUnitKey) -> Bool {
    state.withLock { state in
      let count = state.grantsAsked[key] ?? 0
      let taken = count < Self.grantBudget
      state.grantsAsked[key] = taken ? count + 1 : count
      return taken
    }
  }

  /// Gives back the grant `takeFromBudget(_:)` counted.
  private func returnToBudget(_ key: CodeUnitKey) {
    state.withLock { state in
      state.grantsAsked[key] = state.grantsAsked[key].map { $0 - 1 }
    }
  }

  /// `key`'s run ended: its kept grant and its count go.
  private func forget(_ key: CodeUnitKey) {
    state.withLock { state in
      state.heldGrants[key] = nil
      state.grantsAsked[key] = nil
    }
  }

  /// What a refused grant request means for the item.
  private func refused(_ item: AttachmentRecord, _ failure: BlobControlFailure) async throws
    -> DownloadOutcome
  {
    if case .refused(.gone, _) = failure { return try await settle(item, .expired) }
    // A receiver has no FAILED: without blob/1 it waits, whether or not this is the second
    // connection without it
    if case .featureMissing = failure { return .waitForConnection }
    switch failure.retry {
    case .nextConnection:
      return .waitForConnection
    case .later:
      var retryAfterSeconds: Int64?
      if case .refused(_, let seconds) = failure { retryAfterSeconds = seconds }
      return .retry(afterMs: Self.retryAfterMs(retryAfterSeconds))
    case .never:
      log.warning("Download grant refused for good: \(failure)")
      return try await stop(item)
    }
  }

  private enum GetFailure {
    case newGrant
    case corrupt
    case stopped
    case retry
  }

  /// What a failed GET means for the item.
  private func afterFailedGet(_ failure: BlobHttpFailure) -> GetFailure {
    switch failure {
    case .status(let code, _):
      switch code {
      // The signed URL or the token is past its time, or the session is gone: a fresh grant says
      // whether the blob is still there
      case Self.httpUnauthorized, Self.httpForbidden, Self.httpNotFound, Self.httpGone:
        return .newGrant
      // The object ends before the offset asked for: shorter than its ct_size
      case Self.httpRangeNotSatisfiable:
        return .corrupt
      case Self.httpTimeout, Self.httpTooManyRequests, Self.httpServerErrors:
        return .retry
      default:
        log.warning("Download refused by the host: \(code)")
        return .stopped
      }
    // Cut off as longer than the object
    case .tooLarge:
      return .corrupt
    case .network, .timeout, .tls, .malformed, .localIo:
      return .retry
    case .refused, .badRequest:
      log.warning("Download not sent: \(failure)")
      return .stopped
    }
  }

  /// A verifier for `item`'s descriptor values, or nil when the format cannot hold them.
  private func verifierFor(_ item: AttachmentRecord) -> BlobVerifier? {
    guard let key = item.blobKey, let digest = item.digest else { return nil }
    return try? BlobVerifier(key: key, size: item.size, paddedSize: item.paddedSize, digest: digest)
  }

  private func ensureSession() throws {
    // A logout or the lock deadline stops it; what landed resumes it after the next PIN
    guard session.checkSessionUsable() else { throw CancellationError() }
  }

  /// `seconds` in milliseconds when it is above zero, `retryAfterMs` otherwise; wrapping as
  /// Kotlin's `it * 1_000` does.
  private static func retryAfterMs(_ seconds: Int64?) -> Int64 {
    guard let seconds, seconds > 0 else { return retryAfterMs }
    return seconds &* 1_000
  }

  // MARK: - Files

  /// Opens `file` for writing as Java's `FileOutputStream(file, append)` does: created when it is
  /// missing, emptied first unless `append`, written at its end.
  static func openPartFile(_ file: URL, _ append: Bool) throws -> any PartFileOutput {
    let path = file.path(percentEncoded: false)
    let flags = O_WRONLY | O_CREAT | (append ? O_APPEND : O_TRUNC)
    let descriptor = open(path, flags, 0o600)
    guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    return HandlePartFileOutput(FileHandle(fileDescriptor: descriptor, closeOnDealloc: true))
  }

  private static func makeParent(of file: URL) throws {
    try FileManager.default.createDirectory(
      at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
  }

  private static func exists(_ file: URL) -> Bool {
    FileManager.default.fileExists(atPath: file.path(percentEncoded: false))
  }

  /// Whether `file` is a regular file: Java's `File.isFile`.
  private static func isFile(_ file: URL) -> Bool {
    var isDirectory: ObjCBool = false
    return FileManager.default.fileExists(
      atPath: file.path(percentEncoded: false), isDirectory: &isDirectory) && !isDirectory.boolValue
  }

  /// `file`'s length, 0 when it is missing: Java's `File.length()`.
  private static func length(of file: URL) -> Int64 {
    let attributes = try? FileManager.default.attributesOfItem(
      atPath: file.path(percentEncoded: false))
    return (attributes?[.size] as? NSNumber)?.int64Value ?? 0
  }

  /// Deletes `file` if it is there: Java's `File.delete()`, which reports nothing.
  private static func delete(_ file: URL) {
    try? FileManager.default.removeItem(at: file)
  }

  /// Java's `File.renameTo`: `rename(2)`, which replaces a file already at `destination`.
  private static func rename(_ source: URL, to destination: URL) -> Bool {
    Foundation.rename(
      source.path(percentEncoded: false), destination.path(percentEncoded: false)) == 0
  }
}
