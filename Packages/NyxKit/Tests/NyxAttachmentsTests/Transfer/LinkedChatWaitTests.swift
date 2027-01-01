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

/// The files of a chat that a linked device has no DID of its own in yet, at Maximum: the account
/// moves none of them, they wait, and they are taken up by the main account once the level is
/// lowered.
@Suite(.timeLimit(.minutes(1)))
final class LinkedChatWaitTests: Sendable {
  static let item = "item-1"
  static let message = "message-1"
  static let padded: Int64 = 30_720
  static let now: Int64 = 20_000 * 86_400_000

  let db: TransferTestDatabase
  let maximum = OSAllocatedUnfairLock(initialState: true)
  let store: TransferStore
  let downloadStore: DownloadStore
  let noBackupDir: URL
  let grants = FakeBlobGrants()
  let uploads = FakeBlobUploads()
  let downloads = FakeBlobDownloads()
  let session = FakeSessionUsable()
  let sealed: SealedObject

  init() async throws {
    db = try TransferTestDatabase()
    let maximum = maximum
    store = db.transferStore(atMaximum: { maximum.withLock { $0 } })
    downloadStore = db.downloadStore(atMaximum: { maximum.withLock { $0 } })
    noBackupDir = db.folder.url.appending(path: "no_backup", directoryHint: .isDirectory)
    sealed = try sealObject(seededBytes(100_000, seed: 7))
    try await db.insertChatWithParticipants()
    try await db.linkDevice()
  }

  private func downloader() -> ItemDownloader {
    ItemDownloader(
      store: downloadStore, grants: grants, downloads: downloads,
      files: testFileStore(noBackupDir), session: session, whistleLanes: NoWhistleBlobLanes())
  }

  private func received(_ state: TransferState) async throws {
    try await db.messages.insertMessage(testReceivedMessage(Self.message))
    try await db.attachments.insertAttachments([
      testReceivedItem(
        Self.item, Self.message, state, sealed, kind: "VOICE",
        blobId: String(repeating: "A", count: 22))
    ])
  }

  @Test("should ask the account for nothing of an upload, and keep the item as it is")
  func uploadWaits() async throws {
    // Given
    try await db.messages.insertMessage(testMessage(Self.message, status: .sending))
    try ciphertextFile(
      noBackupDir.appending(path: "attachments"), "a.nyxb",
      try NyxBlob.ciphertextSize(paddedSize: Self.padded))
    let item = testItem(
      Self.item, Self.message, .encrypted, paddedSize: Self.padded, localFile: "a.nyxb",
      blobKey: Data(count: 32), digest: Data(count: 32))
    try await db.attachments.insertAttachments([item])
    let uploader = ItemUploader(
      store: store, grants: grants, uploads: uploads, files: testFileStore(noBackupDir),
      session: session, whistles: FakeWhistleAttachmentsRepository(), clock: { Self.now })

    // When
    let outcome = try await uploader.upload(item)

    // Then - out of the main account's queue, with no grant asked
    #expect(outcome == .waitForConnection)
    #expect(grants.uploadRequests.isEmpty)
    #expect(try await db.stored(Self.item).transferState == TransferState.encrypted.rawValue)
    #expect(try await store.queue() == [])
    #expect(try await store.queue(lane: .whistle) == [Self.message])

    // And below Maximum it is the main account's, as any chat's
    maximum.withLock { $0 = false }
    #expect(try await store.queue() == [Self.message])
  }

  @Test(
    "should send no descriptor of the account's object, while the chat waits or once it moved",
    arguments: [false, true])
  func descriptorWaits(movesInThePass: Bool) async throws {
    // Given - an item the account uploaded, its descriptor not sent yet
    try await db.messages.insertMessage(testMessage(Self.message, status: .sending))
    try await db.attachments.insertAttachments([
      testItem(
        Self.item, Self.message, .uploaded, paddedSize: Self.padded, localFile: "a.nyxb",
        blobId: String(repeating: "A", count: 22), blobKey: Data(count: 32),
        digest: Data(count: 32), uploadedAt: Self.now)
    ])
    let db = db
    let dispatch = FakeAttachmentDispatch()
    let runner = whistleLaneRunner(dispatch) { conversationId in
      if movesInThePass { try? await db.linkOnMailbox(conversationId) }
      return true
    }

    // When
    _ = try await runner.run([.upload])

    // Then
    #expect(dispatch.dispatched == [])
  }

  private func whistleLaneRunner(
    _ dispatch: FakeAttachmentDispatch,
    linkReady: @escaping @Sendable (String) async -> Bool = { _ in true }
  ) -> TransferRunner {
    let store = store
    let downloadStore = downloadStore
    let session = session
    let grants = grants
    let uploads = uploads
    let files = testFileStore(noBackupDir)
    let downloader = downloader()
    return TransferRunner(
      session: session, store: { store },
      preparer: { throw TestFailure("nothing is to be prepared") },
      uploader: {
        ItemUploader(
          store: store, grants: grants, uploads: uploads, files: files, session: session,
          whistles: FakeWhistleAttachmentsRepository(), clock: { Self.now })
      },
      dispatch: { dispatch }, webSocketRepository: { FakeWebSocketRepository(connected: true) },
      downloads: { downloadStore }, downloader: { downloader }, tapped: TappedDownloads(),
      failures: TransferFailures(), sleep: { _ in }, clock: TestClock(), lane: .whistle,
      linkReady: linkReady)
  }

  @Test("should give a waiting chat no turn of the link, whatever it has to send")
  func waitingChatNeedsNoNetwork() async throws {
    // Given - an upload left from before the level was raised
    try await db.messages.insertMessage(testMessage(Self.message, status: .sending))
    try await db.attachments.insertAttachments([
      testItem(Self.item, Self.message, .encrypted, paddedSize: Self.padded, localFile: "a.nyxb")
    ])
    let runner = whistleLaneRunner(FakeAttachmentDispatch())

    // Then
    #expect(try await !runner.needsNetwork(conversationId: testConversationID))
    // With a mailbox that the main device's list does not name yet it still waits
    try await db.linkOnMailbox(testConversationID)
    #expect(try await !runner.needsNetwork(conversationId: testConversationID))

    // And below Maximum the chat on a mailbox has its turn
    maximum.withLock { $0 = false }
    #expect(try await runner.needsNetwork(conversationId: testConversationID))
  }

  @Test("should spend nothing of a tapped download, and leave it waiting")
  func downloadWaits() async throws {
    // Given
    try await received(.downloading)

    // When
    let outcome = try await downloader().download(Self.item)

    // Then
    #expect(outcome == .waitForConnection)
    #expect(grants.downloadRequests.isEmpty)
    #expect(try await db.stored(Self.item).transferState == TransferState.downloading.rawValue)
    #expect(try await downloadStore.downloading() == [])
  }

  @Test("should download nothing on its own while the chat waits, and do so once it is lowered")
  func automaticDownloadWaits() async throws {
    // Given
    try await received(.remote)
    let downloadStore = downloadStore
    let downloader = downloader()
    let auto = AutoDownloads(
      session: session, store: { downloadStore }, downloader: { downloader },
      policy: testAutoDownloadPolicy { Self.now }, tapped: TappedDownloads(),
      conditions: FakeDownloadConditions(foreground: true, network: .unmetered),
      connections: { AsyncStream { _ in } }, sleep: { _ in }, log: NyxLog(.attachments))
    auto.enqueue(Self.message)
    #expect(await waitUntil { auto.isIdle && auto.runningCount == 0 })
    #expect(grants.downloadRequests.isEmpty)
    #expect(try await db.stored(Self.item).transferState == TransferState.remote.rawValue)

    // When
    maximum.withLock { $0 = false }
    grants.grantDownload(ciphertextSize: sealed.ciphertextSize)
    downloads.serve(sealed.bytes)
    auto.retryWaiting()

    // Then
    while try await db.stored(Self.item).transferState != TransferState.available.rawValue {
      try await Task.sleep(for: .milliseconds(1))
    }
    #expect(grants.downloadRequests.count == 1)
  }

  @Test("should take up again a download that the raised level left waiting")
  func stalledDownloadIsTakenUp() async throws {
    // Given - the level is raised once, between the choice of the item and its download
    maximum.withLock { $0 = false }
    try await received(.remote)
    let maximum = maximum
    let raise = OSAllocatedUnfairLock(initialState: true)
    let downloadStore = downloadStore
    let downloader = downloader()
    let auto = AutoDownloads(
      session: session, store: { downloadStore },
      downloader: {
        if raise.withLock({ first in
          defer { first = false }
          return first
        }) {
          maximum.withLock { $0 = true }
        }
        return downloader
      }, policy: testAutoDownloadPolicy { Self.now }, tapped: TappedDownloads(),
      conditions: FakeDownloadConditions(foreground: true, network: .unmetered),
      connections: { AsyncStream { _ in } }, sleep: { _ in }, log: NyxLog(.attachments))
    auto.enqueue(Self.message)
    #expect(await waitUntil { auto.isIdle && auto.runningCount == 0 })
    #expect(grants.downloadRequests.isEmpty)
    #expect(try await db.stored(Self.item).transferState == TransferState.downloading.rawValue)

    // When - the level is lowered, with no new connection
    maximum.withLock { $0 = false }
    grants.grantDownload(ciphertextSize: sealed.ciphertextSize)
    downloads.serve(sealed.bytes)
    auto.retryWaiting()

    // Then
    while try await db.stored(Self.item).transferState != TransferState.available.rawValue {
      try await Task.sleep(for: .milliseconds(1))
    }
  }
}
