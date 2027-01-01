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

/// The tests of `TransferManagerTests` on resend.
extension TransferManagerTests {
  // MARK: - resend

  @Test("should resume each item of a claimed message from its first incomplete step")
  func resumesFromFirstIncompleteStep() async throws {
    // Given - a message a resend claimed back to SENDING, its items failed at different steps
    try await message()
    try await db.attachments.insertAttachments([
      testItem(
        "uploaded", Self.messageID, .failed, index: 0, paddedSize: Self.padded, localFile: "a",
        blobId: testBlobID, blobKey: Data(count: 32), digest: Data(count: 32),
        uploadedAt: Self.now - Self.day),
      testItem(
        "uploading", Self.messageID, .failed, index: 1, paddedSize: Self.padded, localFile: "b",
        blobId: "iy7Z1u_E9jHEhjwiMU7tpg", blobKey: Data(count: 32), digest: Data(count: 32),
        uploadUrl: "relay AAAAAAAAAAAAAAAAAAAAAA token"),
      testItem(
        "encrypted", Self.messageID, .failed, index: 2, paddedSize: Self.padded, localFile: "c",
        blobKey: Data(count: 32), digest: Data(count: 32)),
      testItem(
        "preparing", Self.messageID, .failed, index: 3, size: 100, sourceUri: "content://x/4"),
    ])

    // When
    let step = try await manager().resend(Self.messageID)

    // Then
    #expect(step == .transfer)
    #expect(try await state("uploaded") == TransferState.uploaded.rawValue)
    #expect(try await state("uploading") == TransferState.uploading.rawValue)
    #expect(try await state("encrypted") == TransferState.encrypted.rawValue)
    #expect(try await state("preparing") == TransferState.preparing.rawValue)
    #expect(scheduler.scheduled.count == 1)
    #expect(scheduler.scheduled.first?.prepare == true, "the preparation is asked for")
  }

  @Test("should send the descriptor with the outbox when every item is uploaded and fresh")
  func dispatchesFreshUploads() async throws {
    // Given
    try await message()
    try await db.attachments.insertAttachments([
      testItem(
        "uploaded", Self.messageID, .failed, paddedSize: Self.padded, localFile: "a",
        blobId: testBlobID, blobKey: Data(count: 32), digest: Data(count: 32),
        uploadedAt: Self.now - 28 * Self.day)
    ])

    // When
    let step = try await manager().resend(Self.messageID)

    // Then - no job: the descriptor goes now
    #expect(step == .dispatch)
    #expect(try await state("uploaded") == TransferState.uploaded.rawValue)
    #expect(scheduler.scheduled == [])
  }

  @Test("should refuse a resend once a blob is past uploaded_at plus R minus one day")
  func refusesResendPastWindow() async throws {
    // Given - a claimed message, uploaded 29 days and one hour ago, with a second item to upload
    try await message()
    try await db.attachments.insertAttachments([
      testItem(
        "uploaded", Self.messageID, .uploaded, index: 0, paddedSize: Self.padded, localFile: "a",
        blobId: testBlobID, blobKey: Data(count: 32), digest: Data(count: 32),
        uploadedAt: Self.now - 29 * Self.day - 3_600_000),
      testItem(
        "encrypted", Self.messageID, .failed, index: 1, paddedSize: Self.padded, localFile: "b",
        blobKey: Data(count: 32), digest: Data(count: 32)),
    ])

    // When
    let step = try await manager().resend(Self.messageID)

    // Then - back to FAILED, every item shown as expired before sending; nothing scheduled
    #expect(step == .expired)
    #expect(try await messageStatus() == MessageStatus.failed.rawValue)
    #expect(try await state("uploaded") == TransferState.expiredBeforeSending.rawValue)
    #expect(try await state("encrypted") == TransferState.expiredBeforeSending.rawValue)
    #expect(scheduler.scheduled == [])
  }

  /// A `FAILED` message whose one item was uploaded at `uploadedAt`, as the app leaves it: its
  /// source cleared and its grant given back at encryption, and this device's own copy of
  /// the object in `localFile`.
  func failedUploaded(
    uploadedAt: Int64, id: String = messageID, itemId: String = "uploaded",
    localFile: String = "a.nyxb"
  ) async throws {
    try FileManager.default.createDirectory(at: attachmentsDir, withIntermediateDirectories: true)
    try Data(uploadedCopy.bytes).write(to: attachmentsDir.appending(path: localFile))
    var message = testMessage(id, status: .failed)
    message.content = "The second page"
    try await db.messages.insertMessage(message)
    try await db.attachments.insertAttachments([
      testItem(
        itemId, id, .uploaded, size: uploadedCopy.size, paddedSize: uploadedCopy.paddedSize,
        localFile: localFile, blobId: testBlobID, blobKey: uploadedCopy.key,
        digest: uploadedCopy.digest, uploadedAt: uploadedAt)
    ])
  }

  @Test(
    "should reuse an uploaded blob until uploaded_at plus R minus one day by the local clock, and not from then on"
  )
  func reusesBlobWithinWindow() async throws {
    // Given - R − 1 day after the upload, less one millisecond
    let window = AppConstants.Attachments.replayWindow.wholeMilliseconds
    #expect(window == 29 * Self.day)
    try await failedUploaded(uploadedAt: Self.now)
    let manager = manager()
    now = Self.now + window - 1

    // When / Then - still within: the descriptor goes with the outbox, as a text does
    #expect(try await manager.replayOf(messageId: Self.messageID) == .send)
    #expect(try await state("uploaded") == TransferState.uploaded.rawValue)

    // When / Then - at R − 1 day: expired, and shown so
    now = Self.now + window
    #expect(try await manager.replayOf(messageId: Self.messageID) == .expired)
    #expect(try await state("uploaded") == TransferState.expiredBeforeSending.rawValue)
    #expect(try await messageStatus() == MessageStatus.failed.rawValue)

    // ...and a clock set back afterwards does not bring the blob back
    now = Self.now
    #expect(try await manager.replayOf(messageId: Self.messageID) == .expired)
  }

  @Test(
    "should resend at the window's last millisecond under the same id, and fail it back at the window"
  )
  func resendsAtLastMillisecond() async throws {
    // Given - a claimed message one millisecond inside its window
    try await message()
    try await db.attachments.insertAttachments([
      testItem(
        "uploaded", Self.messageID, .uploaded, paddedSize: Self.padded, localFile: "a",
        blobId: testBlobID, blobKey: Data(count: 32), digest: Data(count: 32),
        uploadedAt: Self.now)
    ])
    let manager = manager()
    let window = AppConstants.Attachments.replayWindow.wholeMilliseconds
    now = Self.now + window - 1

    // When / Then
    #expect(try await manager.resend(Self.messageID) == .dispatch)

    // When / Then - at the window itself
    now = Self.now + window
    #expect(try await manager.resend(Self.messageID) == .expired)
  }

  @Test("should make an account's object anew for a chat on a mailbox of a linked device")
  func resendsByTheMailbox() async throws {
    // Given - a claimed message whose item the account uploaded, in a chat now on a mailbox
    try await message()
    try await db.attachments.insertAttachments([
      testItem(
        "uploaded", Self.messageID, .uploaded, paddedSize: Self.padded, localFile: "a.nyxb",
        blobId: testBlobID, blobKey: Data(count: 32), digest: Data(count: 32),
        uploadedAt: Self.now)
    ])
    try await db.linkOnMailbox(testConversationID)
    let manager = manager()

    // When / Then - the descriptor alone would name the account's object
    #expect(try await manager.replayOf(messageId: Self.messageID) == .transfer)
    #expect(try await manager.resend(Self.messageID) == .transfer)

    // Then - it is prepared again from this device's own copy, under no blob yet
    let item = try await db.stored("uploaded")
    #expect(item.transferState == TransferState.preparing.rawValue)
    #expect(item.blobId == nil)
    #expect(item.sourceUri == "a.nyxb")
    #expect(item.blobKey != nil)
  }

  @Test("should say what a replay needs, a text, an upload, or nothing beyond the descriptor")
  func saysWhatReplayNeeds() async throws {
    // Given - a text, a message with an item still to upload, and one with every item uploaded
    try await db.messages.insertMessage(testMessage("text", status: .failed))
    try await db.messages.insertMessage(testMessage("to-upload", status: .failed))
    try await db.attachments.insertAttachments([
      testItem(
        "item-2", "to-upload", .failed, paddedSize: Self.padded, localFile: "b",
        blobKey: Data(count: 32), digest: Data(count: 32))
    ])
    try await failedUploaded(uploadedAt: Self.now - Self.day)
    let manager = manager()

    // When / Then
    #expect(try await manager.replayOf(messageId: "text") == .send)
    #expect(try await manager.replayOf(messageId: "to-upload") == .transfer)
    #expect(try await manager.replayOf(messageId: Self.messageID) == .send)
    #expect(try await state("item-2") == TransferState.failed.rawValue, "nothing moved")
  }

  @Test(
    "should send a message past its window again as a new message, encrypted again from this device's copy under a new key"
  )
  func resendsPastWindowAsNewMessage() async throws {
    // Given - uploaded 30 days ago; its source went at encryption, and this device kept its copy
    try await failedUploaded(uploadedAt: Self.now - 30 * Self.day)
    let runner = runner()
    let manager = manager(runner)

    // When
    let newId = try #require(try await manager.resendAsNew(Self.messageID))

    // Then - a new message with a new id, SENDING, at the local clock's time, in the old one's
    // place
    #expect(newId != Self.messageID)
    let replacement = try #require(try await db.messages.getMessageById(newId))
    #expect(replacement.status == MessageStatus.sending.rawValue)
    #expect(replacement.content == "The second page")
    #expect(replacement.conversationId == testConversationID)
    #expect(replacement.timestamp == Self.now)
    #expect(
      try await db.messages.getMessageById(Self.messageID) == nil,
      "the old message goes, with its rows")
    #expect(try await db.attachments.getAttachment("uploaded") == nil)
    // ...with a new item PREPARING from the copy, with nothing of the old upload
    let items = try await db.attachments.getAttachmentsForMessage(newId)
    #expect(items.count == 1)
    let item = try #require(items.first)
    #expect(item.id != "uploaded")
    #expect(item.transferState == TransferState.preparing.rawValue)
    #expect(item.sourceUri == "a.nyxb")
    #expect(item.size == 30_000)
    #expect(item.filename == "report.pdf")
    // ...listed by the media screen under the conversation and the time of the new message
    #expect(item.conversationId == testConversationID)
    #expect(item.messageTimestamp == Self.now)
    #expect(item.blobId == nil)
    #expect(item.digest == nil)
    #expect(item.localFile == nil)
    #expect(item.uploadUrl == nil)
    #expect(item.uploadedAt == nil)
    // ...which a failure before it is encrypted again takes back to PREPARING, never to the old
    // ciphertext
    var partial = item
    partial.localFile = "partial.nyxb"
    partial.transferState = TransferState.failed.rawValue
    #expect(TransferStore.firstIncompleteStep(partial) == .preparing)
    // ...handed to a preparation and a new upload
    #expect(pairs() == [[true, true]])

    // When - the preparation (PrepareService) runs
    _ = try await prepareJob(runner, manager).run([.prepare]) { _ in }

    // Then - ENCRYPTED into a new file under a new key, with a new digest
    let encrypted = try await db.stored(item.id)
    #expect(encrypted.transferState == TransferState.encrypted.rawValue)
    #expect(encrypted.sourceUri == nil)
    #expect(encrypted.localFile != "a.nyxb")
    #expect(encrypted.blobKey != uploadedCopy.key)
    #expect(encrypted.digest != uploadedCopy.digest)
    #expect(try decryptedItem(encrypted, in: noBackupDir) == uploadedContent, "the same content")
    #expect(
      !Self.exists(attachmentsDir.appending(path: "a.nyxb")),
      "the copy goes once the item is encrypted again")
    // ...and goes to a new upload
    #expect(pairs().last == [false, true])
  }

  @Test("should make one new message for a message past its window however often it is resent")
  func makesOneNewMessage() async throws {
    // Given
    try await failedUploaded(uploadedAt: Self.now - 30 * Self.day)
    let manager = manager()

    // When - a resend, then a second tap on the same message
    let first = try await manager.resendAsNew(Self.messageID)
    let second = try await manager.resendAsNew(Self.messageID)

    // Then - one new message, one preparation and upload asked for
    #expect(first != nil)
    #expect(second == nil)
    #expect(try await conversationMessageIds() == [try #require(first)])
    #expect(scheduler.scheduled.count == 1)
  }

  @Test("should send as new an item still to be encrypted from a copy it was given")
  func resendsAnItemGivenACopy() async throws {
    // Given - one item uploaded long ago, one still to encrypt from the copy a share gave it
    try await failedUploaded(uploadedAt: Self.now - 30 * Self.day)
    try Data(uploadedCopy.bytes).write(to: attachmentsDir.appending(path: "b.nyxb"))
    try await db.attachments.insertAttachments([
      testItem(
        "waiting", Self.messageID, .failed, index: 1, size: uploadedCopy.size,
        paddedSize: uploadedCopy.paddedSize, sourceUri: "b.nyxb", blobKey: uploadedCopy.key)
    ])

    // When
    let newId = try #require(try await manager().resendAsNew(Self.messageID))

    // Then
    let items = try await db.attachments.getAttachmentsForMessage(newId)
    #expect(items.map(\.sourceUri) == ["a.nyxb", "b.nyxb"])
  }

  @Test(
    "should create nothing past the window when an item has nothing left to be prepared from")
  func createsNothingWithoutSource() async throws {
    // Given - this device's copy is gone
    try await failedUploaded(uploadedAt: Self.now - 30 * Self.day)
    try FileManager.default.removeItem(at: attachmentsDir.appending(path: "a.nyxb"))
    let manager = manager()

    // When
    let newId = try await manager.resendAsNew(Self.messageID)

    // Then - the old message stays FAILED, shown as expired before sending, with the reason;
    // nothing scheduled
    #expect(newId == nil)
    #expect(try await conversationMessageIds() == [Self.messageID])
    #expect(try await messageStatus() == MessageStatus.failed.rawValue)
    #expect(try await state("uploaded") == TransferState.expiredBeforeSending.rawValue)
    #expect(
      failures.of(Self.messageID) == TransferFailure(reason: .sourceGone, retryAfterSeconds: nil))
    #expect(scheduler.scheduled == [])
  }

  @Test(
    "should leave a new message's transfer for the next foreground start while the app is in the background"
  )
  func leavesNewMessageForForeground() async throws {
    // Given
    try await failedUploaded(uploadedAt: Self.now - 30 * Self.day)
    visible.withLock { $0 = false }
    let manager = manager()

    // When
    #expect(try await manager.resendAsNew(Self.messageID) != nil)

    // Then - no job outside visibility
    #expect(scheduler.scheduled == [])

    // When - the app comes back
    visible.withLock { $0 = true }
    triggers.emit()

    // Then
    #expect(await waitUntil { !scheduler.scheduled.isEmpty })
    #expect(pairs() == [[true, true]])
  }

  @Test("should not send a message within its window as a new one")
  func keepsMessageWithinWindow() async throws {
    // Given
    try await failedUploaded(uploadedAt: Self.now - Self.day)

    // When / Then - a resend under the same id takes it
    #expect(try await manager().resendAsNew(Self.messageID) == nil)
    #expect(try await conversationMessageIds() == [Self.messageID])
    #expect(try await state("uploaded") == TransferState.uploaded.rawValue)
  }

  @Test(
    "should leave a replay's job for the next foreground start while the app is in the background"
  )
  func leavesReplayForForeground() async throws {
    // Given - a claimed message with an item still to upload, the app in the background
    try await message()
    try await encrypted()
    visible.withLock { $0 = false }
    let manager = manager()

    // When
    let step = try await manager.resend(Self.messageID)

    // Then - no replay starts a job in the background
    #expect(step == .transfer)
    #expect(try await state("item-1") == TransferState.encrypted.rawValue)
    #expect(scheduler.scheduled == [])

    // When - the app comes back
    visible.withLock { $0 = true }
    triggers.emit()

    // Then - the reschedule reads the queue first
    #expect(await waitUntil { !scheduler.scheduled.isEmpty })
    #expect(scheduler.scheduled.count == 1)
  }
}
