import Foundation
import NyxBlobCrypto
import NyxDomain
import NyxFoundation
import NyxPersistence
import NyxProtocol
import NyxTestSupport
import Testing
import os

@testable import NyxAttachments

/// Step 3 of the send pipeline (`docs/protocols/attachments.md`, "On the device"), against fakes of
/// the grant requests and the HTTP calls: a grant, then the resumable upload, each step stored so
/// it resumes from what the host persisted; and every refusal sorted into permanent, transient, or
/// a wait for the next connection. The port of nyx-android's `ItemUploaderTest`, case for case,
/// over the real SQLCipher database.
@Suite(.timeLimit(.minutes(1)))
final class ItemUploaderTests: Sendable {
  static let messageID = "message-1"
  static let whistleID = "whistle-1"
  static let whistleMessageID = "whistle-message-1"
  static let itemID = "item-1"
  static let localFile = "local.nyxb"
  static let now: Int64 = 1_700_000_000_000
  static let mib: Int64 = 1024 * 1024

  let db: TransferTestDatabase
  let store: TransferStore
  let noBackupDir: URL
  let grants = FakeBlobGrants()
  let uploads = FakeBlobUploads()
  let whistleGrants = FakeBlobGrants()
  let whistleUploads = FakeBlobUploads()
  let lanes = FakeWhistleBlobLanes()
  let whistles = FakeWhistleAttachmentsRepository()
  let supports = OSAllocatedUnfairLock(initialState: [String: PeerAttachmentSupport]())
  let session = FakeSessionUsable()

  init() async throws {
    db = try TransferTestDatabase()
    store = db.transferStore()
    noBackupDir = db.folder.url.appending(path: "no_backup", directoryHint: .isDirectory)
    try await db.conversations.insertConversation(testConversation())
    try await db.messages.insertMessage(testMessage(Self.messageID))
    lanes.lane = BlobLane(
      grants: whistleGrants, uploads: whistleUploads, downloads: FakeBlobDownloads())
    let supports = supports
    whistles.stub { $0.support = { id in supports.withLock { $0[id] } ?? .unknown } }
  }

  private func uploader() -> ItemUploader {
    ItemUploader(
      store: store, grants: grants, uploads: uploads, files: testFileStore(noBackupDir),
      session: session, whistles: whistles, whistleLanes: lanes, clock: { Self.now })
  }

  /// An `ENCRYPTED` item of `paddedSize` with its file on disk.
  @discardableResult
  private func encrypted(
    paddedSize: Int64 = 30_720, messageId: String = messageID, kind: AttachmentKind = .file
  ) async throws -> AttachmentRecord {
    let conversationId = messageId == Self.whistleMessageID ? Self.whistleID : testConversationID
    try ciphertextFile(
      noBackupDir.appending(path: "attachments"), Self.localFile,
      try NyxBlob.ciphertextSize(paddedSize: paddedSize))
    var row = testItem(
      Self.itemID, messageId, .encrypted, size: paddedSize - 10, paddedSize: paddedSize,
      localFile: Self.localFile, blobKey: Data(repeating: 1, count: 32),
      digest: Data(repeating: 2, count: 32), conversationId: conversationId)
    row.kind = kind.rawValue
    try await db.attachments.insertAttachments([row])
    return row
  }

  private func stored() async throws -> AttachmentRecord { try await db.stored(Self.itemID) }

  private func request(_ size: Int64, _ transports: [BlobTransport])
    -> FakeBlobGrants.UploadRequest
  {
    FakeBlobGrants.UploadRequest(ciphertextSize: size, transports: transports)
  }

  @Test("should ask for a grant of the exact object size, put the object, and become UPLOADED")
  func uploadsSmallObject() async throws {
    // Given
    let row = try await encrypted()
    let ciphertextSize = try NyxBlob.ciphertextSize(paddedSize: row.paddedSize)
    grants.grant()
    uploads.answerPut(.complete)

    // When
    let outcome = try await uploader().upload(row)

    // Then - one grant for ct_size over relay, one PUT of the whole small object
    #expect(grants.uploadRequests == [request(ciphertextSize, [.relay])])
    #expect(uploads.calls == [.init(0, ciphertextSize)])
    let item = try await stored()
    #expect(outcome == .uploaded(item))
    #expect(item.transferState == TransferState.uploaded.rawValue)
    #expect(item.blobId == testBlobID)
    #expect(item.uploadedAt == Self.now)
    #expect(item.transferredBytes == ciphertextSize)
    #expect(item.uploadUrl == nil, "the session is a capability, cleared once complete")
  }

  // MARK: - Whistle threads

  @Test("should ask a whistle thread's upload over the relay only")
  func whistleOverRelay() async throws {
    // Given - an item of a whistle thread whose organisation takes it
    try await givenWhistleMessage(.supported(receive: [.file], maxBytes: 104_857_600))
    let row = try await encrypted(messageId: Self.whistleMessageID)
    grantRelay(whistleGrants)
    whistleUploads.answerPut(.complete)

    // When
    let outcome = try await uploader().upload(row)

    // Then - the grant and the bytes went by the thread's lane, and nothing by the main account's
    #expect(
      whistleGrants.uploadRequests == [
        request(try NyxBlob.ciphertextSize(paddedSize: row.paddedSize), [.relay])
      ])
    #expect(grants.uploadRequests.isEmpty)
    #expect(uploads.calls.isEmpty)
    #expect(lanes.asked == [Self.whistleID])
    guard case .uploaded(let item) = outcome else {
      Issue.record("not uploaded: \(outcome)")
      return
    }
    #expect(item.transferState == TransferState.uploaded.rawValue)
  }

  @Test("should fail a whistle item before any grant when its thread has no lane, never the main")
  func whistleWithoutLaneStaysOffTheMainLane() async throws {
    // Given - an item the organisation's accept lists, in a thread whose account has no lane
    lanes.lane = nil
    try await givenWhistleMessage(.supported(receive: [.file], maxBytes: 104_857_600))
    let row = try await encrypted(messageId: Self.whistleMessageID)
    grantRelay(grants)
    uploads.answerPut(.complete)

    // When
    let outcome = try await uploader().upload(row)

    // Then - no grant on the main socket and no PUT to the clearnet relay
    #expect(outcome == .failed(.notAccepted))
    #expect(grants.uploadRequests.isEmpty)
    #expect(uploads.calls.isEmpty)
    #expect(lanes.asked == [Self.whistleID])
  }

  @Test("should never upload an item of the note to self, and ask for no grant")
  func noteToSelfStaysOnTheDevice() async throws {
    try await db.conversations.insertConversation(testConversation("note-1", type: .noteToSelf))
    try await db.messages.insertMessage(testMessage("note-message", conversationId: "note-1"))
    let row = try await encrypted(messageId: "note-message")
    grants.grant()
    uploads.answerPut(.complete)

    let outcome = try await uploader().upload(row)

    #expect(outcome == .gone)
    #expect(grants.uploadRequests.isEmpty)
    #expect(uploads.calls.isEmpty)
  }

  @Test("should not ask for a whistle lane for a direct thread's item")
  func directItemAsksNoLane() async throws {
    // Given
    let row = try await encrypted()
    grants.grant()
    uploads.answerPut(.complete)

    // When
    let outcome = try await uploader().upload(row)

    // Then
    guard case .uploaded = outcome else {
      Issue.record("not uploaded: \(outcome)")
      return
    }
    #expect(lanes.asked.isEmpty)
    #expect(whistleGrants.uploadRequests.isEmpty)
  }

  @Test("should fail a whistle item its organisation does not take, before any grant")
  func whistleNotTaken() async throws {
    // A kind the thread does not receive, a padded size over its max_bytes, a thread that lists no
    // attachments, a thread with nothing on record
    let cases: [(PeerAttachmentSupport, AttachmentKind)] = [
      (.supported(receive: [.image], maxBytes: 104_857_600), .file),
      (.supported(receive: [.image], maxBytes: 30_719), .image),
      (.unsupported, .image),
      (.unknown, .image),
    ]
    for (support, kind) in cases {
      _ = try await db.attachments.deleteForMessage(Self.whistleMessageID)
      try await givenWhistleMessage(support)
      let row = try await encrypted(
        paddedSize: 30_720, messageId: Self.whistleMessageID, kind: kind)

      // When
      let outcome = try await uploader().upload(row)

      // Then
      #expect(outcome == .failed(.notAccepted), "\(support), \(kind)")
    }
    #expect(whistleGrants.uploadRequests.isEmpty)
    #expect(grants.uploadRequests.isEmpty)
  }

  @Test("should upload a whistle image whose padded size is exactly the thread's max_bytes")
  func whistleAtMaxBytes() async throws {
    // Given
    try await givenWhistleMessage(.supported(receive: [.image], maxBytes: 30_720))
    let row = try await encrypted(
      paddedSize: 30_720, messageId: Self.whistleMessageID, kind: .image)
    grantRelay(whistleGrants)
    whistleUploads.answerPut(.complete)

    // When
    let outcome = try await uploader().upload(row)

    // Then
    #expect(whistleGrants.uploadRequests.map(\.transports) == [[.relay]])
    guard case .uploaded = outcome else {
      Issue.record("not uploaded: \(outcome)")
      return
    }
  }

  /// A relay upload grant: a handle and a token for a day.
  private func grantRelay(_ grants: FakeBlobGrants) {
    grants.answerUpload(
      .success(
        BlobUploadGrant(
          blobId: testBlobID, target: testRelayTarget, validForSeconds: 86_400, retentionDays: 30)))
  }

  private func givenWhistleMessage(_ support: PeerAttachmentSupport) async throws {
    if try await db.conversations.getConversationById(Self.whistleID) == nil {
      try await db.conversations.insertConversation(
        testConversation(Self.whistleID, type: .whistle))
      try await db.messages.insertMessage(
        testMessage(Self.whistleMessageID, conversationId: Self.whistleID))
    }
    supports.withLock { $0[Self.whistleID] = support }
  }

  @Test("should upload a large object in chunks and go on from the offset each 308 reports")
  func uploadsInChunks() async throws {
    // Given - over 16 MiB, so three chunks; the host keeps only 5 MiB of the first
    let row = try await encrypted(paddedSize: 20 * Self.mib)
    let ciphertextSize = try NyxBlob.ciphertextSize(paddedSize: row.paddedSize)
    grants.grant()
    uploads.answerPut(.incomplete(persistedBytes: 5 * Self.mib))
    uploads.answerPut(.incomplete(persistedBytes: 5 * Self.mib + 8 * Self.mib))
    uploads.answerPut(.complete)

    // When
    let outcome = try await uploader().upload(row)

    // Then - each chunk starts where the host said it stands
    #expect(
      uploads.calls == [
        .init(0, 8 * Self.mib), .init(5 * Self.mib, 8 * Self.mib),
        .init(13 * Self.mib, ciphertextSize - 13 * Self.mib),
      ])
    guard case .uploaded(let item) = outcome else {
      Issue.record("not uploaded: \(outcome)")
      return
    }
    #expect(item.transferState == TransferState.uploaded.rawValue)
  }

  @Test("should resume an upload stored as UPLOADING from the offset the status query reports")
  func resumesFromStatusQuery() async throws {
    // Given - a process death after the grant and part of the upload
    var row = try await encrypted(paddedSize: 10 * Self.mib)
    row.transferState = TransferState.uploading.rawValue
    row.blobId = testBlobID
    row.uploadUrl = UploadSession.encode(testRelayTarget)
    row.transferredBytes = 8 * Self.mib
    _ = try await db.attachments.updateAttachment(row)
    let ciphertextSize = try NyxBlob.ciphertextSize(paddedSize: row.paddedSize)
    uploads.answerQuery(.incomplete(persistedBytes: 6 * Self.mib))
    uploads.answerPut(.complete)

    // When
    let outcome = try await uploader().upload(row)

    // Then - no new grant; the status query first, then the rest from the persisted offset
    #expect(grants.uploadRequests.isEmpty)
    #expect(uploads.calls == [.init(-1, 0), .init(6 * Self.mib, ciphertextSize - 6 * Self.mib)])
    guard case .uploaded(let item) = outcome else {
      Issue.record("not uploaded: \(outcome)")
      return
    }
    #expect(item.transferState == TransferState.uploaded.rawValue)
  }

  @Test("should store the offset after a chunk, so a network failure resumes from it")
  func storesTheOffset() async throws {
    // Given
    let row = try await encrypted(paddedSize: 10 * Self.mib)
    grants.grant()
    uploads.answerPut(.incomplete(persistedBytes: 8 * Self.mib))
    uploads.answerPut(.failed(.network))

    // When
    let outcome = try await uploader().upload(row)

    // Then - transient, with the grant and the offset kept
    guard case .retry = outcome else {
      Issue.record("not a retry: \(outcome)")
      return
    }
    let item = try await stored()
    #expect(item.transferState == TransferState.uploading.rawValue)
    #expect(item.transferredBytes == 8 * Self.mib)
    #expect(item.blobId == testBlobID)
    #expect(item.uploadUrl == UploadSession.encode(testRelayTarget))
  }

  @Test("should resume a target a mailbox was granted, and know that it was one")
  func mailboxTargetIsRead() {
    let stored = UploadSession.encode(testRelayTarget, mailbox: true)

    #expect(
      UploadSession.decode(stored).map { UploadSession.encode($0) }
        == UploadSession.encode(testRelayTarget))
    #expect(UploadSession.byMailbox(stored))
    #expect(UploadSession.byMailbox(UploadSession.complete(mailbox: true)))
    #expect(!UploadSession.byMailbox(UploadSession.encode(testRelayTarget)))
    #expect(!UploadSession.byMailbox(nil))
  }

  @Test("should wait for the next connection while blob-1 is missing on this one")
  func waitsWhileFeatureMissing() async throws {
    // Given
    let row = try await encrypted()
    grants.fail(.featureMissing(permanent: false))

    // When
    let outcome = try await uploader().upload(row)

    // Then - nothing changed but the request
    #expect(outcome == .waitForConnection)
    #expect(try await stored().transferState == TransferState.encrypted.rawValue)
    #expect(uploads.calls.isEmpty)
  }

  @Test("should wait for the next connection when no socket is there to ask on")
  func waitsWithoutSocket() async throws {
    // Given - the job never dials
    let row = try await encrypted()
    grants.fail(.notSent(.notConnected))

    // When / Then
    #expect(try await uploader().upload(row) == .waitForConnection)
  }

  @Test("should fail for good once blob-1 was missing on two connections in a row")
  func failsWhenFeatureMissingForGood() async throws {
    // Given
    let row = try await encrypted()
    grants.fail(.featureMissing(permanent: true))

    // When / Then
    #expect(try await uploader().upload(row) == .failed(.attachmentsUnavailable))
  }

  @Test("should fail for good on a rate limit above 60 seconds, keeping its wait")
  func failsOnDailyLimit() async throws {
    // Given - a daily limit
    let row = try await encrypted()
    grants.fail(.refused(code: .rateLimited, retryAfterSeconds: 3_600))

    // When / Then
    #expect(try await uploader().upload(row) == .failed(.dailyLimit, retryAfterSeconds: 3_600))
  }

  @Test("should retry after the wait a rate limit of 60 seconds or less names")
  func retriesShortRateLimit() async throws {
    // Given
    let row = try await encrypted()
    grants.fail(.refused(code: .rateLimited, retryAfterSeconds: 60))

    // When / Then
    #expect(try await uploader().upload(row) == .retry(afterMs: 60_000))
  }

  @Test("should fail for good when the mediator refuses the size")
  func failsTooLarge() async throws {
    // Given
    let row = try await encrypted()
    grants.fail(.refused(code: .tooLarge, retryAfterSeconds: nil))

    // When / Then
    #expect(try await uploader().upload(row) == .failed(.tooLarge))
  }

  @Test("should retry with a fresh request after stale_session, replayed and unavailable")
  func retriesTransientRefusals() async throws {
    // Given
    let row = try await encrypted()
    grants.fail(.refused(code: .replayed, retryAfterSeconds: nil))

    // When / Then - transient
    guard case .retry = try await uploader().upload(row) else {
      Issue.record("replayed is not a retry")
      return
    }
    grants.fail(.refused(code: .staleSession, retryAfterSeconds: nil))
    #expect(try await uploader().upload(row) == .waitForConnection)
    grants.fail(.refused(code: .unavailable, retryAfterSeconds: 30))
    #expect(try await uploader().upload(row) == .retry(afterMs: 30_000))
  }

  @Test("should start again with a new grant when the session is gone")
  func newGrantWhenSessionGone() async throws {
    // Given - the session outlived its valid_for
    var row = try await encrypted()
    row.transferState = TransferState.uploading.rawValue
    row.blobId = testBlobID
    row.uploadUrl = UploadSession.encode(testRelayTarget)
    _ = try await db.attachments.updateAttachment(row)
    uploads.answerQuery(.failed(.status(code: 410, retryAfterSeconds: nil)))
    grants.grant(blobId: "iy7Z1u_E9jHEhjwiMU7tpg")
    uploads.answerPut(.complete)

    // When
    let outcome = try await uploader().upload(row)

    // Then
    #expect(grants.uploadRequests.count == 1)
    guard case .uploaded(let item) = outcome else {
      Issue.record("not uploaded: \(outcome)")
      return
    }
    #expect(item.blobId == "iy7Z1u_E9jHEhjwiMU7tpg")
  }

  @Test("should fail for good when the item's own file is missing")
  func failsWithoutLocalFile() async throws {
    // Given
    let row = try await encrypted()
    try FileManager.default.removeItem(
      at: noBackupDir.appending(path: "attachments").appending(path: Self.localFile))

    // When / Then - before any grant is asked for
    #expect(try await uploader().upload(row) == .failed(.localFile))
    #expect(grants.uploadRequests.isEmpty)
  }

  @Test("should report a cancelled item as gone")
  func cancelledIsGone() async throws {
    // Given - the message was cancelled while its grant was on its way
    let row = try await encrypted()
    grants.grant()
    if let message = try await db.messages.getMessageById(Self.messageID) {
      try await db.messages.deleteMessage(message)
    }

    // When / Then
    #expect(try await uploader().upload(row) == .gone)
    #expect(uploads.calls.isEmpty)
  }

  @Test("should fail an item whose conversation type is unknown, so it is not offered again")
  func unknownConversationTypeFails() async throws {
    // Given - the message exists, its conversation's kind is one this build does not know
    let row = try await encrypted()
    grants.grant()
    var conversation = testConversation()
    conversation.type = "FROM_A_NEWER_BUILD"
    try await db.conversations.updateConversation(conversation)

    // When / Then
    #expect(try await uploader().upload(row) == .failed(.notAccepted))
    #expect(uploads.calls.isEmpty)
  }

  @Test("should send no further chunk once the session is no longer usable, keeping the offset")
  func stopsWhenSessionEnds() async throws {
    // Given - a logout, or the lock deadline, while the first chunk is out
    let row = try await encrypted(paddedSize: 20 * Self.mib)
    grants.grant()
    let session = session
    uploads.onPut { session.usable = false }
    uploads.answerPut(.incomplete(persistedBytes: 8 * Self.mib))

    // When
    let stopped = await #expect(throws: CancellationError.self) {
      try await self.uploader().upload(row)
    }

    // Then - stopped, with what resumes it after the next PIN
    #expect(stopped != nil)
    #expect(uploads.calls == [.init(0, 8 * Self.mib)])
    let item = try await stored()
    #expect(item.transferState == TransferState.uploading.rawValue)
    #expect(item.transferredBytes == 8 * Self.mib)
  }

  @Test("should report an item a permanent failure moved as gone, with nothing written over it")
  func movedIsGone() async throws {
    // Given - the message failed for good while the grant was on its way
    let row = try await encrypted()
    grants.grant()
    _ = try await store.failMessage(Self.messageID)

    // When / Then
    #expect(try await uploader().upload(row) == .gone)
    #expect(uploads.calls.isEmpty)
    #expect(try await stored().transferState == TransferState.failed.rawValue)
    #expect(try await stored().blobId == nil)
  }
}
