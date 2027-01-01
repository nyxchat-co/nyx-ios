import Foundation
import NyxBlobCrypto
import NyxDomain
import NyxFoundation
import NyxPersistence
import NyxProtocol
import os

/// What the transfer layer asks of the automatic downloads: `AutoDownloads`, or a test's fake.
protocol AutoDownloadsControl: Sendable {
  func enqueue(_ messageId: String)
  func resumeAfterPin() async throws
  func stop()
  func leaveToTap(_ itemId: String)
  func retryWaiting()
}

extension AutoDownloads: AutoDownloadsControl {}

/// What the transfer layer asks of the deletes of fetched whistle blobs: `WhistleBlobDeletes`, or a
/// test's fake.
protocol BlobDeletesWaking: Sendable {
  func wake()
}

extension WhistleBlobDeletes: BlobDeletesWaking {}

/// The transfer layer (`docs/protocols/attachments.md`, "On the device"): it hands the queue to the
/// transfer jobs and to the automatic downloads, and follows the session, while they do the work
/// (`TransferJob`, `TransferRunner`, `AutoDownloads`).
///
/// - **Sending.** `enqueueSend(messageId:)` asks the scheduler for the preparation and the upload,
///   while the app is visible, as the user sends; a pass of the same phase that runs already takes
///   the message instead (`TransferRunner.offerWork(_:)`). The jobs carry no identifier: each pass
///   reads its queue from SQLCipher. A preparation that ends hands what it prepared to the upload
///   (`afterPreparation()`): to the upload pass still running, or to a new upload job.
/// - **After the PIN.** A job the system started in a process with no session ended without doing
///   anything; `rescheduleAfterPin()` hands the platform what is left. A job that ended waiting for
///   a socket or for its background time (`rescheduleLater()`) is rescheduled at the next
///   authenticated connection or the next return to the foreground, while the session is usable.
///   A watchdog (`TransferWatchdog`) covers what neither event follows (a connection that
///   authenticated before the job armed the flag, a job the platform refused with the app and the
///   socket both up): while the flag is armed and the app is visible, the socket authenticated and
///   the session usable, it reschedules after 5 s, then after twice as long each time the flag is
///   armed again, up to 60 s. A real trigger (a connection, a foreground start), a send, a cancel
///   and the PIN start it again at 5 s; `rescheduleLater()` does not, so a pass that keeps ending
///   waiting is retried ever more slowly. A job that ended asking the platform to retry it
///   (`rescheduleOnNextEvent()`) leaves the watchdog asleep: the platform's back-off is the delay,
///   and a connection or a foreground start still reschedules it. In the background, with the
///   socket down or with no usable session, it does nothing, and the lock and the logout clear it.
///   Nothing here dials.
/// - **The stale sweep**, at `rescheduleAfterPin()` once the session is usable: the
///   attachment files no row references and no voice draft holds go, at the first PIN of the
///   process and the first after each lock, and the `FAILED` messages whose blobs are past their
///   replay window are marked expired before sending. `tmp/` is the start's and the lock's to
///   empty.
/// - **The app lock**: `stopForLock()` stops every pass in
///   flight (a chunk in flight is aborted; the grant and the persisted offset resume it after the
///   PIN), cancels the jobs, stops the preparation and the automatic downloads;
///   `cleanUpAfterLock()` empties `tmp/` and arms the next PIN's sweep, reading no row. A logout
///   stops them the same way and empties `tmp/` and the export directory (`stopAtLogout()`); the
///   PIN empties the export directory as well (`rescheduleAfterPin()`).
/// - **Outbox replays and resends**. `replayOf(messageId:)` tells the outbox what a replay
///   needs: a job, scheduled only while the app is visible, for an item still to prepare or upload.
///   `resend(_:)` takes each item back to its first incomplete step while every blob is within
///   `uploaded_at + R − 1 day` by the local clock; past it, the message stays `FAILED`, its items
///   expired before sending, and `resendAsNew(_:)` puts a new message in its place, its items
///   encrypted again from this device's own copies under new keys and uploaded anew.
/// - **Cancel** (`cancel(messageId:)`) deletes the blobs the message uploaded, then its rows, then
///   its files. It is the only early deletion of a blob in a direct or group conversation,
///   for a message still `SENDING` or `FAILED`; a message sent or received keeps its blob on the
///   mediator until it expires, whoever fetched it.
/// - **Receiving.** `onDescriptorStored(messageId:)` hands a stored descriptor's message to the
///   automatic downloads, which only record it; a tap (`download(attachmentId:)`) goes to the
///   download job, as an upload does. After the PIN both resume what the lock stopped. The control
///   on the ring (`stopDownload(attachmentId:)`) ends a download, tapped or automatic, keeping what
///   landed for a later tap.
/// - **Failures told** (`sendFailures`): the reasons `TransferFailures` records, as the bubbles
///   say them, for the chat on screen.
/// - **A whistle source's fetched blobs** are deleted by `WhistleBlobDeletes`, which
///   the PIN wakes for what a lock or a process death left owed.
///
/// Built after a PIN only: by the PIN's reschedule, a send, a resend, an outbox replay, a stored
/// descriptor, a tap, the lock's cleanup, or a job past its session check. It follows the
/// connections and the foreground starts, and keeps the watchdog, in tasks of its own until it is
/// released.
public final class TransferManager: AttachmentTransferRepository, TransferJobHandOff, Sendable {
  /// The states of a received item a tap can download: not yet, or not finished.
  static let downloadableStates: [TransferState] = [.remote, .downloading]

  /// The statuses a message can be cancelled in: on its way, failed, or scheduled and not yet sent.
  static let cancellableStatuses = [
    MessageStatus.sending.rawValue, MessageStatus.failed.rawValue, MessageStatus.scheduled.rawValue,
  ]

  private let scheduler: any TransferScheduler
  private let runner: @Sendable () throws -> TransferRunner
  private let store: @Sendable () throws -> TransferStore
  private let downloads: @Sendable () throws -> DownloadStore
  private let autoDownloads: @Sendable () throws -> any AutoDownloadsControl
  private let tapped: TappedDownloads
  private let grants: @Sendable () throws -> any BlobGrants
  private let blobDeletes: @Sendable () throws -> any BlobDeletesWaking
  private let files: AttachmentFileStore
  private let exports: any ExportDirectoryCleanup
  private let sources: any AttachmentSources
  private let failures: TransferFailures
  private let session: any SessionUsableCheck
  private let clock: @Sendable () -> Int64
  private let visible: @Sendable () -> Bool
  private let connected: @Sendable () -> Bool
  private let whistleTransfers: @Sendable () throws -> any WhistleTransferDriver
  private let whistleLanes: @Sendable () throws -> any WhistleBlobLanes
  private let log: NyxLog

  /// A job ended waiting for a socket or its background time, and nothing has rescheduled it
  /// since.
  private let waiting = OSAllocatedUnfairLock(initialState: false)

  private let watchdog: TransferWatchdog

  /// The task that follows the triggers.
  private let following = OSAllocatedUnfairLock<Task<Void, Never>?>(initialState: nil)

  /// The task that follows the levels.
  private let lowering = OSAllocatedUnfairLock<Task<Void, Never>?>(initialState: nil)

  /// The task that runs the watchdog.
  private let watching = OSAllocatedUnfairLock<Task<Void, Never>?>(initialState: nil)

  /// The transfer layer, rescheduling at each new authenticated connection of
  /// `webSocketRepository` and each return to the foreground of `foregroundStarts`, with the local
  /// clock, as `uploaded_at` is.
  public convenience init(
    scheduler: any TransferScheduler,
    runner: @escaping @Sendable () throws -> TransferRunner,
    store: @escaping @Sendable () throws -> TransferStore,
    downloads: @escaping @Sendable () throws -> DownloadStore,
    autoDownloads: @escaping @Sendable () throws -> AutoDownloads,
    tapped: TappedDownloads,
    grants: @escaping @Sendable () throws -> any BlobGrants,
    blobDeletes: @escaping @Sendable () throws -> WhistleBlobDeletes,
    files: AttachmentFileStore,
    exports: any ExportDirectoryCleanup,
    sources: any AttachmentSources,
    failures: TransferFailures,
    session: any SessionUsableCheck,
    webSocketRepository: any WebSocketRepository,
    foregroundStarts: any AppVisibility,
    levels: AsyncStream<Bool>,
    whistleTransfers: @escaping @Sendable () throws -> any WhistleTransferDriver,
    whistleLanes: @escaping @Sendable () throws -> any WhistleBlobLanes
  ) {
    self.init(
      scheduler: scheduler, runner: runner, store: store, downloads: downloads,
      autoDownloads: { try autoDownloads() }, tapped: tapped, grants: grants,
      blobDeletes: { try blobDeletes() }, files: files, exports: exports, sources: sources,
      failures: failures, session: session,
      // Each new authenticated connection, and each return to the foreground
      triggers: Self.merge(
        newConnections(webSocketRepository.observeIsConnected()), foregroundStarts.starts),
      clock: { SystemClock().currentTimeMillis },
      visible: { foregroundStarts.isVisible() },
      connected: { webSocketRepository.isConnected }, watchdogClock: ContinuousClock(),
      levels: levels,
      whistleTransfers: whistleTransfers, whistleLanes: whistleLanes)
  }

  /// The transfer layer with `triggers`, each a moment to reschedule what waits, `clock`, the
  /// local time in milliseconds, `visible`, whether the app is visible now, `connected`, whether
  /// the socket is authenticated, and `watchdogClock`, the one the watchdog's delays run on.
  init(
    scheduler: any TransferScheduler,
    runner: @escaping @Sendable () throws -> TransferRunner,
    store: @escaping @Sendable () throws -> TransferStore,
    downloads: @escaping @Sendable () throws -> DownloadStore,
    autoDownloads: @escaping @Sendable () throws -> any AutoDownloadsControl,
    tapped: TappedDownloads,
    grants: @escaping @Sendable () throws -> any BlobGrants,
    blobDeletes: @escaping @Sendable () throws -> any BlobDeletesWaking,
    files: AttachmentFileStore,
    exports: any ExportDirectoryCleanup,
    sources: any AttachmentSources,
    failures: TransferFailures,
    session: any SessionUsableCheck,
    triggers: AsyncStream<Void>,
    clock: @escaping @Sendable () -> Int64,
    visible: @escaping @Sendable () -> Bool,
    connected: @escaping @Sendable () -> Bool,
    watchdogClock: any Clock<Duration>,
    levels: AsyncStream<Bool> = AsyncStream { $0.finish() },
    whistleTransfers: @escaping @Sendable () throws -> any WhistleTransferDriver = {
      NoWhistleTransfers()
    },
    whistleLanes: @escaping @Sendable () throws -> any WhistleBlobLanes = {
      NoWhistleBlobLanes()
    },
    log: NyxLog = NyxLog(.attachments)
  ) {
    self.scheduler = scheduler
    self.runner = runner
    self.store = store
    self.downloads = downloads
    self.autoDownloads = autoDownloads
    self.tapped = tapped
    self.grants = grants
    self.blobDeletes = blobDeletes
    self.files = files
    self.exports = exports
    self.sources = sources
    self.failures = failures
    self.session = session
    self.clock = clock
    self.visible = visible
    self.connected = connected
    self.watchdog = TransferWatchdog(clock: watchdogClock)
    self.whistleTransfers = whistleTransfers
    self.whistleLanes = whistleLanes
    self.log = log
    let follow = Task { [weak self] in
      guard !Task.isCancelled else { return }
      for await _ in triggers {
        guard let self else { return }
        if await !self.onTrigger() { return }
      }
    }
    following.withLock { $0 = follow }
    let lowered = Task { [weak self] in
      var wasMaximum = false
      for await atMaximum in levels {
        defer { wasMaximum = atMaximum }
        guard wasMaximum, !atMaximum, let self else { continue }
        // What waited for a DID of this device is the main account's again, with nothing else to
        // say so
        arm()
        // What the automatic downloads left waiting, a chat with no DID here, is looked at again
        (try? autoDownloads())?.retryWaiting()
        if await !onTrigger() { return }
      }
    }
    lowering.withLock { $0 = lowered }
    let watch = Task { [weak self, watchdog] in
      guard !Task.isCancelled else { return }
      await watchdog.run(
        isParked: { self?.waiting.withLock { $0 } ?? false },
        claim: { self?.claimForWatchdog() ?? false },
        reschedule: { await self?.rescheduleForWatchdog() })
    }
    watching.withLock { $0 = watch }
  }

  deinit {
    following.withLock { $0 }?.cancel()
    lowering.withLock { $0 }?.cancel()
    watching.withLock { $0 }?.cancel()
  }

  public var sendFailures: AsyncStream<[String: AttachmentSendFailure]> {
    let recorded = failures.observeRecorded()
    return AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
      let forwarding = Task {
        var last: [CodeUnitKey: AttachmentSendFailure]?
        for await failures in recorded {
          let told = Self.toldOf(failures)
          let keyed = Dictionary(
            told.map { (CodeUnitKey($0.key), $0.value) }, uniquingKeysWith: { first, _ in first })
          if keyed == last { continue }
          last = keyed
          continuation.yield(told)
        }
        continuation.finish()
      }
      continuation.onTermination = { _ in forwarding.cancel() }
    }
  }

  /// A connection or a foreground start: what waits is rescheduled, while the session is usable.
  ///
  /// - Returns: false once the follower is cancelled.
  private func onTrigger() async -> Bool {
    watchdog.restart()
    guard waiting.withLock({ $0 }), session.checkSessionUsable() else { return true }
    waiting.withLock { $0 = false }
    do {
      try await handToPlatform()
    } catch is CancellationError {
      return false
    } catch {
      // The type only
      log.error("Transfers not rescheduled: \(errorTypeName(error))")
    }
    return true
  }

  public func enqueueSend(messageId: String) async throws {
    failures.clear(messageId)
    watchdog.restart()
    // A voice note of the note to self is encrypted already: it is kept at once, with no job
    if try await store().keepLocal(messageId) { return }
    try await kickWhistle(messageId, for: Self.sendWork)
    try await reschedule()
  }

  /// Whether every item of `messageId` is uploaded and inside its replay window; nothing is marked
  /// (`OutgoingAttachments.descriptorReplayable(_:)`).
  public func descriptorReplayable(messageId: String) async throws -> Bool {
    let items = try await store().items(messageId)
    return !items.isEmpty && !isPastWindow(items) && items.allSatisfy { $0.isIn(.uploaded) }
  }

  /// What an outbox replay of `messageId`, a `FAILED` message, needs,
  /// judged from its rows as a resend would take them back (`TransferStore.firstIncompleteStep`):
  /// `OutboxReplay.send` for a text, or when every item is uploaded within its window;
  /// `OutboxReplay.transfer` when an item still has to be prepared or uploaded;
  /// `OutboxReplay.expired` when a blob is past `uploaded_at + R − 1 day` by the local clock, or
  /// was found so before, and then its items are marked expired before sending
  /// (`TransferStore.markExpired(_:)`). Nothing else moves.
  public func replayOf(messageId: String) async throws -> OutboxReplay {
    let items = try await store().items(messageId)
    if items.isEmpty { return .send }
    if isPastWindow(items) {
      _ = try await store().markExpired(messageId)
      return .expired
    }
    var uploaded = items.allSatisfy { Self.stepOf($0) == .uploaded }
    if uploaded { uploaded = try await !store().holdsAccountBlobs(messageId) }
    return uploaded ? .send : .transfer
  }

  /// Resumes `messageId`, which a resend has just claimed back from `FAILED` to `SENDING`, from its
  /// first incomplete step. An item still to prepare or upload goes to a job,
  /// which is scheduled only while the app is visible; in the background the next return to the
  /// foreground schedules it.
  ///
  /// - Returns: `ResendStep.dispatch` when every item is uploaded within its replay window, for the
  ///   caller to send the descriptor now; `ResendStep.transfer` once the items are handed to a job,
  ///   or wait for the foreground; `ResendStep.expired` when a blob is past
  ///   `uploaded_at + R − 1 day` by the local clock: the message is `FAILED` again, its
  ///   items expired before sending (`TransferStore.failExpired(_:)`).
  public func resend(_ messageId: String) async throws -> ResendStep {
    let before = try await store().items(messageId)
    if isPastWindow(before) {
      _ = try await store().failExpired(messageId)
      return .expired
    }

    failures.clear(messageId)
    let resumed = try await store().resumeItems(messageId)
    let again = try await store().encryptAccountBlobsAgain(messageId)
    let items = again ? try await store().items(messageId) : resumed
    if !items.isEmpty && items.allSatisfy({ $0.isIn(.uploaded) }) { return .dispatch }
    if !visible() {
      log.info("Resend's transfer waits for the foreground")
      arm()
      return .transfer
    }
    try await kickWhistle(messageId, for: Self.sendWork)
    try await reschedule()
    return .transfer
  }

  /// Sends `messageId`, a `FAILED` message past its replay window, again as a new message (the
  /// attachments protocol, "Outbox replays"): a new id, new items, and so a new upload under a new
  /// key. Its items are marked expired before sending; then, in one transaction, the new message
  /// takes its place and it goes, so a second resend of it finds nothing to send
  /// (`TransferStore.replace`). Each new item is prepared again: an item that was encrypted, as
  /// every uploaded one was, from this device's own copy of it, which `ItemPreparer` encrypts again
  /// under a fresh key; one that never was, from its picked source while this device still holds a
  /// grant on it. The new message goes to the preparation and the upload, which are scheduled only
  /// while the app is visible; in the background the next return to the foreground schedules them.
  ///
  /// - Returns: the new message's id, or nil, with nothing created, when `messageId` is gone, not
  ///   `FAILED`, has no items, or is still within its window, or when an item has nothing left to
  ///   be prepared from: the old message then stays `FAILED`, its items expired before sending,
  ///   with "Source no longer available" recorded for it.
  public func resendAsNew(_ messageId: String) async throws -> String? {
    let store = try store()
    guard let message = try await store.message(messageId),
      KotlinText.equals(message.status, MessageStatus.failed.rawValue)
    else { return nil }
    let items = try await store.items(messageId)
    if items.isEmpty || !isPastWindow(items) { return nil }

    _ = try await store.markExpired(messageId)
    var preparedFrom: [(item: AttachmentRecord, source: String)] = []
    for item in items {
      guard let source = await sourceOf(item) else {
        failures.record(messageId, TransferFailure(reason: .sourceGone, retryAfterSeconds: nil))
        return nil
      }
      preparedFrom.append((item, source))
    }
    guard
      let replacement = try await store.replace(
        messageId: messageId, sources: preparedFrom, timestamp: clock())
    else { return nil }
    await files.deleteFiles(replacement.leftoverFiles)
    failures.clear(messageId)
    if visible() {
      try await kickWhistle(replacement.messageId, for: Self.sendWork)
      try await reschedule()
    } else {
      log.info("New message's transfer waits for the foreground")
      arm()
    }
    return replacement.messageId
  }

  /// What the new item in place of `item` is prepared from: this device's own copy of
  /// `item` when `item` was encrypted and the file is still there, or else its picked source while
  /// this device holds a grant on it; nil when neither is left.
  private func sourceOf(_ item: AttachmentRecord) async -> String? {
    let encrypted = item.blobKey != nil && item.digest != nil && item.paddedSize > 0
    if encrypted, let copy = item.localFile { return await files.exists(copy) ? copy : nil }
    guard let source = item.sourceUri else { return nil }
    // Or a copy it was given and was not yet encrypted from: a forwarded item, or one of a share
    if AttachmentFileStore.isLocalFileName(source) {
      return await files.exists(source) ? source : nil
    }
    return sources.isGranted(source) ? source : nil
  }

  /// Cancels `messageId` before its descriptor left: a
  /// pass working on it stops, each blob it uploaded is deleted on the mediator, then its rows go,
  /// then its files, then the picked sources of the items not yet encrypted
  /// (`AttachmentSources.releaseGrant(_:)`): a camera recording's raw file is deleted, a camera
  /// frame dropped from memory and a kept grant given back, as encryption would have done.
  /// A blob whose delete cannot be sent (no socket, a refusal) is left to expire after R; the rows
  /// go all the same.
  public func cancel(messageId: String) async throws -> Bool {
    guard let message = try await store().message(messageId) else { return false }
    if !Self.cancellableStatuses.contains(where: { KotlinText.equals($0, message.status) }) {
      return false
    }
    // A message whose lane is unknown is left alone: its blobs could be on either account's link
    guard try await store().conversationTypeOf(messageId) != nil else { return false }

    try runner().cancelRunning(messageId: messageId)
    try whistleTransfers().cancelRunning(messageId: messageId)
    // A whistle thread's blob is deleted on the whistle account's own link, never the main socket
    let blobGrants: (any BlobGrants)?
    // Read while the message is there: it says which lane to hand the chat back to
    let whistleLane = try await store().laneOf(messageId) == .whistle
    if whistleLane {
      blobGrants = try await whistleLanes().laneOf(conversationId: message.conversationId)?.grants
    } else {
      blobGrants = try grants()
    }
    for blobId in try await store().deletableBlobIds(messageId) {
      let deleted: BlobControlResult<Void>?
      do {
        deleted = try await blobGrants?.delete(blobId: blobId)
      } catch let error as CancellationError {
        throw error
      } catch {
        deleted = nil
      }
      if !Self.isDeleted(deleted) {
        log.warning("Blob of a cancelled message not deleted; it expires on its own")
      }
    }
    let pickedSources = try await store().items(messageId).compactMap(TransferStore.pickedSourceOf)
    let localFiles = try await store().delete(messageId)
    await files.deleteFiles(localFiles)
    // A source another chat of the same share is still to be read from stays
    for source in pickedSources {
      if try await !store().isSourceNamed(source) { sources.releaseGrant(source) }
    }
    failures.clear(messageId)
    watchdog.restart()
    // Another message may have waited behind the pass that stopped
    if whistleLane {
      try whistleTransfers().kick(conversationId: message.conversationId, for: .queued)
    }
    try await reschedule()
    return true
  }

  /// After a PIN, once the session is usable: the export directory is emptied once more,
  /// then the stale sweep (`sweepStale()`), then what the lock stopped and the jobs a process with
  /// no session ended are handed to the platform again, and the deletes of fetched whistle blobs
  /// are woken. With no usable session it touches no file and no row.
  public func rescheduleAfterPin() async throws {
    if !session.checkSessionUsable() { return }
    watchdog.restart()
    await exports.empty()
    try await sweepStale()
    try await handToPlatform()
    try await autoDownloads().resumeAfterPin()
    try whistleTransfers().resume()
    try blobDeletes().wake()
  }

  /// Hands the message to the automatic downloads, which only record it here.
  public func onDescriptorStored(messageId: String) {
    do {
      try autoDownloads().enqueue(messageId)
    } catch {
      // The type only
      log.error("Descriptor not handed to the automatic downloads: \(errorTypeName(error))")
    }
  }

  /// A tap: the item becomes `DOWNLOADING`, is the download
  /// job's (`TappedDownloads`), and goes to the download pass running in this process, or to a
  /// new download job. Outside visibility the platform refuses the job, and the next connection or
  /// foregrounding asks again.
  public func download(attachmentId: String) async throws -> Bool {
    let moved = try await downloads().transition(
      attachmentId, from: Self.downloadableStates, to: .downloading)
    if !moved { return false }
    tapped.add(attachmentId)
    if let item = try await downloads().item(attachmentId) {
      try await kickWhistle(item.messageId, for: .tappedDownload)
    }
    try await rescheduleDownloads()
    return true
  }

  /// The control on the ring: the download of `attachmentId` ends where it is, with what
  /// landed kept in its `.part` for a later tap, and the item is `REMOTE` again. A download the
  /// user tapped is the download pass's: the pass working on its message stops, and the other
  /// tapped items go to a new job. An automatic one is left to a tap from now on, so the policy
  /// does not start it again (`AutoDownloads.leaveToTap(_:)`).
  public func stopDownload(attachmentId: String) async throws -> Bool {
    guard let item = try await downloads().item(attachmentId), item.isIn(.downloading) else {
      return false
    }
    let wasTapped = tapped.contains(attachmentId)
    if wasTapped {
      try runner().cancelRunning(messageId: item.messageId)
      try whistleTransfers().cancelRunning(messageId: item.messageId)
    }
    try autoDownloads().leaveToTap(attachmentId)
    // The row moves last among the stops, so a write of the download that is late finds it no
    // longer its own
    let moved = try await downloads().transition(
      attachmentId, from: [.downloading], to: .remote)
    if !moved { return false }
    tapped.remove(attachmentId)
    // The state only: never the item
    log.debug("Attachment download stopped by the user")
    // The other tapped items of the chat go on: the stop ended its pass
    if wasTapped {
      try await kickWhistle(item.messageId, for: .tappedDownload)
      try await rescheduleDownloads()
    }
    return true
  }

  /// The line the attachments protocol gives `reason`, or nil for one the user is not told beyond
  /// "Not sent".
  private static func told(_ reason: SendFailure) -> AttachmentSendFailure? {
    switch reason {
    case .sourceGone: .sourceGone
    case .tooLarge: .tooLarge
    case .tooLong: .tooLong
    case .prepareFailed: .prepareFailed
    case .attachmentsUnavailable: .serverUnavailable
    case .dailyLimit: .dailyLimit
    case .notAccepted: .notAccepted
    case .refused, .uploadRefused, .localFile, .retriesSpent: nil
    }
  }

  /// The failures that have a line, by message id.
  private static func toldOf(_ recorded: [String: TransferFailure]) -> [String:
    AttachmentSendFailure]
  {
    recorded.compactMapValues { told($0.reason) }
  }

  /// Fails `messageId` and its items in transfer, for a `PREPARING` item whose source grant is
  /// gone.
  public func failForLostSource(_ messageId: String) async throws -> Bool {
    let failed = try await store().failMessage(messageId)
    if failed {
      failures.record(messageId, TransferFailure(reason: .sourceGone, retryAfterSeconds: nil))
    }
    return failed
  }

  /// A job ended waiting for a socket or its background time: the next connection or
  /// foregrounding reschedules, or else the watchdog does, with the delay it had (it grows each
  /// time this is called, until a real trigger, a send, a cancel or a PIN starts it again).
  public func rescheduleLater() {
    arm()
  }

  /// A job ended asking the platform to run it again after its back-off: the next connection or
  /// foregrounding reschedules it at once, as for `rescheduleLater()`, but the watchdog stays
  /// asleep, so that it does not replace the platform's back-off with a job that runs now.
  public func rescheduleOnNextEvent() {
    waiting.withLock { $0 = true }
  }

  /// Arms the waiting flag and wakes the watchdog.
  private func arm() {
    waiting.withLock { $0 = true }
    watchdog.wake()
  }

  /// A pass that only prepared ended (`PrepareService`, iOS 26 and later): what it prepared goes on
  /// to the upload. The upload pass still running takes it; when none runs,
  /// as when it stopped waiting for a long preparation, a new upload job is scheduled, or, outside
  /// visibility, the next connection or foregrounding schedules it.
  public func afterPreparation() async throws {
    if !session.checkSessionUsable() { return }
    guard let work = try await store().unfinished() else { return }
    if try !work.uploadable || runner().offerWork(.upload) { return }
    try schedule(preparation: false, upload: true, work)
  }

  /// The app lock's part that cannot wait: every pass in flight stops, every job is cancelled, the
  /// preparation stops, and so do the automatic downloads. Each stop runs whatever the others came
  /// to: a runner or automatic downloads that cannot be built are logged by their type, and the
  /// jobs are cancelled all the same.
  public func stopForLock() {
    let runner: TransferRunner?
    do {
      runner = try self.runner()
    } catch {
      // The type only
      log.error("Transfer passes not stopped: \(errorTypeName(error))")
      runner = nil
    }
    runner?.cancelRunning()
    do {
      try whistleTransfers().stop()
      // The whistle accounts the lanes remember are not kept past the lock or a logout
      try whistleLanes().clear()
    } catch {
      log.error("Whistle transfers not stopped: \(errorTypeName(error))")
    }
    scheduler.cancelAll()
    runner?.forgetPreparations()
    do {
      try autoDownloads().stop()
    } catch {
      log.error("Automatic downloads not stopped: \(errorTypeName(error))")
    }
    waiting.withLock { $0 = false }
    watchdog.restart()
  }

  /// The app lock's part that runs alongside the close: `tmp/` is emptied, and the next PIN's
  /// stale sweep is armed (`AttachmentFileStore.armNextSweep()`). Neither reads a row: the
  /// session is no longer usable here. With the transfers and the preparations stopped and the
  /// voice drafts discarded (`TransferLockCleanup`), whatever file no row names by now is an
  /// orphan, and `rescheduleAfterPin()` deletes it and marks the messages past their window once
  /// the session is usable again. A caller cancelled first, or while `tmp/` is emptied, has
  /// nothing more done, as Android's `emptyTmp()` throws on a cancelled coroutine.
  ///
  /// - Throws: `CancellationError` when the caller is cancelled.
  public func cleanUpAfterLock() async throws {
    try Task.checkCancellation()
    await files.emptyTmp()
    try Task.checkCancellation()
    files.armNextSweep()
  }

  /// A logout stops the transfers as the app lock does (`stopForLock()`), and empties `tmp/` and
  /// the export directory, whatever the stops came to.
  public func stopAtLogout() async throws {
    stopForLock()
    await exports.empty()
    await files.emptyTmp()
  }

  /// The stale sweep: the attachment files no row references and no voice draft
  /// holds go (`AttachmentFileStore.sweepOrphanedFiles()`, at the first PIN of the process and the
  /// first after each lock); then every `FAILED` message whose blob is past
  /// `uploaded_at + R − 1 day` by the local clock is marked expired before sending. A received
  /// item being downloaded, and every message still sending, are left to their own paths. A
  /// failure of either step is logged by its type and stops neither the other nor the caller; a
  /// cancellation stops both.
  private func sweepStale() async throws {
    do {
      let deleted = try await files.sweepOrphanedFiles()
      // A count only: file names are local ids, and nothing else is worth a log line
      if deleted > 0 { log.warning("Deleted \(deleted) orphaned attachment file(s)") }
    } catch let error as CancellationError {
      throw error
    } catch {
      log.error("Attachment file sweep failed: \(errorTypeName(error))")
    }
    do {
      let window = AppConstants.Attachments.replayWindow.wholeMilliseconds
      let marked = try await store().markExpiredUploadedBefore(clock() - window)
      if marked > 0 { log.info("Marked \(marked) message(s) expired before sending") }
    } catch let error as CancellationError {
      throw error
    } catch {
      log.error("Marking expired attachment messages failed: \(errorTypeName(error))")
    }
  }

  /// Whether a blob of `items` is past `uploaded_at + R − 1 day` by the local clock, or was found
  /// so before.
  private func isPastWindow(_ items: [AttachmentRecord]) -> Bool {
    let now = clock()
    let window = AppConstants.Attachments.replayWindow.wholeMilliseconds
    return items.contains { item in
      if item.isIn(.expiredBeforeSending) { return true }
      guard item.blobId != nil, let uploadedAt = item.uploadedAt else { return false }
      return now >= uploadedAt + window
    }
  }

  /// The step `item` is at, or, `FAILED`, the one a resend would take it back to.
  private static func stepOf(_ item: AttachmentRecord) -> TransferState? {
    item.isIn(.failed) ? TransferStore.firstIncompleteStep(item) : item.storedTransferState
  }

  /// What the waiting flag stands for: the upload and the preparation, then the tapped downloads,
  /// handed to the platform.
  private func handToPlatform() async throws {
    try await reschedule()
    try await rescheduleDownloads()
  }

  /// The watchdog's turn to hand the queue over: clears the flag when the app is visible, the
  /// socket authenticated and the session usable.
  ///
  /// - Returns: whether it did.
  private func claimForWatchdog() -> Bool {
    guard visible(), connected(), session.checkSessionUsable() else { return false }
    return waiting.withLock { parked in
      defer { parked = false }
      return parked
    }
  }

  /// The watchdog's hand-over: what `onTrigger()` does for an event. A failure arms the flag
  /// again, so the next look tries once more.
  private func rescheduleForWatchdog() async {
    log.debug("Transfer wait over without an event; rescheduling")
    do {
      try await handToPlatform()
    } catch is CancellationError {
      return
    } catch {
      // The type only
      log.error("Watchdog reschedule failed: \(errorTypeName(error))")
      arm()
    }
  }

  /// What a send is to the whistle lane: the person's own, unless it is one of an act on several
  /// chats, a released message, or work another event caused.
  private static var sendWork: WhistleWork {
    let byHand = !SendsInTurn.active && !NoMailboxDial.active && MailboxReach.current == nil
    return byHand ? .sentByHand : .queued
  }

  /// Tells the whistle lane of new work of `messageId`'s chat, when the message is that lane's. Its
  /// items run in the foreground only, with no job and no scheduler call, and only the chat the
  /// work is of is taken up: nothing else of the lane starts with it.
  private func kickWhistle(_ messageId: String, for work: WhistleWork) async throws {
    let store = try store()
    guard try await store.laneOf(messageId) == .whistle,
      let message = try await store.message(messageId)
    else { return }
    // A chat that waits for a DID of this device has no account to bring up: what the person did
    // in it goes in its turn once it has one, not at once with that of the other chats that waited
    let waits = try await store.waitsForOwnDid(conversation: message.conversationId)
    try whistleTransfers().kick(
      conversationId: message.conversationId, for: waits ? .queued : work)
  }

  /// Hands the platform what the queue holds: the preparation when an item waits for it, and the
  /// upload. A pass of the same phase running in this process takes it instead of a new job. The
  /// note to self never uploads and needs no network: it gets a pass of its own,
  /// `scheduleLocal()`, and asks for no upload job.
  private func reschedule() async throws {
    guard let work = try await store().unfinished() else { return }
    let runner = try runner()
    // The note to self and a scheduled message are prepared on this device and need no network
    let local = work.notes || work.scheduled
    let taken = (work.preparing || local) && runner.offerWork(.prepare)
    let preparation = work.preparing && !taken
    let upload = work.sends && !runner.offerWork(.upload)
    if preparation || upload { try schedule(preparation: preparation, upload: upload, work) }
    if local && !taken { try scheduleLocal() }
  }

  /// Hands the platform the downloads the user tapped and that are not finished: to a download
  /// pass running in this process, or to a new download job.
  private func rescheduleDownloads() async throws {
    let items = try await downloads().downloading().filter { tapped.contains($0.id) }
    if try items.isEmpty || runner().offerWork(.download) { return }
    var bytes: Int64 = 0
    for item in items {
      let size = try NyxBlob.ciphertextSize(paddedSize: item.paddedSize)
      bytes += max(size - item.transferredBytes, 0)
    }
    switch scheduler.scheduleDownload(estimatedDownloadBytes: bytes) {
    case .scheduled: break
    case .notAllowed:
      log.info("Download job not allowed now; waiting for the foreground")
      arm()
    }
  }

  /// Asks the scheduler for `preparation` and `upload`; refused, the next connection or
  /// foregrounding asks again.
  private func schedule(preparation: Bool, upload: Bool, _ work: TransferStore.UnfinishedWork)
    throws
  {
    let runner = try runner()
    if preparation { runner.expectPreparation() }
    let result = scheduler.schedule(
      prepare: preparation, upload: upload, estimatedUploadBytes: work.uploadBytes)
    switch result {
    case .scheduled: break
    case .notAllowed:
      if preparation { runner.preparationNotStarted() }
      log.info("Transfer job not allowed now; waiting for the foreground")
      arm()
    }
  }

  /// Asks the scheduler for the pass that prepares and keeps the note to self; refused, the next
  /// connection or foregrounding asks again.
  private func scheduleLocal() throws {
    let runner = try runner()
    runner.expectPreparation()
    switch scheduler.scheduleLocal() {
    case .scheduled: break
    case .notAllowed:
      runner.preparationNotStarted()
      log.info("Local transfer job not allowed now; waiting for the foreground")
      arm()
    }
  }

  /// Whether the blob is gone from the mediator: deleted now, or `gone` already.
  private static func isDeleted(_ result: BlobControlResult<Void>?) -> Bool {
    switch result {
    case .success: true
    case .failed(.refused(let code, _)): code == .gone
    case .failed, nil: false
    }
  }

  /// Both streams, each value as it comes: Kotlin's `merge`.
  private static func merge(_ first: AsyncStream<Void>, _ second: AsyncStream<Void>)
    -> AsyncStream<Void>
  {
    AsyncStream { continuation in
      let forwarding = Task {
        await withTaskGroup(of: Void.self) { group in
          group.addTask { for await value in first { continuation.yield(value) } }
          group.addTask { for await value in second { continuation.yield(value) } }
        }
        continuation.finish()
      }
      continuation.onTermination = { _ in forwarding.cancel() }
    }
  }
}
