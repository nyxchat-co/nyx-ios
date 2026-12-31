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

/// The tests of `TransferManagerTests` on downloads.
extension TransferManagerTests {
  // MARK: - downloads

  /// A received message with one item in `state`, from a contact.
  @discardableResult
  func receivedItem(
    _ state: TransferState, itemId: String = receivedItem, messageId: String = receivedID,
    conversationId: String = testConversationID
  ) async throws -> String {
    if try await db.messages.getMessageById(messageId) == nil {
      try await db.messages.insertMessage(testReceivedMessage(messageId))
    }
    try await db.attachments.insertAttachments([
      testReceivedItem(
        itemId, messageId, state, sealed, kind: "FILE",
        blobId: itemId.padding(toLength: 22, withPad: "B", startingAt: 0),
        conversationId: conversationId)
    ])
    return itemId
  }

  @Test(
    "should only hand a stored descriptor to the automatic downloads, scheduling nothing and asking for nothing"
  )
  func handsDescriptorToAutoDownloads() async throws {
    // Given
    try await receivedItem(.remote)

    // When
    manager().onDescriptorStored(messageId: Self.receivedID)

    // Then - enqueued; no job, no grant, no row touched
    #expect(autoDownloads.enqueued == [Self.receivedID])
    #expect(scheduler.scheduled == [])
    #expect(scheduler.downloadsScheduled == [])
    #expect(grants.downloadRequests.count == 0)
    #expect(try await state(Self.receivedItem) == TransferState.remote.rawValue)
  }

  @Test("should hand a tap on a whistle thread's item to the whistle lane, and start no job")
  func tapOnWhistleItemGoesToItsLane() async throws {
    // Given - an organisation's image in a whistle thread, which a source taps
    try await db.conversations.insertConversation(testConversation("whistle-1", type: .whistle))
    try await db.messages.insertMessage(
      testReceivedMessage("org-message", conversationId: "whistle-1"))
    try await receivedItem(.remote, messageId: "org-message", conversationId: "whistle-1")

    // When
    let handed = try await manager().download(attachmentId: Self.receivedItem)

    // Then - the item is downloading and the chat's lane told of a tap; no platform job, no
    // main grant
    #expect(handed)
    #expect(try await state(Self.receivedItem) == TransferState.downloading.rawValue)
    #expect(tapped.contains(Self.receivedItem))
    #expect(whistleTransfers.kicked == ["whistle-1:tappedDownload"])
    #expect(scheduler.downloadsScheduled == [])
    #expect(scheduler.scheduled == [])
    #expect(grants.downloadRequests.isEmpty)
  }

  @Test(
    "should stop the whistle lane and forget its accounts at the lock, and resume it at the PIN")
  func whistleLaneFollowsLockAndPin() async throws {
    // Given
    let manager = manager()

    // When - the lock's part that cannot wait
    manager.stopForLock()

    // Then
    #expect(whistleTransfers.stops == 1)
    #expect(lanes.cleared == 1)

    // When - a logout
    try await manager.stopAtLogout()

    // Then
    #expect(whistleTransfers.stops == 2)
    #expect(lanes.cleared == 2)

    // When - the PIN
    try await manager.rescheduleAfterPin()

    // Then
    #expect(whistleTransfers.resumes == 1)
  }

  @Test("should stop the whistle lane at the lock though the main runner cannot be built")
  func whistleLaneStopsWithoutRunner() async throws {
    // Given
    let manager = manager(runnerFactory: { throw TestFailure("no runner") })

    // When
    manager.stopForLock()

    // Then
    #expect(whistleTransfers.stops == 1)
    #expect(lanes.cleared == 1)
  }

  @Test("should hand a tapped download to the scheduler's download direction")
  func handsTapToDownloadJob() async throws {
    // Given - a file, which nothing downloads without a tap
    try await receivedItem(.remote)

    // When
    let handed = try await manager().download(attachmentId: Self.receivedItem)

    // Then - the item is downloading, and the job asked for with what it moves
    #expect(handed)
    #expect(try await state(Self.receivedItem) == TransferState.downloading.rawValue)
    #expect(scheduler.downloadsScheduled == [sealed.ciphertextSize])
    #expect(scheduler.scheduled == [])
    #expect(tapped.contains(Self.receivedItem))
  }

  @Test("should download the tapped item in the job's pass, with the Downloading notification")
  func downloadsTapInJobPass() async throws {
    // Given
    try await receivedItem(.remote)
    grants.grantDownload(ciphertextSize: sealed.ciphertextSize)
    downloads.serve(sealed.bytes)
    let runner = runner()
    let manager = manager(runner)
    _ = try await manager.download(attachmentId: Self.receivedItem)
    let shown = OSAllocatedUnfairLock(initialState: [TransferPhase]())

    // When - the job the scheduler started
    let outcome = try await prepareJob(runner, manager).run([.download]) { phase in
      shown.withLock { $0.append(phase) }
    }

    // Then
    #expect(outcome == .done)
    #expect(shown.withLock { $0 } == [.download])
    #expect(try await state(Self.receivedItem) == TransferState.available.rawValue)
    #expect(scheduler.scheduled.isEmpty, "a download job hands nothing to the upload")
  }

  @Test("should hand a tap to the download pass that runs rather than schedule another")
  func handsTapToRunningPass() async throws {
    // Given - a pass downloading a first tapped item, its GET held
    let first = try await receivedItem(.remote)
    let second = try await receivedItem(.remote, itemId: "second-item", messageId: "second")
    for _ in 0..<2 {
      grants.grantDownload(ciphertextSize: sealed.ciphertextSize)
      downloads.serve(sealed.bytes)
    }
    let held = TestGate()
    let getStarted = TestGate()
    downloads.onGet {
      getStarted.open()
      try await held.wait()
    }
    let runner = runner()
    let manager = manager(runner)
    _ = try await manager.download(attachmentId: first)
    scheduler.clearDownloads()
    let pass = Task { try await runner.run([.download]) }
    try await getStarted.wait()

    // When
    _ = try await manager.download(attachmentId: second)
    held.open()

    // Then - the running pass took it
    #expect(try await pass.value == .done)
    #expect(scheduler.downloadsScheduled == [])
    #expect(try await state(first) == TransferState.available.rawValue)
    #expect(try await state(second) == TransferState.available.rawValue)
  }

  @Test("should refuse a tap on an item that is settled or not a received one")
  func refusesSettledTap() async throws {
    // Given
    for settled in [TransferState.available, .expired, .corrupt, .refused] {
      try await receivedItem(
        settled, itemId: "item-\(settled.rawValue)", messageId: "message-\(settled.rawValue)")
    }
    try await message()
    try await db.attachments.insertAttachments([
      testItem("ours", Self.messageID, .uploaded, blobId: testBlobID, uploadedAt: Self.now)
    ])
    let manager = manager()

    // When / Then
    for id in ["item-AVAILABLE", "item-EXPIRED", "item-CORRUPT", "item-REFUSED", "ours", "missing"]
    {
      #expect(try await !manager.download(attachmentId: id), "\(id)")
    }
    #expect(scheduler.downloadsScheduled == [])
    #expect(try await state("ours") == TransferState.uploaded.rawValue)
  }

  @Test(
    "should stop a tapped download where it is, keep its part, and leave the item REMOTE for a later tap"
  )
  func stopsTappedDownload() async throws {
    // Given - a tapped download whose GET hangs after 20 000 bytes
    try await receivedItem(.remote)
    grants.grantDownload(ciphertextSize: sealed.ciphertextSize)
    let getStarted = TestGate()
    let hang = TestGate()
    let firstBytes = Array(sealed.bytes[0..<20_000])
    downloads.answer { _, sink in
      _ = FakeBlobDownloads.write(sink, firstBytes)
      getStarted.open()
      try await hang.wait()
      return .received(bytes: 20_000)
    }
    let runner = runner()
    let manager = manager(runner)
    _ = try await manager.download(attachmentId: Self.receivedItem)
    scheduler.clearDownloads()
    let pass = Task { try await runner.run([.download]) }
    try await getStarted.wait()

    // When
    let stopped = try await manager.stopDownload(attachmentId: Self.receivedItem)

    // Then - the pass stopped, the row REMOTE with what landed kept, the tap forgotten, the
    // automatic downloads told, and no job asked for with nothing else tapped
    #expect(stopped)
    #expect(try await pass.value == .stopped)
    #expect(try await state(Self.receivedItem) == TransferState.remote.rawValue)
    #expect(!tapped.contains(Self.receivedItem))
    #expect(autoDownloads.leftToTap == [Self.receivedItem])
    let localFile = try #require(try await db.stored(Self.receivedItem).localFile)
    let part = attachmentsDir.appending(path: "\(localFile).part")
    let attributes = try FileManager.default.attributesOfItem(
      atPath: part.path(percentEncoded: false))
    #expect((attributes[.size] as? NSNumber)?.int64Value == 20_000)
    #expect(scheduler.downloadsScheduled == [])
  }

  @Test("should stop the pass of a tapped download on the whistle runner too")
  func stopsTappedDownloadOnWhistleRunner() async throws {
    // Given - a tapped download in a whistle thread
    try await db.conversations.insertConversation(testConversation("whistle-1", type: .whistle))
    try await receivedItem(.remote, conversationId: "whistle-1")
    let manager = manager()
    _ = try await manager.download(attachmentId: Self.receivedItem)

    // When
    #expect(try await manager.stopDownload(attachmentId: Self.receivedItem))

    // Then
    #expect(whistleTransfers.cancelled == [Self.receivedID])
  }

  @Test(
    "should stop an automatic download through the automatic downloads, asking the platform for nothing"
  )
  func stopsAutomaticDownload() async throws {
    // Given - an item the automatic downloads started, which no tap owns
    try await receivedItem(.downloading)
    let manager = manager()

    // When
    #expect(try await manager.stopDownload(attachmentId: Self.receivedItem))

    // Then
    #expect(try await state(Self.receivedItem) == TransferState.remote.rawValue)
    #expect(autoDownloads.leftToTap == [Self.receivedItem])
    #expect(scheduler.downloadsScheduled == [])
  }

  @Test("should stop nothing for an item that is not downloading")
  func stopsNothingIdle() async throws {
    // Given
    try await receivedItem(.remote)
    try await receivedItem(.available, itemId: "here", messageId: "here-message")
    let manager = manager()

    // When / Then
    for id in [Self.receivedItem, "here", "missing"] {
      #expect(try await !manager.stopDownload(attachmentId: id), "\(id)")
    }
    #expect(try await state(Self.receivedItem) == TransferState.remote.rawValue)
    #expect(try await state("here") == TransferState.available.rawValue)
    #expect(autoDownloads.leftToTap == [])
  }

  @Test("should wait for the foreground when the platform refuses the download job")
  func waitsForForegroundWhenRefused() async throws {
    // Given - the platform refuses outside visibility
    try await receivedItem(.remote)
    scheduler.result = .notAllowed
    let manager = manager()
    _ = try await manager.download(attachmentId: Self.receivedItem)
    scheduler.result = .scheduled

    // When - the next foregrounding
    triggers.emit()

    // Then - the reschedule reads the queue first
    #expect(await waitUntil { scheduler.downloadsScheduled.count == 2 })
    #expect(scheduler.downloadsScheduled == [sealed.ciphertextSize, sealed.ciphertextSize])
  }

  @Test("should stop the downloads at the lock and schedule the tapped ones again after the PIN")
  func reschedulesDownloadsAfterLock() async throws {
    // Given - a tapped download
    try await receivedItem(.remote)
    let manager = manager()
    _ = try await manager.download(attachmentId: Self.receivedItem)

    // When - the lock, then the PIN
    manager.stopForLock()
    try await manager.rescheduleAfterPin()

    // Then - its job cancelled with the rest and asked for again, and the automatic downloads
    // stopped and resumed with them
    #expect(scheduler.cancelled == 1)
    #expect(scheduler.downloadsScheduled == [sealed.ciphertextSize, sealed.ciphertextSize])
    #expect(try await state(Self.receivedItem) == TransferState.downloading.rawValue)
    #expect(autoDownloads.stopped == 1)
    #expect(autoDownloads.resumed == 1)
  }

  static func isRetry(_ result: TransferPassResult) -> Bool {
    if case .retry = result { return true }
    return false
  }
}
