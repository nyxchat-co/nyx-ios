import Foundation
import NyxBlobCrypto
import NyxDomain
import NyxPersistence
import NyxProtocol
import NyxTestSupport
import Testing
import os

@testable import NyxAttachments

/// `TransferRunner` (`docs/protocols/attachments.md`, "On the device"): the session gate before any
/// storage, then the queue from SQLCipher, each item prepared and uploaded, the descriptor sent
/// once every item is uploaded, and each failure as the attachments protocol "Failures" sorts it:
/// permanent ones fail the message and its items by compare-and-set, transient ones retry with
/// back-off inside the pass, and a missing socket makes the pass wait for the next connection.
/// Nothing here dials. The port of nyx-android's `TransferRunnerTest`, case for case, over the real
/// SQLCipher database; the back-off sleeps are recorded, never slept. iOS adds the progress a pass
/// reports to the continued task it runs in.
@Suite(.timeLimit(.minutes(1)))
final class TransferRunnerTests: Sendable {
  static let messageID = "message-1"
  static let secondMessageID = "message-2"
  static let itemID = "item-1"
  static let localFile = "local.nyxb"
  static let source = "content://com.example.documents/document/42"
  static let padded: Int64 = 30_720
  static let mib: Int64 = 1024 * 1024

  let db: TransferTestDatabase
  let store: TransferStore
  let downloadStore: DownloadStore
  let noBackupDir: URL
  let grants = FakeBlobGrants()
  let uploads = FakeBlobUploads()
  let downloads = FakeBlobDownloads()
  let tapped = TappedDownloads()
  let sources = FakeAttachmentSources()
  let transcoder = FakeVideoTranscoder()
  let failures = TransferFailures()
  let webSocket = FakeWebSocketRepository(connected: true)
  let session = FakeSessionUsable()
  let resolved = Timeline()
  let dispatch = FakeAttachmentDispatch()
  let sleeps = OSAllocatedUnfairLock(initialState: [Int64]())
  let preparationClock = TestClock()
  let sealed: SealedObject

  init() async throws {
    db = try TransferTestDatabase()
    store = db.transferStore()
    downloadStore = db.downloadStore()
    noBackupDir = db.folder.url.appending(path: "no_backup", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: noBackupDir, withIntermediateDirectories: true)
    sealed = try sealObject((0..<70_000).map { UInt8($0 % 13) })
    try await db.conversations.insertConversation(testConversation())
    try await db.messages.insertMessage(testMessage(Self.messageID))
    let messages = db.messages
    dispatch.onDispatch { messageId in
      _ = try await messages.transitionStatus(
        messageId: messageId, from: [MessageStatus.sending.rawValue],
        to: MessageStatus.sent.rawValue)
    }
  }

  func runner(
    lane: TransferLane = .main, whistleLanes: any WhistleBlobLanes = NoWhistleBlobLanes(),
    whistles: FakeWhistleAttachmentsRepository = FakeWhistleAttachmentsRepository(),
    networkReady: @escaping @Sendable () -> Bool = { true },
    linkReady: @escaping @Sendable (String) async -> Bool = { _ in true },
    usedNetwork: @escaping @Sendable () -> Void = {}
  ) -> TransferRunner {
    let files = testFileStore(noBackupDir)
    let store = store
    let downloadStore = downloadStore
    let sources = sources
    let transcoder = transcoder
    let session = session
    let grants = grants
    let uploads = uploads
    let downloads = downloads
    let dispatch = dispatch
    let webSocket = webSocket
    let resolved = resolved
    let sleeps = sleeps
    return TransferRunner(
      session: session,
      store: {
        resolved.record("TransferStore")
        return store
      },
      preparer: {
        resolved.record("ItemPreparer")
        return ItemPreparer(
          store: store, sources: sources, files: files, transcoder: transcoder, session: session,
          mediaQuality: FixedMediaQuality())
      },
      uploader: {
        resolved.record("ItemUploader")
        return ItemUploader(
          store: store, grants: grants, uploads: uploads, files: files, session: session,
          whistles: whistles, whistleLanes: whistleLanes, clock: { 1 })
      },
      dispatch: {
        resolved.record("AttachmentDispatch")
        return dispatch
      },
      webSocketRepository: {
        resolved.record("WebSocketRepository")
        return webSocket
      },
      downloads: {
        resolved.record("DownloadStore")
        return downloadStore
      },
      downloader: {
        resolved.record("ItemDownloader")
        return ItemDownloader(
          store: downloadStore, grants: grants, downloads: downloads, files: files,
          session: session, whistleLanes: whistleLanes)
      },
      tapped: tapped, failures: failures,
      sleep: { ms in sleeps.withLock { $0.append(ms) } },
      clock: preparationClock, lane: lane, networkReady: networkReady, linkReady: linkReady,
      usedNetwork: usedNetwork)
  }

  var attachmentsDir: URL { noBackupDir.appending(path: "attachments") }

  func encryptedItem(paddedSize: Int64 = padded) async throws {
    try ciphertextFile(
      attachmentsDir, Self.localFile, try NyxBlob.ciphertextSize(paddedSize: paddedSize))
    try await db.attachments.insertAttachments([
      testItem(
        Self.itemID, Self.messageID, .encrypted, size: paddedSize - 100, paddedSize: paddedSize,
        localFile: Self.localFile, blobKey: Data(repeating: 1, count: 32),
        digest: Data(repeating: 2, count: 32))
    ])
  }

  /// A second, newer message with one `ENCRYPTED` item, behind `messageID` in the queue.
  func secondEncryptedMessage() async throws {
    try await db.messages.insertMessage(testMessage(Self.secondMessageID, timestamp: 2_000))
    try ciphertextFile(
      attachmentsDir, "second.nyxb", try NyxBlob.ciphertextSize(paddedSize: Self.padded))
    try await db.attachments.insertAttachments([
      testItem(
        "item-2", Self.secondMessageID, .encrypted, paddedSize: Self.padded,
        localFile: "second.nyxb", blobKey: Data(count: 32), digest: Data(count: 32))
    ])
  }

  func messageStatus(_ messageId: String = messageID) async throws -> String? {
    try await db.messages.getMessageById(messageId)?.status
  }

  func itemState() async throws -> String { try await db.stored(Self.itemID).transferState }

  func phaseRecorder() -> (
    OSAllocatedUnfairLock<[TransferPhase]>, @Sendable (TransferPhase) async throws -> Void
  ) {
    let phases = OSAllocatedUnfairLock(initialState: [TransferPhase]())
    return (phases, { phase in phases.withLock { $0.append(phase) } })
  }

  private static func distinct(_ phases: [TransferPhase]) -> [TransferPhase] {
    var seen = Set<TransferPhase>()
    return phases.filter { seen.insert($0).inserted }
  }

  /// The phases in order, a run of one phase taken once.
  static func turns(_ phases: [TransferPhase]) -> [TransferPhase] {
    phases.reduce(into: []) { turns, phase in
      if turns.last != phase { turns.append(phase) }
    }
  }

  func unavailable(_ count: Int) {
    for _ in 0..<count { grants.fail(.refused(code: .unavailable, retryAfterSeconds: nil)) }
  }

  // MARK: - the session gate

  @Test("should touch no storage at all when the session is not usable")
  func touchesNothingWithoutSession() async throws {
    // Given - locked, or past the deadline
    session.usable = false
    try await encryptedItem()

    // When
    let result = try await runner().run([.prepare, .upload])

    // Then - nothing behind a closure was built, so neither SQLCipher nor Navia was opened
    #expect(result == .noSession)
    #expect(resolved.events == [])
    #expect(try await itemState() == TransferState.encrypted.rawValue)
  }

  @Test("should not wait for a preparation that was announced and then withdrawn")
  func doesNotWaitForWithdrawnPreparation() async throws {
    // Given - an item still PREPARING, a preparation announced for it, and the job that ended
    // before it started
    try await db.attachments.insertAttachments([
      testItem(Self.itemID, Self.messageID, .preparing, size: 5_000, sourceUri: Self.source)
    ])
    let runner = runner()
    runner.expectPreparation()
    runner.preparationNotStarted()

    // When
    let result = try await runner.run([.upload])

    // Then - the pass ended at once, not after the bounded wait of ten minutes
    #expect(result == .done)
    #expect(preparationClock.sleeperCount == 0)
  }

  // MARK: - the whole pass

  @Test("should prepare, upload and send the descriptor once every item is uploaded")
  func preparesUploadsAndSends() async throws {
    // Given - a picked file, PREPARING
    sources.add(Self.source, [UInt8](repeating: 3, count: 5_000))
    try await db.attachments.insertAttachments([
      testItem(Self.itemID, Self.messageID, .preparing, size: 5_000, sourceUri: Self.source)
    ])
    grants.grant()
    uploads.answerPut(.complete)
    let (phases, onPhase) = phaseRecorder()
    let used = OSAllocatedUnfairLock(initialState: 0)

    // When - the iOS 17 to 25 job, which does both
    let result = try await runner(usedNetwork: { used.withLock { $0 += 1 } })
      .run([.prepare, .upload], onPhase: onPhase)

    // Then
    #expect(result == .done)
    #expect(Self.distinct(phases.withLock { $0 }) == [.prepare, .upload])
    #expect(try await itemState() == TransferState.uploaded.rawValue)
    #expect(dispatch.dispatched == [Self.messageID])
    #expect(try await messageStatus() == MessageStatus.sent.rawValue)
    // The line of turns is told of the upload and of the descriptor
    #expect(used.withLock { $0 } == 2)
  }

  @Test(
    "should send what is ready, then prepare every queued message before the next upload, in a pass that does both"
  )
  func preparesEverythingFirst() async throws {
    let other = "content://com.example.documents/document/43"
    try await db.messages.insertMessage(testMessage(Self.secondMessageID, timestamp: 2_000))
    sources.add(Self.source, [UInt8](repeating: 3, count: 5_000))
    sources.add(other, [UInt8](repeating: 4, count: 5_000))
    try await db.attachments.insertAttachments([
      testItem(Self.itemID, Self.messageID, .preparing, size: 5_000, sourceUri: Self.source),
      testItem("item-2", Self.secondMessageID, .preparing, size: 5_000, sourceUri: other),
    ])
    // The newest is encrypted already: it waits for no preparation
    try await db.messages.insertMessage(testMessage("message-3", timestamp: 3_000))
    try ciphertextFile(
      attachmentsDir, "third.nyxb", try NyxBlob.ciphertextSize(paddedSize: Self.padded))
    try await db.attachments.insertAttachments([
      testItem(
        "item-3", "message-3", .encrypted, paddedSize: Self.padded, localFile: "third.nyxb",
        blobKey: Data(count: 32), digest: Data(count: 32))
    ])
    for blobId in [testBlobID, "iy7Z1u_E9jHEhjwiMU7tpg", "kR8v3mTqX2dLw9bYc4nHfA"] {
      grants.grant(blobId: blobId)
      uploads.answerPut(.complete)
    }
    let (phases, onPhase) = phaseRecorder()

    _ = try await runner().run([.prepare, .upload], onPhase: onPhase)

    #expect(Self.turns(phases.withLock { $0 }) == [.upload, .prepare, .upload])
    #expect(dispatch.dispatched == ["message-3", Self.messageID, Self.secondMessageID])
  }

  @Test("should read a pick behind a ready message that finds no connection")
  func readsWithoutConnection() async throws {
    // Given - the older message waits to be read, the newer is ready and finds no socket
    sources.add(Self.source, [UInt8](repeating: 3, count: 5_000))
    try await db.attachments.insertAttachments([
      testItem(Self.itemID, Self.messageID, .preparing, size: 5_000, sourceUri: Self.source)
    ])
    try await db.messages.insertMessage(testMessage("message-3", timestamp: 3_000))
    try ciphertextFile(
      attachmentsDir, "third.nyxb", try NyxBlob.ciphertextSize(paddedSize: Self.padded))
    try await db.attachments.insertAttachments([
      testItem(
        "item-3", "message-3", .encrypted, paddedSize: Self.padded, localFile: "third.nyxb",
        blobKey: Data(count: 32), digest: Data(count: 32))
    ])
    grants.grant()
    uploads.answerPut(.complete)
    webSocket.connected = false

    // When
    let result = try await runner().run([.prepare, .upload])

    // Then - the pick is read, and only the older message's upload is left for the connection
    #expect(result == .waitForConnection)
    #expect(try await itemState() == TransferState.encrypted.rawValue)
    #expect(dispatch.dispatched.isEmpty)
  }

  @Test("should leave an item to prepare alone in a pass that only uploads")
  func leavesPreparingToPreparation() async throws {
    // Given
    sources.add(Self.source, [UInt8](repeating: 0, count: 10))
    try await db.attachments.insertAttachments([
      testItem(Self.itemID, Self.messageID, .preparing, size: 10, sourceUri: Self.source)
    ])

    // When - the iOS 26 upload task, with no preparation running in this process
    let result = try await runner().run([.upload])

    // Then
    #expect(result == .done)
    #expect(try await itemState() == TransferState.preparing.rawValue)
    #expect(dispatch.dispatched == [])
  }

  // MARK: - a scheduled message

  /// Replaces the message of the suite with one scheduled for `at`.
  private func scheduledMessage(at: Int64 = 9_000) async throws {
    try await db.messages.deleteMessage(
      try #require(try await db.messages.getMessageById(Self.messageID)))
    try await db.messages.insertMessage(
      testMessage(Self.messageID, status: .scheduled, timestamp: at, scheduledAt: at))
  }

  @Test(
    "should prepare a scheduled item and stop there, with no grant, upload or descriptor, even in a pass that uploads"
  )
  func preparesAScheduledItemAndStops() async throws {
    try await scheduledMessage()
    sources.add(Self.source, [UInt8](repeating: 3, count: 5_000))
    try await db.attachments.insertAttachments([
      testItem(Self.itemID, Self.messageID, .preparing, size: 5_000, sourceUri: Self.source)
    ])
    grants.grant()
    uploads.answerPut(.complete)

    let result = try await runner().run([.prepare, .upload])

    #expect(result == .done)
    #expect(try await itemState() == TransferState.encrypted.rawValue)
    #expect(try await messageStatus() == MessageStatus.scheduled.rawValue)
    #expect(grants.uploadRequests.isEmpty)
    #expect(uploads.calls.isEmpty)
    #expect(dispatch.dispatched == [])
  }

  @Test("should upload a prepared scheduled item only once its message is claimed for sending")
  func uploadsOnceClaimed() async throws {
    try await scheduledMessage()
    try await encryptedItem()
    grants.grant()
    uploads.answerPut(.complete)

    _ = try await runner().run([.upload])
    _ = try await runner().run([.prepare, .upload])
    #expect(try await itemState() == TransferState.encrypted.rawValue)
    #expect(dispatch.dispatched == [])

    #expect(
      try await db.messages.claimScheduled(messageId: Self.messageID, at: 10_000, ttlSecs: nil) == 1
    )
    _ = try await runner().run([.prepare, .upload])

    #expect(dispatch.dispatched == [Self.messageID])
  }

  @Test(
    "should fail a scheduled message whose item cannot be prepared, keeping its schedule out of the outbox"
  )
  func failsAScheduledMessage() async throws {
    try await scheduledMessage()
    sources.add(Self.source, [UInt8](repeating: 0, count: 10))
    sources.onOpen { _, _ in throw TestFailure("online only") }
    try await db.attachments.insertAttachments([
      testItem(Self.itemID, Self.messageID, .preparing, size: 10, sourceUri: Self.source)
    ])

    _ = try await runner().run([.prepare])

    #expect(try await messageStatus() == MessageStatus.failed.rawValue)
    let row = try #require(try await db.messages.getMessageById(Self.messageID))
    #expect(row.scheduledAt == 9_000)
    #expect(try await db.messages.getFailedMessages().isEmpty)
  }

  @Test("should report scheduled work to prepare, which needs no network")
  func reportsScheduledWork() async throws {
    try await scheduledMessage()
    try await db.attachments.insertAttachments([
      testItem(Self.itemID, Self.messageID, .preparing, size: 10, sourceUri: Self.source)
    ])

    let work = try #require(try await store.unfinished())

    #expect(work.scheduled)
    #expect(!work.uploadable)
    #expect(!work.sends)
  }

  @Test("should transcode a video only in a pass that prepares, never in one that only uploads")
  func transcodesOnlyWhenPreparing() async throws {
    // Given - a picked video, PREPARING
    sources.add(Self.source, [UInt8](repeating: 0, count: 10), mediaType: "video/mp4")
    var row = testItem(Self.itemID, Self.messageID, .preparing, size: 10, sourceUri: Self.source)
    row.kind = AttachmentKind.video.rawValue
    row.mediaType = "video/mp4"
    row.filename = nil
    try await db.attachments.insertAttachments([row])
    transcoder.probeAnswer = .probed(
      VideoProbe(width: 1_920, height: 1_080, rotationDegrees: 0, durationMs: 5_000))

    // When - the iOS 26 upload task (UserTransferJobService), with no preparation running in
    // this process
    let uploadOnly = try await runner().run([.upload])

    // Then - nothing probed or transcoded inside the upload task
    #expect(uploadOnly == .done)
    #expect(transcoder.probes == [])
    #expect(transcoder.transcodes.count == 0)
    #expect(try await itemState() == TransferState.preparing.rawValue)

    // When - the preparation (PrepareService on iOS 26, the worker below)
    let preparation = try await runner().run([.prepare])

    // Then
    #expect(preparation == .done)
    #expect(transcoder.transcodes.count == 1)
    #expect(try await itemState() == TransferState.encrypted.rawValue)
    #expect(dispatch.dispatched == [])
  }

  @Test(
    "should upload a voice note stored ENCRYPTED and send its descriptor without preparing it")
  func uploadsVoiceNote() async throws {
    // Given - a voice note as the send path stores it: encrypted when the recording stopped
    try ciphertextFile(
      attachmentsDir, Self.localFile, try NyxBlob.ciphertextSize(paddedSize: Self.padded))
    var row = testItem(
      Self.itemID, Self.messageID, .encrypted, size: Self.padded - 300, paddedSize: Self.padded,
      localFile: Self.localFile, blobKey: Data(repeating: 1, count: 32),
      digest: Data(repeating: 2, count: 32))
    row.kind = AttachmentKind.voice.rawValue
    row.mediaType = "audio/mp4"
    row.filename = nil
    row.durationMs = 7_400
    try await db.attachments.insertAttachments([row])
    grants.grant()
    uploads.answerPut(.complete)
    let (phases, onPhase) = phaseRecorder()

    // When - a pass that prepares and uploads
    let result = try await runner().run([.prepare, .upload], onPhase: onPhase)

    // Then - the preparer was never even built, and the note went out
    #expect(result == .done)
    #expect(Self.distinct(phases.withLock { $0 }) == [.upload])
    #expect(!resolved.events.contains("ItemPreparer"))
    #expect(try await itemState() == TransferState.uploaded.rawValue)
    #expect(dispatch.dispatched == [Self.messageID])
  }

  @Test("should wait for the next connection before the descriptor when no socket is up")
  func waitsForConnectionBeforeDescriptor() async throws {
    // Given - every item uploaded, the socket gone with the app in the background
    try await encryptedItem()
    grants.grant()
    uploads.answerPut(.complete)
    webSocket.connected = false

    // When
    let result = try await runner().run([.upload])

    // Then - the upload finished, the descriptor waited as long as a text send does and then
    // waits for the next connection, nothing dialed
    #expect(result == .waitForConnection)
    #expect(webSocket.calls.contains(.awaitConnected(timeoutMs: 10_000)))
    #expect(try await itemState() == TransferState.uploaded.rawValue)
    #expect(dispatch.dispatched == [])
    #expect(try await messageStatus() == MessageStatus.sending.rawValue)
  }

  @Test("should wait for the socket before the descriptor and send it in the same pass")
  func sendsDescriptorOnceTheSocketAuthenticates() async throws {
    // Given - every item uploaded while the socket is down; it authenticates within the wait
    try await encryptedItem()
    grants.grant()
    uploads.answerPut(.complete)
    webSocket.connected = false
    webSocket.stub { stubs in
      stubs.awaitConnected = { [webSocket] _ in
        webSocket.connected = true
        return true
      }
    }

    // When
    let result = try await runner().run([.upload])

    // Then - no wait for a new connection event: the pass sent it itself
    #expect(result == .done)
    #expect(dispatch.dispatched == [Self.messageID])
    #expect(try await messageStatus() == MessageStatus.sent.rawValue)
  }

  @Test("should stop a pass that waits for the socket when the app locks")
  func stopsWhileWaitingForTheSocket() async throws {
    // Given - the descriptor waits for a socket that never comes
    try await encryptedItem()
    grants.grant()
    uploads.answerPut(.complete)
    webSocket.connected = false
    let waiting = TestGate()
    webSocket.stub { stubs in
      stubs.awaitConnected = { _ in
        waiting.open()
        try await awaitCancellation()
        return false
      }
    }
    let runner = runner()
    let pass = Task { try await runner.run([.upload]) }
    try await waiting.wait()

    // When
    runner.cancelRunning()

    // Then - the lock stopped it inside the wait, and sent nothing
    #expect(try await pass.value == .stopped)
    #expect(dispatch.dispatched == [])
  }

  @Test(
    "should ask for a grant again at once when the connection was gone under the first request",
    arguments: [
      BlobControlFailure.notSent(.notConnected), .notSent(.connectionChanged),
    ])
  func asksForTheGrantAgainAtOnce(_ failure: BlobControlFailure) async throws {
    // Given - the first request met a connection that was gone, the next one a connection that is
    // up
    try await encryptedItem()
    grants.fail(failure)
    grants.grant()
    uploads.answerPut(.complete)

    // When
    let result = try await runner().run([.upload])

    // Then - asked again straight away, with no back-off in between
    #expect(result == .done)
    #expect(grants.uploadRequests.count == 2)
    #expect(sleeps.withLock { $0 } == [])
    #expect(dispatch.dispatched == [Self.messageID])
  }

  @Test("should ask for the grant again once the socket authenticates within the wait")
  func asksForTheGrantAgainOnceTheSocketAuthenticates() async throws {
    // Given - the first request met a socket that was reconnecting; it authenticates within the
    // wait
    try await encryptedItem()
    grants.fail(Self.notConnected)
    grants.grant()
    uploads.answerPut(.complete)
    webSocket.connected = false
    webSocket.stub { stubs in
      stubs.awaitConnected = { [webSocket] _ in
        webSocket.connected = true
        return true
      }
    }

    // When
    let result = try await runner().run([.upload])

    // Then
    #expect(result == .done)
    #expect(grants.uploadRequests.count == 2)
    #expect(dispatch.dispatched == [Self.messageID])
  }
}
