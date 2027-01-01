import AVFoundation
import Foundation
import NyxBlobCrypto
import NyxDomain
import NyxFixtures
import NyxFoundation
import NyxPersistence
import NyxProtocol
import NyxTestSupport
import Testing
import os

@testable import NyxAttachments

/// `TransferManager` (`docs/protocols/attachments.md`, "Lifetimes"): what it hands the scheduler,
/// the app lock's part (every pass and job stopped, the voice drafts discarded, `tmp/` emptied, the
/// stale sweep), a resend from the first incomplete step within the replay window and as a new
/// message past it, what an outbox replay needs, a cancel that deletes the uploaded blobs before
/// the rows, the failures it tells the chat, a download stopped from its ring, and the reschedule
/// and the stale sweep after a PIN. The lock, the PIN and a logout each empty the export directory.
///
/// The port of nyx-android's `TransferManagerTest`, case for case, over the real SQLCipher
/// database. The lock runs `TransferLockCleanup.onLocked()` and then `finishAfterLock()`, the two
/// halves of Android's `onLocked()`. The export directory, the players and the image cache are
/// fakes of S10.5's types (`FakeExportDirectory`, `FakeAttachmentPlayers`,
/// `FakeAttachmentImageCache`), and one case each runs the lock over the real `ExportDirectory`,
/// `AttachmentPlayers` and `AttachmentMemoryCache`; the upload pass's wait for a preparation runs
/// on a `TestClock`.
/// iOS adds the lock's steps each running past a part that cannot be built, and the preparation's
/// background time running out beside an upload pass, over the real runner.
@Suite(.timeLimit(.minutes(1)))
final class TransferManagerTests: Sendable {
  static let receivedID = "received-1"
  static let receivedItem = "received-item"
  static let messageID = "message-1"
  static let now: Int64 = 100 * 86_400_000
  static let day: Int64 = 86_400_000
  static let padded: Int64 = 30_720
  static let source = "content://com.example.documents/document/42"

  /// Each trigger reaches every manager of the test: Android's `MutableSharedFlow<Unit>`.
  final class Triggers: Sendable {
    private let continuations = OSAllocatedUnfairLock(
      initialState: [AsyncStream<Void>.Continuation]())

    func stream() -> AsyncStream<Void> {
      let (stream, continuation) = AsyncStream<Void>.makeStream()
      continuations.withLock { $0.append(continuation) }
      return stream
    }

    func emit() {
      for continuation in continuations.withLock({ $0 }) { continuation.yield() }
    }
  }

  /// The keys a test's drafts made, read once they are wiped.
  ///
  /// `@unchecked Sendable`: `keys` is behind `lock`; a key is only read and wiped.
  final class KeysMade: @unchecked Sendable {
    private let lock = NSLock()
    private var made: [SecretBytes] = []

    func make() -> SecretBytes {
      let key = SecretBytes(copying: BlobCipher().newKey())
      lock.withLock { made.append(key) }
      return key
    }

    var keys: [SecretBytes] { lock.withLock { made } }
  }

  let db: TransferTestDatabase
  let store: TransferStore
  let downloadStore: DownloadStore
  let noBackupDir: URL
  let exports: FakeExportDirectory
  let scheduler = FakeTransferScheduler()
  let grants = FakeBlobGrants()
  let uploads = FakeBlobUploads()
  let downloads = FakeBlobDownloads()
  let tapped = TappedDownloads()
  let sources = FakeAttachmentSources()
  let transcoder = FakeVideoTranscoder()
  let failures = TransferFailures()
  let triggers = Triggers()
  let webSocket = FakeWebSocketRepository(connected: true)
  let session = FakeSessionUsable()
  let visible = OSAllocatedUnfairLock(initialState: true)
  let autoDownloads = FakeAutoDownloads()
  let blobDeletes = FakeBlobDeletes()
  let whistleTransfers = FakeWhistleTransfers()
  let lanes = FakeWhistleBlobLanes()
  let whistleGrants = FakeBlobGrants()
  let preparationClock = TestClock()
  let watchdogClock = TestClock()

  /// The local clock the replay window is read by.
  let clock = OSAllocatedUnfairLock(initialState: now)

  /// How often the sweep read the file names the rows reference.
  let referenceReads = OSAllocatedUnfairLock(initialState: 0)

  /// The managers of the test, kept for as long as it runs, so each follows its triggers.
  let managers = OSAllocatedUnfairLock(initialState: [TransferManager]())

  /// What the item of `failedUploaded` holds, and this device's own copy of it, sealed under the
  /// item's key.
  let uploadedContent: [UInt8] = (0..<30_000).map { UInt8($0 % 251) }
  let uploadedCopy: SealedObject

  let sealed: SealedObject

  init() async throws {
    db = try TransferTestDatabase()
    store = db.transferStore()
    downloadStore = db.downloadStore()
    noBackupDir = db.folder.url.appending(path: "no_backup", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: noBackupDir, withIntermediateDirectories: true)
    exports = FakeExportDirectory(
      directory: db.folder.url.appending(path: "cache/export", directoryHint: .isDirectory))
    uploadedCopy = try sealObject(uploadedContent, key: Data(repeating: 1, count: 32))
    sealed = try sealObject((0..<40_000).map { UInt8($0 % 251) })
    try await db.conversations.insertConversation(testConversation())
    lanes.lane = BlobLane(
      grants: whistleGrants, uploads: UnusedBlobTransfers(), downloads: UnusedBlobTransfers())
  }

  var attachmentsDir: URL { noBackupDir.appending(path: "attachments") }
  var tmpDir: URL { noBackupDir.appending(path: "tmp") }

  var now: Int64 {
    get { clock.withLock { $0 } }
    set { clock.withLock { $0 = newValue } }
  }

  /// The file store over the test database's rows, counting each read of them.
  func files() -> AttachmentFileStore {
    let reads = referenceReads
    let attachments = db.attachments
    return AttachmentFileStore(
      referencedFileNames: {
        reads.withLock { $0 += 1 }
        return try await attachments.getLocalFileNames()
      },
      directory: noBackupDir)
  }

  func runner() -> TransferRunner {
    let files = files()
    let store = store
    let downloadStore = downloadStore
    let sources = sources
    let transcoder = transcoder
    let session = session
    let grants = grants
    let uploads = uploads
    let downloads = downloads
    let webSocket = webSocket
    let dispatch = FakeAttachmentDispatch()
    return TransferRunner(
      session: session, store: { store },
      preparer: {
        ItemPreparer(
          store: store, sources: sources, files: files, transcoder: transcoder, session: session,
          mediaQuality: FixedMediaQuality())
      },
      uploader: {
        ItemUploader(
          store: store, grants: grants, uploads: uploads, files: files, session: session,
          whistles: FakeWhistleAttachmentsRepository(), clock: { Self.now })
      },
      dispatch: { dispatch }, webSocketRepository: { webSocket },
      downloads: { downloadStore },
      downloader: {
        ItemDownloader(
          store: downloadStore, grants: grants, downloads: downloads, files: files,
          session: session, whistleLanes: NoWhistleBlobLanes())
      },
      tapped: tapped, failures: failures, sleep: { _ in }, clock: preparationClock)
  }

  func manager(
    _ runner: TransferRunner? = nil, files: AttachmentFileStore? = nil,
    sources: (any AttachmentSources)? = nil,
    runnerFactory: (@Sendable () throws -> TransferRunner)? = nil,
    store storeGiven: TransferStore? = nil,
    levels: AsyncStream<Bool> = AsyncStream { $0.finish() }
  ) -> TransferManager {
    let runner = runner ?? self.runner()
    let store = storeGiven ?? self.store
    let downloadStore = downloadStore
    let autoDownloads = autoDownloads
    let grants = grants
    let blobDeletes = blobDeletes
    let whistleTransfers = whistleTransfers
    let lanes = lanes
    let clock = clock
    let visible = visible
    let webSocket = webSocket
    let manager = TransferManager(
      scheduler: scheduler, runner: runnerFactory ?? { runner }, store: { store },
      downloads: { downloadStore }, autoDownloads: { autoDownloads }, tapped: tapped,
      grants: { grants }, blobDeletes: { blobDeletes }, files: files ?? self.files(),
      exports: exports, sources: sources ?? self.sources, failures: failures, session: session,
      triggers: triggers.stream(), clock: { clock.withLock { $0 } },
      visible: { visible.withLock { $0 } }, connected: { webSocket.isConnected },
      watchdogClock: watchdogClock, levels: levels, whistleTransfers: { whistleTransfers },
      whistleLanes: { lanes })
    managers.withLock { $0.append(manager) }
    return manager
  }

  /// The voice drafts over `files`, made while the session is usable.
  func drafts(
    _ files: AttachmentFileStore? = nil, newKey: (@Sendable () -> SecretBytes)? = nil
  ) -> VoiceDrafts {
    let session = session
    return VoiceDrafts(
      files: files ?? self.files(), sessionOpen: { session.usable }, newKey: newKey)
  }

  /// Attachments' part of the app lock over `manager`, with no recording under way by default,
  /// and the test's export directory unless `exports` is given.
  func lockCleanup(
    _ manager: TransferManager,
    players: any AttachmentPlayersCleanup = FakeAttachmentPlayers(),
    imageCache: any AttachmentImageCacheCleanup = FakeAttachmentImageCache(),
    drafts: VoiceDrafts? = nil,
    recorder: VoiceRecorder? = nil,
    exportPlayer: any ExportPlayerCleanup = FakeExportPlayer(),
    exports: (any ExportDirectoryCleanup)? = nil
  ) -> TransferLockCleanup {
    let drafts = drafts ?? self.drafts()
    let recorder =
      recorder
      ?? VoiceRecorder(
        openSource: { nil }, newEncoder: { throw TestFailure("no encoder") },
        newTmpFile: { throw TestFailure("no tmp file") })
    let exports = exports ?? self.exports
    return TransferLockCleanup(
      transferManager: { manager }, players: { players }, imageCache: { imageCache },
      voiceDrafts: { drafts }, voiceRecorder: { recorder }, exportPlayer: { exportPlayer },
      exports: { exports })
  }

  /// The lock deadline passes: both halves of the cleanup, as the app lock runs them.
  func lock(_ cleanup: TransferLockCleanup) async throws {
    await MainActor.run { cleanup.onLocked() }
    try await cleanup.finishAfterLock()
  }

  /// A voice note recorded into `tmp/` of `files` and encrypted into a draft by `drafts`.
  func voiceDraft(_ files: AttachmentFileStore, _ drafts: VoiceDrafts) async throws
    -> VoiceDraft
  {
    let file = try files.newTmpFile()
    try Data(TestMp4.file()).write(to: file)
    let result = try await drafts.finalise(
      VoiceRecording(file: file, durationMs: 7_400, waveform: [1, 2, 3]))
    guard case .ready(let draft) = result else { throw TestFailure("\(result)") }
    return draft
  }

  func message(_ status: MessageStatus = .sending, id: String = messageID) async throws {
    try await db.messages.insertMessage(testMessage(id, status: status))
  }

  func state(_ itemId: String) async throws -> String? {
    try await db.attachments.getAttachment(itemId)?.transferState
  }

  func messageStatus(_ id: String = messageID) async throws -> String? {
    try await db.messages.getMessageById(id)?.status
  }

  func conversationMessageIds() async throws -> [String] {
    try await NyxTestSupport.first(db.messages.getMessagesForConversation(testConversationID))?
      .map(\.id) ?? []
  }

  static func exists(_ file: URL) -> Bool {
    FileManager.default.fileExists(atPath: file.path(percentEncoded: false))
  }

  static func names(_ directory: URL) -> [String] {
    (try? FileManager.default.contentsOfDirectory(atPath: directory.path(percentEncoded: false)))
      ?? []
  }

  /// An `ENCRYPTED` item of `messageId` with its file on disk.
  func encrypted(
    _ itemId: String = "item-1", messageId: String = messageID, localFile: String = "a.nyxb"
  ) async throws {
    try ciphertextFile(
      attachmentsDir, localFile, try NyxBlob.ciphertextSize(paddedSize: Self.padded))
    try await db.attachments.insertAttachments([
      testItem(
        itemId, messageId, .encrypted, paddedSize: Self.padded, localFile: localFile,
        blobKey: Data(count: 32), digest: Data(count: 32))
    ])
  }

  /// Starts an upload pass on `runner` and returns it once its first PUT hangs.
  func uploadInFlight(_ runner: TransferRunner) async throws -> Task<
    TransferPassResult, any Error
  > {
    grants.grant()
    let putStarted = TestGate()
    uploads.onPut {
      putStarted.open()
      try await awaitCancellation()
    }
    let pass = Task { try await runner.run([.upload]) }
    try await putStarted.wait()
    return pass
  }

  func prepareJob(_ runner: TransferRunner, _ manager: TransferManager) -> TransferJob {
    let store = store
    return TransferJob(
      session: session, runner: { runner }, manager: { manager }, store: { store })
  }

  func pairs() -> [[Bool]] { scheduler.scheduled.map { [$0.prepare, $0.upload] } }

  // MARK: - sending

  @Test("should start the preparation and the upload for a new message")
  func schedulesNewMessage() async throws {
    // Given
    try await message()
    try await db.attachments.insertAttachments([
      testItem("item-1", Self.messageID, .preparing, size: 10_000, sourceUri: "content://x/1")
    ])

    // When
    try await manager().enqueueSend(messageId: Self.messageID)

    // Then - preparation asked for, and what the upload moves: 10 000 bytes pad to the 64 KiB floor,
    // one object of 65 624 bytes
    let scheduled = scheduler.scheduled
    #expect(scheduled.count == 1)
    #expect(scheduled.first?.prepare == true)
    #expect(scheduled.first?.upload == true)
    #expect(scheduled.first?.bytes == 65_624)
  }

  @Test(
    "should ask for a local pass and no upload job for a scheduled message waiting for its preparation, and for nothing once it is prepared"
  )
  func schedulesAScheduledMessageLocally() async throws {
    let at = Self.now + Self.day
    try await db.messages.insertMessage(
      testMessage(Self.messageID, status: .scheduled, timestamp: at, scheduledAt: at))
    try await db.attachments.insertAttachments([
      testItem("item-1", Self.messageID, .preparing, size: 10_000, sourceUri: "content://x/1")
    ])

    try await manager().enqueueSend(messageId: Self.messageID)

    // Nothing is uploaded before its time, so no job that needs a network
    #expect(scheduler.scheduled == [])
    #expect(scheduler.localScheduled == 1)

    // ...and once it is prepared there is nothing left to ask for
    try await db.attachments.deleteForMessage(Self.messageID)
    try await encrypted()
    try await manager().rescheduleAfterPin()
    #expect(scheduler.scheduled == [])
    #expect(scheduler.localScheduled == 1)
  }

  @Test("should cancel a scheduled message's preparation and remove its rows")
  func cancelsAScheduledMessage() async throws {
    let at = Self.now + Self.day
    try await db.messages.insertMessage(
      testMessage(Self.messageID, status: .scheduled, timestamp: at, scheduledAt: at))
    try await db.attachments.insertAttachments([
      testItem("item-1", Self.messageID, .preparing, size: 10_000, sourceUri: "content://x/1")
    ])

    #expect(try await manager().cancel(messageId: Self.messageID))

    #expect(try await db.messages.getMessageById(Self.messageID) == nil)
    #expect(try await db.attachments.getAttachmentsForMessage(Self.messageID).isEmpty)
  }

  @Test("should reschedule what is left after a PIN, and nothing when nothing is")
  func reschedulesAfterPin() async throws {
    // Given - nothing
    let manager = manager()
    try await manager.rescheduleAfterPin()
    #expect(scheduler.scheduled == [])

    // When - an upload a cold-process job could not start
    try await message()
    try await db.attachments.insertAttachments([
      testItem(
        "item-1", Self.messageID, .encrypted, paddedSize: Self.padded, localFile: "a.nyxb",
        blobKey: Data(count: 32), digest: Data(count: 32))
    ])
    try await manager.rescheduleAfterPin()

    // Then - the upload only
    #expect(
      scheduler.scheduled == [
        FakeTransferScheduler.Scheduled(
          prepare: false, upload: true,
          bytes: try NyxBlob.ciphertextSize(paddedSize: Self.padded))
      ])
  }

  @Test(
    "should wake the deletes of fetched whistle blobs after a PIN, and not without a usable session"
  )
  func wakesBlobDeletesAfterPin() async throws {
    // Given
    let manager = manager()

    // When - no usable session
    session.usable = false
    try await manager.rescheduleAfterPin()

    // Then
    #expect(blobDeletes.wakes == 0)

    // When - a PIN
    session.usable = true
    try await manager.rescheduleAfterPin()

    // Then
    #expect(blobDeletes.wakes == 1)
  }

  @Test("should reschedule on the next connection or foregrounding after a job ended waiting")
  func reschedulesOnTrigger() async throws {
    // Given - a job that checkpointed for want of a socket
    try await message()
    try await db.attachments.insertAttachments([
      testItem(
        "item-1", Self.messageID, .encrypted, paddedSize: Self.padded, localFile: "a.nyxb",
        blobKey: Data(count: 32), digest: Data(count: 32))
    ])
    let manager = manager()
    manager.rescheduleLater()

    // When
    triggers.emit()

    // Then - the reschedule reads the queue first
    #expect(await waitUntil { !scheduler.scheduled.isEmpty })
    #expect(scheduler.scheduled.count == 1)
  }
}

/// A microphone that records until it is stopped: each read blocks until `stop()` or
/// `release()`, then reads nothing.
///
/// `@unchecked Sendable`: every field is behind `condition`.
final class HeldMicrophone: VoiceAudioSource, @unchecked Sendable {
  let sampleRate = 16_000
  private let condition = NSCondition()
  private var stopped = false
  private var releasedValue = false

  var released: Bool {
    condition.lock()
    defer { condition.unlock() }
    return releasedValue
  }

  func start() throws {}

  func read(into buffer: inout [Int16], count: Int) -> Int {
    condition.lock()
    defer { condition.unlock() }
    let deadline = Date(timeIntervalSinceNow: 10)
    while !stopped && condition.wait(until: deadline) {}
    return 0
  }

  func stop() {
    condition.lock()
    stopped = true
    condition.broadcast()
    condition.unlock()
  }

  func release() {
    condition.lock()
    releasedValue = true
    stopped = true
    condition.broadcast()
    condition.unlock()
  }
}

/// An encoder that writes nothing and holds the recording's ending until `letFinish()`: a discard
/// at the lock that has not ended yet. It blocks the recorder's own thread, never a task's.
final class HeldEncoder: VoiceEncoder, @unchecked Sendable {
  private let condition = NSCondition()
  private var finishingValue = false
  private var released = false

  /// Whether the recording's ending reached `finish`.
  var finishing: Bool {
    condition.lock()
    defer { condition.unlock() }
    return finishingValue
  }

  func start(sampleRate: Int) throws {}

  func encode(_ samples: [Int16], count: Int, presentationTimeUs: Int64, sink: any EncodedAudioSink)
    throws
  {}

  func finish(presentationTimeUs: Int64, sink: any EncodedAudioSink) throws {
    condition.lock()
    defer { condition.unlock() }
    finishingValue = true
    let deadline = Date(timeIntervalSinceNow: 10)
    while !released && condition.wait(until: deadline) {}
  }

  func release() {}

  /// Lets the ending go on.
  func letFinish() {
    condition.lock()
    released = true
    condition.broadcast()
    condition.unlock()
  }
}

/// An encoder that writes nothing.
final class SilentEncoder: VoiceEncoder {
  func start(sampleRate: Int) throws {}

  func encode(_ samples: [Int16], count: Int, presentationTimeUs: Int64, sink: any EncodedAudioSink)
    throws
  {}

  func finish(presentationTimeUs: Int64, sink: any EncodedAudioSink) throws {}

  func release() {}
}
