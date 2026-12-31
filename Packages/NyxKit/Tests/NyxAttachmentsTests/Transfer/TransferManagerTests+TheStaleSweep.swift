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

/// The tests of `TransferManagerTests` on the stale sweep; cancel; failures told.
extension TransferManagerTests {
  // MARK: - the stale sweep

  /// A received message with one item mid-download, its `.part` on disk.
  func downloadingItem() async throws -> URL {
    try await db.messages.insertMessage(testReceivedMessage("received-1"))
    try await db.attachments.insertAttachments([
      testReceivedItem(
        "downloading", "received-1", .downloading, sealed, blobId: "dOWNLOADINGdOWNLOADING",
        localFile: "d.nyxb")
    ])
    return try ciphertextFile(attachmentsDir, "d.nyxb.part", 100)
  }

  @Test("should empty export at the lock before its first suspension")
  func emptiesExportBeforeSuspending() async throws {
    // Given - a copy handed to another app, and a tmp/ leftover
    let copy = try exports.exported()
    let leftover = try ciphertextFile(tmpDir, "recording.mp4", 100)
    let cleanup = lockCleanup(manager())

    // When - the lock's part that cannot wait
    await MainActor.run { cleanup.onLocked() }

    // Then - export/ is empty before anything suspends, tmp/ is emptied after
    #expect(!Self.exists(copy))
    #expect(Self.exists(leftover))
    try await cleanup.finishAfterLock()
    #expect(!Self.exists(leftover))
  }

  @Test("should pause and release the real players at the lock")
  @MainActor
  func lockReleasesRealPlayers() async throws {
    // Given - a player holding a voice note, playing
    let players = AttachmentPlayers()
    let player = AVPlayer(playerItem: AVPlayerItem(url: db.folder.url.appending(path: "a.m4a")))
    players.register(player)
    player.play()
    #expect(players.count == 1)

    // When - the lock deadline passes, over `AttachmentPlayers` itself
    try await lock(lockCleanup(manager(), players: players))

    // Then - paused, its item gone, and forgotten
    #expect(player.rate == 0)
    #expect(player.currentItem == nil)
    #expect(players.count == 0)
  }

  @Test("should empty the real image memory cache at the lock")
  @MainActor
  func lockClearsRealImageCache() async throws {
    // Given - a decoded image in the memory cache
    let imageCache = AttachmentMemoryCache()
    let image = try #require(TestFrames.decode(try TestFrames.sensorFrame()))
    imageCache.put(AttachmentMemoryCache.Entry(image: image, isSampled: false), "item-1")
    #expect(imageCache.entry("item-1") != nil)

    // When - the lock deadline passes, over `AttachmentMemoryCache` itself
    try await lock(lockCleanup(manager(), imageCache: imageCache))

    // Then - empty, and a request still running sees the generation moved
    #expect(imageCache.entry("item-1") == nil)
    #expect(imageCache.generation == 1)
  }

  @Test("should empty the real export directory at the lock and stop its timers")
  func lockSweepsRealExportDirectory() async throws {
    // Given - a copy handed to another app, its 10 minutes running, in a directory outside the
    // tmp/ the lock empties too
    let clock = TestClock()
    let directory = db.folder.url.appending(path: "exports", directoryHint: .isDirectory)
    let exports = ExportDirectory(
      directory: directory, clock: clock, wallNow: { Date() }, elapsedRealtime: { .zero })
    let copy = try exports.newFile("pdf")
    try Data(repeating: 1, count: 100).write(to: copy)
    exports.track(copy, copy)
    #expect(await clock.waitForSleepers(1))
    #expect(exports.isServable(copy))

    // When - the lock deadline passes, over `ExportDirectory` itself
    try await lock(lockCleanup(manager(), exports: exports))

    // Then - the directory empty, the copy no longer served, its timer stopped
    #expect(Self.names(directory) == [])
    #expect(!exports.isServable(copy))
    #expect(await waitUntil { clock.sleeperCount == 0 })
  }

  @Test("should empty export after a PIN, and leave it until the session is usable")
  func emptiesExportAfterPin() async throws {
    // Given - a copy left by a process that died before its timer
    let copy = try exports.exported()
    session.usable = false

    // When - a PIN that finds no usable session
    try await manager().rescheduleAfterPin()

    // Then
    #expect(Self.exists(copy))

    // When
    session.usable = true
    try await manager().rescheduleAfterPin()

    // Then
    #expect(!Self.exists(copy))
    #expect(exports.names == [])
  }

  @Test("should empty export at a logout")
  func emptiesExportAtLogout() async throws {
    let copy = try exports.exported()

    try await manager().stopAtLogout()

    #expect(!Self.exists(copy))
  }

  @Test("should touch no file and no row after a PIN until the session is usable")
  func touchesNothingWithoutSession() async throws {
    // Given - an orphan, a tmp/ leftover and a message past its window
    let orphan = try ciphertextFile(attachmentsDir, "orphan.nyxb", 100)
    let leftover = try ciphertextFile(tmpDir, "recording.mp4", 100)
    try await failedUploaded(uploadedAt: Self.now - 30 * Self.day)
    session.usable = false

    // When
    try await manager().rescheduleAfterPin()

    // Then
    #expect(Self.exists(orphan))
    #expect(Self.exists(leftover))
    #expect(referenceReads.withLock { $0 } == 0)
    #expect(try await state("uploaded") == TransferState.uploaded.rawValue)
    #expect(scheduler.scheduled == [])
  }

  @Test(
    "should sweep the files no row references, and mark what is past its window, after the PIN, leaving tmp alone"
  )
  func sweepsAfterPin() async throws {
    // Given - a referenced file, a download's part, an orphan, a voice note being recorded into
    // tmp/ (the PIN's sweep waits for Navia), and a message past its window
    try await failedUploaded(uploadedAt: Self.now - 30 * Self.day)
    let referenced = try ciphertextFile(attachmentsDir, "a.nyxb", 100)
    let part = try await downloadingItem()
    let orphan = try ciphertextFile(attachmentsDir, "orphan.nyxb", 100)
    let recording = try ciphertextFile(tmpDir, "recording.m4a", 100)

    // When
    try await manager().rescheduleAfterPin()

    // Then - the referenced file, the part and the recording kept; the orphan gone
    #expect(Self.exists(referenced))
    #expect(Self.exists(part))
    #expect(!Self.exists(orphan))
    #expect(Self.exists(recording))
    // ...the expired message marked, the download left to the receive path
    #expect(try await state("uploaded") == TransferState.expiredBeforeSending.rawValue)
    #expect(try await messageStatus() == MessageStatus.failed.rawValue)
    #expect(try await state("downloading") == TransferState.downloading.rawValue)
  }

  @Test(
    "should mark only FAILED messages past their window, leaving fresh, sending and received ones")
  func marksOnlyExpiredFailedMessages() async throws {
    // Given
    try await failedUploaded(
      uploadedAt: Self.now - 29 * Self.day, id: "expired", itemId: "expired-item")
    try await failedUploaded(
      uploadedAt: Self.now - 29 * Self.day + 1, id: "fresh", itemId: "fresh-item",
      localFile: "f.nyxb")
    try await db.messages.insertMessage(testMessage("sending", status: .sending))
    try await db.attachments.insertAttachments([
      testItem(
        "sending-item", "sending", .uploaded, blobId: testBlobID,
        uploadedAt: Self.now - 40 * Self.day)
    ])
    _ = try await downloadingItem()

    // When
    try await manager().rescheduleAfterPin()

    // Then
    #expect(try await state("expired-item") == TransferState.expiredBeforeSending.rawValue)
    #expect(try await state("fresh-item") == TransferState.uploaded.rawValue)
    #expect(try await state("sending-item") == TransferState.uploaded.rawValue)
    #expect(try await state("downloading") == TransferState.downloading.rawValue)
  }

  @Test("should read no row at the lock, and sweep and mark again at the next PIN")
  func readsNoRowAtLock() async throws {
    // Given - a PIN's sweep, then a file no row names (as a crash leaves), a tmp/ leftover, and
    // a message whose window ran out since
    try await failedUploaded(uploadedAt: Self.now - Self.day)
    let referenced = attachmentsDir.appending(path: "a.nyxb")
    let manager = manager()
    try await manager.rescheduleAfterPin()
    let draft = try ciphertextFile(attachmentsDir, "draft.nyxb", 100)
    let leftover = try ciphertextFile(tmpDir, "recording.mp4", 100)
    now = Self.now + 28 * Self.day
    referenceReads.withLock { $0 = 0 }

    // When - the lock, with the session no longer usable
    session.usable = false
    try await lock(lockCleanup(manager))

    // Then - tmp/ only: no row read, no attachment file deleted, nothing marked
    #expect(!Self.exists(leftover))
    #expect(referenceReads.withLock { $0 } == 0)
    #expect(Self.exists(draft))
    #expect(try await state("uploaded") == TransferState.uploaded.rawValue)

    // When - the next PIN
    session.usable = true
    try await manager.rescheduleAfterPin()

    // Then - it sweeps again, though this process swept before, and marks
    #expect(!Self.exists(draft))
    #expect(Self.exists(referenced))
    #expect(try await state("uploaded") == TransferState.expiredBeforeSending.rawValue)
  }

  @Test("should drop a voice draft's key and delete its file at the lock, so it cannot be sent")
  func dropsVoiceDraftAtLock() async throws {
    // Given - a PIN's sweep, then a voice note encrypted into a draft the composer still holds
    let files = files()
    let manager = manager(files: files)
    try await manager.rescheduleAfterPin()
    let keys = KeysMade()
    let drafts = drafts(files) { keys.make() }
    let draft = try await voiceDraft(files, drafts)
    let draftFile = attachmentsDir.appending(path: draft.localFile)
    #expect(Self.exists(draftFile))

    // When - the lock
    session.usable = false
    try await lock(lockCleanup(manager, drafts: drafts))

    // Then - the key zeroed and the file gone at once, before any PIN; nothing is left to send
    #expect(keys.keys.count == 1)
    #expect(keys.keys.first?.withUnsafeBytes { $0.allSatisfy { $0 == 0 } } == true)
    #expect(!Self.exists(draftFile))
    #expect(draft.take() == nil)
  }

  @Test("should end a voice note being recorded at the lock, and delete it")
  func endsRecordingAtLock() async throws {
    // Given - the microphone records into tmp/ as the lock comes
    let files = files()
    let source = HeldMicrophone()
    let recorder = VoiceRecorder(
      openSource: { source }, newEncoder: { SilentEncoder() },
      newTmpFile: { try files.newTmpFile() })
    #expect(try await recorder.start() == .started)
    #expect(Self.names(tmpDir).count == 1)

    // When
    try await lock(lockCleanup(manager(files: files), recorder: recorder))

    // Then - the microphone is released and no plaintext is left
    #expect(source.released)
    #expect(Self.names(tmpDir) == [])
  }

  @Test("should leave tmp/ alone when a PIN cancels the lock's teardown during the discard")
  func leavesTmpWhenPinCancelsTeardown() async throws {
    // Given - a voice note whose ending holds the discard, and a tmp/ leftover made after the
    // recording's file (the first file of the process empties tmp/)
    let files = files()
    let encoder = HeldEncoder()
    let recorder = VoiceRecorder(
      openSource: { HeldMicrophone() }, newEncoder: { encoder },
      newTmpFile: { try files.newTmpFile() })
    #expect(try await recorder.start() == .started)
    let leftover = try ciphertextFile(tmpDir, "leftover.mp4", 100)
    let cleanup = lockCleanup(manager(files: files), recorder: recorder)
    await MainActor.run { cleanup.onLocked() }
    let teardown = Task { try await cleanup.finishAfterLock() }
    #expect(await waitUntil { encoder.finishing })

    // When - the PIN cancels the teardown, and only then the discard ends
    teardown.cancel()
    encoder.letFinish()

    // Then - the cancellation comes out, and tmp/ keeps what the discard did not delete
    await #expect(throws: CancellationError.self) { try await teardown.value }
    #expect(Self.exists(leftover))
    #expect(Self.names(tmpDir) == ["leftover.mp4"])
  }

  @Test("should keep a voice draft made before the PIN's first sweep, so it can still be sent")
  func keepsEarlyVoiceDraft() async throws {
    // Given - a cold start: a note recorded and encrypted while Navia is still opening
    let files = files()
    let manager = manager(files: files)
    let draft = try await voiceDraft(files, drafts(files))
    let draftFile = attachmentsDir.appending(path: draft.localFile)

    // When - Navia is open, and the PIN's sweep runs
    try await manager.rescheduleAfterPin()

    // Then
    #expect(Self.exists(draftFile))
    #expect(draft.take() != nil)
  }

  @Test(
    "should leave the attachment files and rows alone at a lock with no usable session before it")
  func leavesFilesAloneAtEarlyLock() async throws {
    // Given - no PIN reached the transfer layer in this process
    let orphan = try ciphertextFile(attachmentsDir, "orphan.nyxb", 100)
    let leftover = try ciphertextFile(tmpDir, "recording.mp4", 100)

    // When
    try await lock(lockCleanup(manager()))

    // Then - tmp/ only, which reads no row
    #expect(!Self.exists(leftover))
    #expect(Self.exists(orphan))
    #expect(referenceReads.withLock { $0 } == 0)
  }

  // MARK: - cancel

  @Test("should delete the uploaded blobs first, then the rows and the files")
  func deletesBlobsBeforeRows() async throws {
    // Given - one item uploaded, one still to upload
    try await message()
    let uploaded = try ciphertextFile(attachmentsDir, "a.nyxb", 100)
    let pending = try ciphertextFile(attachmentsDir, "b.nyxb", 100)
    try await db.attachments.insertAttachments([
      testItem(
        "uploaded", Self.messageID, .uploaded, index: 0, localFile: "a.nyxb", blobId: testBlobID,
        uploadedAt: Self.now),
      testItem("encrypted", Self.messageID, .encrypted, index: 1, localFile: "b.nyxb"),
    ])
    let rowsAtDelete = OSAllocatedUnfairLock(initialState: [Bool]())
    let messages = db.messages
    grants.onDelete { _ in
      let present = try await messages.getMessageById(Self.messageID) != nil
      rowsAtDelete.withLock { $0.append(present) }
    }

    // When
    let cancelled = try await manager().cancel(messageId: Self.messageID)

    // Then
    #expect(cancelled)
    #expect(grants.deleted == [testBlobID])
    #expect(
      rowsAtDelete.withLock { $0 } == [true],
      "the rows were still there while the blob was deleted")
    #expect(try await db.messages.getMessageById(Self.messageID) == nil)
    #expect(try await db.attachments.getAttachmentsForMessage(Self.messageID).isEmpty)
    #expect(!Self.exists(uploaded))
    #expect(!Self.exists(pending))
  }

  @Test("a cancel asks for no blob uploaded before the chat moved to its mailbox")
  func cancelLeavesBlobsFromBeforeTheMove() async throws {
    try await message()
    try ciphertextFile(attachmentsDir, "a.nyxb", 100)
    try await db.attachments.insertAttachments([
      testItem(
        "uploaded", Self.messageID, .uploaded, localFile: "a.nyxb", blobId: testBlobID,
        uploadedAt: Self.now)
    ])
    let chat = try #require(try await db.messages.getMessageById(Self.messageID)).conversationId
    let mailboxes = MailboxStore(database: db.database)
    try await mailboxes.insert(MailboxRecord(did: "mbx", wakeKey: Data(count: 32)))
    try await mailboxes.bindRotation(did: "mbx", conversation: chat, oldDid: "old")
    try await mailboxes.confirmRotation(did: "mbx", closeOldAt: Int64.max, confirmedAt: Self.now)

    let cancelled = try await manager().cancel(messageId: Self.messageID)

    // Neither account is asked: the mailbox must not name it, and it expires
    #expect(cancelled)
    #expect(grants.deleted.isEmpty)
    #expect(whistleGrants.deleted.isEmpty)
  }

  @Test("should cancel a whistle message's blobs on its own lane, and stop its pass")
  func cancelsWhistleBlobsOnItsLane() async throws {
    // Given - an uploaded item of a message in a whistle thread
    try await db.conversations.insertConversation(testConversation("whistle-1", type: .whistle))
    try await db.messages.insertMessage(
      testMessage(Self.messageID, status: .sending, conversationId: "whistle-1"))
    try ciphertextFile(attachmentsDir, "a.nyxb", 100)
    try await db.attachments.insertAttachments([
      testItem(
        "uploaded", Self.messageID, .uploaded, localFile: "a.nyxb", blobId: testBlobID,
        uploadedAt: Self.now, conversationId: "whistle-1")
    ])

    // When
    let cancelled = try await manager().cancel(messageId: Self.messageID)

    // Then - the delete went on the whistle account's link, never the main socket
    #expect(cancelled)
    #expect(whistleGrants.deleted == [testBlobID])
    #expect(grants.deleted.isEmpty)
    #expect(lanes.asked == ["whistle-1"])
    #expect(whistleTransfers.cancelled == [Self.messageID])
  }

  @Test("should delete nothing of a cancelled whistle message whose thread has no lane")
  func cancelsWhistleBlobsWithoutLane() async throws {
    // Given
    lanes.lane = nil
    try await db.conversations.insertConversation(testConversation("whistle-1", type: .whistle))
    try await db.messages.insertMessage(
      testMessage(Self.messageID, status: .sending, conversationId: "whistle-1"))
    try await db.attachments.insertAttachments([
      testItem(
        "uploaded", Self.messageID, .uploaded, blobId: testBlobID, uploadedAt: Self.now,
        conversationId: "whistle-1")
    ])

    // When
    let cancelled = try await manager().cancel(messageId: Self.messageID)

    // Then - the rows go, and no grant is asked on the main socket
    #expect(cancelled)
    #expect(grants.deleted.isEmpty)
    #expect(try await db.messages.getMessageById(Self.messageID) == nil)
  }

  @Test("a cancel of a message with no known lane asks no grant")
  func cancelWithoutKnownLane() async throws {
    // Given - a conversation of a kind this build does not know
    var unknown = testConversation("unknown-1")
    unknown.type = "unknown_kind"
    try await db.conversations.insertConversation(unknown)
    try await db.messages.insertMessage(
      testMessage(Self.messageID, status: .sending, conversationId: "unknown-1"))
    try await db.attachments.insertAttachments([
      testItem(
        "uploaded", Self.messageID, .uploaded, blobId: testBlobID, uploadedAt: Self.now,
        conversationId: "unknown-1")
    ])

    // When
    let cancelled = try await manager().cancel(messageId: Self.messageID)

    // Then - nothing is deleted, on either link
    #expect(!cancelled)
    #expect(grants.deleted.isEmpty)
    #expect(whistleGrants.deleted.isEmpty)
    #expect(try await db.messages.getMessageById(Self.messageID) != nil)
  }

  @Test(
    "should delete this device's copy with a cancelled message still to encrypt again from it")
  func deletesOwnCopyOnCancel() async throws {
    // Given - a message sent again past its window, its item not encrypted again yet
    try await message()
    let copy = try ciphertextFile(attachmentsDir, "a.nyxb", 100)
    try await db.attachments.insertAttachments([
      testItem(
        "item-1", Self.messageID, .preparing, size: 30_000, paddedSize: Self.padded,
        sourceUri: "a.nyxb", blobKey: Data(count: 32))
    ])

    // When
    #expect(try await manager().cancel(messageId: Self.messageID))

    // Then
    #expect(try await db.messages.getMessageById(Self.messageID) == nil)
    #expect(!Self.exists(copy))
  }

  @Test(
    "should let go of the picked sources of the items not yet encrypted once the rows are gone")
  func releasesPickedSourcesOnCancel() async throws {
    // Given - a camera recording and a picked photo still preparing, and an item encrypted
    try await message()
    try await db.attachments.insertAttachments([
      testItem(
        "recording", Self.messageID, .preparing, index: 0,
        sourceUri: "file:///no_backup/tmp/3f1c2a.mp4"),
      testItem("photo", Self.messageID, .preparing, index: 1, sourceUri: "content://x/1"),
      testItem(
        "encrypted", Self.messageID, .encrypted, index: 2, localFile: "b.nyxb",
        blobKey: Data(count: 32), digest: Data(count: 32)),
    ])

    // When
    #expect(try await manager().cancel(messageId: Self.messageID))

    // Then
    #expect(sources.released == ["file:///no_backup/tmp/3f1c2a.mp4", "content://x/1"])
  }

  @Test("should delete the raw camera recording of a cancelled message still preparing it")
  func deletesCameraRecordingOnCancel() async throws {
    // Given - a recording the camera made, its item still preparing
    let files = files()
    let videos = CameraVideos(files: files)
    let cameraSources = CapturedFrameSources(
      provider: FakeAttachmentSources(), frames: CapturedFrames(mediaQuality: FixedMediaQuality()),
      videos: videos)
    let recording = try #require(try await videos.newRecording())
    try Data(repeating: 1, count: 1_000).write(to: URL(filePath: recording.filePath))
    try await message()
    try await db.attachments.insertAttachments([
      testItem("recording", Self.messageID, .preparing, sourceUri: recording.sourceUri)
    ])

    // When
    #expect(
      try await manager(files: files, sources: cameraSources).cancel(messageId: Self.messageID))

    // Then
    #expect(!videos.isKept(recording.sourceUri))
    #expect(!FileManager.default.fileExists(atPath: recording.filePath))
  }

  @Test("should cancel nothing once the descriptor has left")
  func cancelsNothingAfterDescriptor() async throws {
    // Given
    try await message(.sent)
    try await db.attachments.insertAttachments([
      testItem("uploaded", Self.messageID, .uploaded, blobId: testBlobID, uploadedAt: Self.now)
    ])

    // When
    let cancelled = try await manager().cancel(messageId: Self.messageID)

    // Then
    #expect(!cancelled)
    #expect(grants.deleted == [])
    #expect(try await db.messages.getMessageById(Self.messageID) != nil)
  }

  // MARK: - failures told

  @Test(
    "should tell the failures that have a line as they are recorded, and drop them when cleared")
  func tellsFailuresWithLines() async throws {
    // Given - a chat listening
    let manager = manager()
    let told = OSAllocatedUnfairLock(initialState: [[String: AttachmentSendFailure]]())
    let listening = Task {
      for await failures in manager.sendFailures { told.withLock { $0.append(failures) } }
    }
    defer { listening.cancel() }
    #expect(await waitUntil { told.withLock { $0.last } == [:] })

    // When - a daily limit, and a refusal the attachments protocol gives no line for
    failures.record(
      Self.messageID, TransferFailure(reason: .dailyLimit, retryAfterSeconds: 86_400))
    failures.record("refused", TransferFailure(reason: .refused, retryAfterSeconds: nil))

    // Then - the limit by its line; the refusal stays "Not sent"
    #expect(await waitUntil { told.withLock { $0.last } == [Self.messageID: .dailyLimit] })

    // When - the message is sent again, or cancelled
    failures.clear(Self.messageID)

    // Then
    #expect(await waitUntil { told.withLock { $0.last } == [:] })
  }

  @Test("should tell every reason by its line, and leave out the ones without one")
  func tellsEveryReason() async throws {
    let manager = manager()
    let told = OSAllocatedUnfairLock(initialState: [[String: AttachmentSendFailure]]())
    let listening = Task {
      for await failures in manager.sendFailures { told.withLock { $0.append(failures) } }
    }
    defer { listening.cancel() }
    for reason in SendFailure.allCases {
      failures.record(
        "message-\(reason.rawValue)", TransferFailure(reason: reason, retryAfterSeconds: nil))
    }

    let expected: [String: AttachmentSendFailure] = [
      "message-SOURCE_GONE": .sourceGone,
      "message-TOO_LARGE": .tooLarge,
      "message-TOO_LONG": .tooLong,
      "message-PREPARE_FAILED": .prepareFailed,
      "message-ATTACHMENTS_UNAVAILABLE": .serverUnavailable,
      "message-DAILY_LIMIT": .dailyLimit,
      "message-NOT_ACCEPTED": .notAccepted,
    ]
    #expect(await waitUntil { told.withLock { $0.last } == expected })
  }
}
