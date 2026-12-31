import Foundation
import NyxBlobCrypto
import NyxDomain
import NyxPersistence
import NyxProtocol
import NyxTestSupport
import Testing
import os

@testable import NyxAttachments

/// The tests of `TransferRunnerTests` on failures; stopping; the download pass; iOS.
extension TransferRunnerTests {
  // MARK: - failures

  @Test("should retry a rate limit of 60 seconds or less inside the pass, after its wait")
  func retriesShortRateLimit() async throws {
    // Given
    try await encryptedItem()
    grants.fail(.refused(code: .rateLimited, retryAfterSeconds: 30))
    grants.grant()
    uploads.answerPut(.complete)

    // When
    let result = try await runner().run([.upload])

    // Then - a fresh request after 30 s, and the message goes out
    #expect(result == .done)
    #expect(sleeps.withLock { $0 } == [30_000])
    #expect(grants.uploadRequests.count == 2)
    #expect(dispatch.dispatched == [Self.messageID])
  }

  @Test(
    "should fail the message and its items for good on a rate limit above 60 seconds, keeping the wait"
  )
  func failsOnLongRateLimit() async throws {
    // Given
    try await encryptedItem()
    grants.fail(.refused(code: .rateLimited, retryAfterSeconds: 86_400))

    // When
    let result = try await runner().run([.upload])

    // Then
    #expect(result == .done)
    #expect(try await messageStatus() == MessageStatus.failed.rawValue)
    #expect(try await itemState() == TransferState.failed.rawValue)
    #expect(
      failures.of(Self.messageID)
        == TransferFailure(reason: .dailyLimit, retryAfterSeconds: 86_400))
    #expect(dispatch.dispatched == [])
    #expect(sleeps.withLock { $0 } == [])
  }

  @Test("should fail the message once blob-1 was missing on two connections in a row")
  func failsOnPermanentFeatureMissing() async throws {
    // Given
    try await encryptedItem()
    grants.fail(.featureMissing(permanent: true))

    // When
    _ = try await runner().run([.upload])

    // Then
    #expect(try await messageStatus() == MessageStatus.failed.rawValue)
    #expect(try await itemState() == TransferState.failed.rawValue)
    #expect(failures.of(Self.messageID)?.reason == .attachmentsUnavailable)
  }

  @Test(
    "should wait for the next connection, failing nothing and stalling nothing, while blob-1 is missing on this one"
  )
  func waitsOnFeatureMissing() async throws {
    // Given
    try await encryptedItem()
    let runner = runner()

    // When - more passes than a message may stall, each meeting the same outcome twice: the one
    // immediate retry is per message in each run, and the second answer parks the pass
    for pass in 1...(TransferRunner.maxStalledPasses + 2) {
      for _ in 0..<2 { grants.fail(.featureMissing(permanent: false)) }
      #expect(try await runner.run([.upload]) == .waitForConnection)
      #expect(grants.uploadRequests.count == 2 * pass)
    }

    // Then - still sending, and the stall count never moved: its first read says one
    #expect(try await messageStatus() == MessageStatus.sending.rawValue)
    #expect(try await itemState() == TransferState.encrypted.rawValue)
    #expect(failures.stalled(Self.messageID) == 1)
  }

  @Test("should leave a message a receipt or a cancel moved alone when its item fails")
  func leavesMovedMessageAlone() async throws {
    // Given - the row left SENDING while the request was out
    try await encryptedItem()
    grants.fail(.refused(code: .invalid, retryAfterSeconds: nil))
    _ = try await db.messages.transitionStatus(
      messageId: Self.messageID, from: [MessageStatus.sending.rawValue],
      to: MessageStatus.delivered.rawValue)

    // When
    _ = try await runner().run([.upload])

    // Then - the compare-and-set found no SENDING row
    #expect(try await messageStatus() == MessageStatus.delivered.rawValue)
  }

  @Test(
    "should send no further chunk for an item a permanent failure moved while its upload was out")
  func sendsNoChunkAfterFailure() async throws {
    // Given - a two-chunk upload, and the message failing for good while the first chunk is
    // out, as when another of its items fails to prepare
    try await encryptedItem(paddedSize: 10 * Self.mib)
    grants.grant()
    let uploads = uploads
    let store = store
    uploads.onPut {
      if uploads.calls.count == 1 { _ = try await store.failMessage(Self.messageID) }
    }
    uploads.answerPut(.incomplete(persistedBytes: 8 * Self.mib))
    uploads.answerPut(.complete)

    // When
    let result = try await runner().run([.upload])

    // Then - the late 308 brought nothing back, and the rest never went up
    #expect(result == .done)
    #expect(uploads.calls == [FakeBlobUploads.Call(0, 8 * Self.mib)])
    #expect(try await itemState() == TransferState.failed.rawValue)
    #expect(try await db.stored(Self.itemID).transferredBytes == 0)
    #expect(try await messageStatus() == MessageStatus.failed.rawValue)
    #expect(dispatch.dispatched == [])
  }

  @Test(
    "should go on with the next message when one keeps failing for now, then ask for the back-off"
  )
  func goesOnWithNextMessage() async throws {
    // Given - the oldest message's grant keeps failing; a newer one could go
    try await encryptedItem()
    try await secondEncryptedMessage()
    unavailable(5)
    grants.grant(blobId: "iy7Z1u_E9jHEhjwiMU7tpg")
    uploads.answerPut(.complete)

    // When
    let result = try await runner().run([.upload])

    // Then - the newer one went out; the oldest waits for the job's back-off, nothing failed
    #expect(Self.isRetry(result))
    #expect(dispatch.dispatched == [Self.secondMessageID])
    #expect(try await messageStatus() == MessageStatus.sending.rawValue)
    #expect(try await itemState() == TransferState.encrypted.rawValue)
  }

  @Test("should keep a step that throws what nobody expected to its own message")
  func keepsUnexpectedFailureToItsMessage() async throws {
    // Given - every grant request of the oldest message throws
    try await encryptedItem()
    try await secondEncryptedMessage()
    grants.onRequest { index in if index < 5 { throw TestFailure("a bug") } }
    grants.grant(blobId: "iy7Z1u_E9jHEhjwiMU7tpg")
    uploads.answerPut(.complete)

    // When
    let result = try await runner().run([.upload])

    // Then - tried again a few times, then left for the back-off; the next message still went
    #expect(Self.isRetry(result))
    #expect(grants.uploadRequests.count == 6)
    #expect(dispatch.dispatched == [Self.secondMessageID])
    #expect(try await messageStatus() == MessageStatus.sending.rawValue)
  }

  @Test(
    "should ask again for a preparation that spends its tries in a pass that only prepares, and fail it once its passes stall, network or none",
    arguments: [true, false])
  func asksAgainForPrepareOnlyPass(networkReady: Bool) async throws {
    // Given - a pick the provider keeps failing to read, as a cloud-backed photo that cannot be
    // fetched
    sources.add(Self.source, [UInt8](repeating: 0, count: 10))
    sources.onOpen { _, _ in throw CocoaError(.fileReadUnknown) }
    try await db.attachments.insertAttachments([
      testItem(Self.itemID, Self.messageID, .preparing, size: 10, sourceUri: Self.source)
    ])
    let runner = runner(networkReady: { networkReady })

    // When - the iOS 26 preparation service's passes, each run again by the next connection
    let first = try await runner.run([.prepare])

    // Then - the first pass asks for another try (PrepareService then reschedules), still preparing
    #expect(Self.isRetry(first))
    #expect(try await itemState() == TransferState.preparing.rawValue)

    // When - the stalled passes run out
    for _ in 0..<(TransferRunner.maxStalledPasses - 1) { _ = try await runner.run([.prepare]) }

    // Then - Not sent, with Retry for the user, not "Preparing" for good
    #expect(try await messageStatus() == MessageStatus.failed.rawValue)
    #expect(try await itemState() == TransferState.failed.rawValue)
    #expect(failures.of(Self.messageID)?.reason == .retriesSpent)
  }

  @Test(
    "characterisation: a message whose preparation spends its tries is left to the job's back-off where one runs the pass again"
  )
  func leavesPreparationToBackOff() async throws {
    // Unchanged behaviour of the iOS 17 to 25 worker, kept as a guard beside the prepare-only
    // pass above; it passes on the code before the prepare-only pass existed.
    // Given
    sources.add(Self.source, [UInt8](repeating: 0, count: 10))
    sources.onOpen { _, _ in throw CocoaError(.fileReadUnknown) }
    try await db.attachments.insertAttachments([
      testItem(Self.itemID, Self.messageID, .preparing, size: 10, sourceUri: Self.source)
    ])

    // When - the iOS 17 to 25 worker, which does both phases and has the system's back-off
    let result = try await runner().run([.prepare, .upload])

    // Then
    #expect(Self.isRetry(result))
    #expect(try await messageStatus() == MessageStatus.sending.rawValue)
    #expect(try await itemState() == TransferState.preparing.rawValue)
  }

  @Test(
    "should fail an item whose provider throws something other than an IO error, and send the next message"
  )
  func failsItemOfBrokenProvider() async throws {
    // Given - a document the provider cannot open, as one that is online only
    sources.add(Self.source, [UInt8](repeating: 0, count: 10))
    sources.onOpen { _, _ in throw TestFailure("online only") }
    try await db.attachments.insertAttachments([
      testItem(Self.itemID, Self.messageID, .preparing, size: 10, sourceUri: Self.source)
    ])
    try await secondEncryptedMessage()
    grants.grant()
    uploads.answerPut(.complete)

    // When
    let result = try await runner().run([.prepare, .upload])

    // Then - failed for good at once, not retried for the life of the install
    #expect(result == .done)
    #expect(try await messageStatus() == MessageStatus.failed.rawValue)
    #expect(failures.of(Self.messageID)?.reason == .prepareFailed)
    #expect(dispatch.dispatched == [Self.secondMessageID])
    #expect(sleeps.withLock { $0 } == [])
  }

  @Test(
    "should fail a message for good once its tries were spent in five passes in a row without getting anywhere"
  )
  func failsAfterStalledPasses() async throws {
    // Given
    try await encryptedItem()
    let runner = runner()

    // When - every pass spends its tries on the grant
    var results: [(TransferPassResult, String?)] = []
    for _ in 0..<TransferRunner.maxStalledPasses {
      unavailable(5)
      let result = try await runner.run([.upload])
      results.append((result, try await messageStatus()))
    }

    // Then - the job's back-off for the first four, then FAILED, with Retry for the user
    #expect(
      results.dropLast().allSatisfy { result, status in
        Self.isRetry(result) && status == MessageStatus.sending.rawValue
      })
    #expect(results.last?.0 == .done)
    #expect(results.last?.1 == MessageStatus.failed.rawValue)
    #expect(try await itemState() == TransferState.failed.rawValue)
    #expect(failures.of(Self.messageID)?.reason == .retriesSpent)
  }

  @Test(
    "should start the count of stalled passes again after a pass that got the message further")
  func restartsStalledCount() async throws {
    // Given - four passes that got nowhere
    try await encryptedItem()
    let runner = runner()
    for _ in 0..<(TransferRunner.maxStalledPasses - 1) {
      unavailable(5)
      _ = try await runner.run([.upload])
    }

    // When - a pass gets a grant, and then the host keeps failing
    grants.grant()
    uploads.answerPut(.failed(.network))
    for _ in 0..<4 { uploads.answerQuery(.failed(.network)) }
    let further = try await runner.run([.upload])
    // ...and one more gets nowhere
    for _ in 0..<5 { uploads.answerQuery(.failed(.network)) }
    let after = try await runner.run([.upload])

    // Then - still sending: the grant stored it further along
    #expect(Self.isRetry(further))
    #expect(Self.isRetry(after))
    #expect(try await messageStatus() == MessageStatus.sending.rawValue)
    #expect(try await itemState() == TransferState.uploading.rawValue)
  }

  @Test("should checkpoint for the job's back-off once the retries of a pass are spent")
  func checkpointsAfterRetries() async throws {
    // Given - the backend keeps failing
    try await encryptedItem()
    unavailable(10)

    // When
    let result = try await runner().run([.upload])

    // Then - a few backed-off tries in the pass, then the job's own back-off; nothing failed
    let slept = sleeps.withLock { $0 }
    #expect(Self.isRetry(result))
    #expect((1...5).contains(slept.count), "backed off \(slept.count) times")
    #expect(slept == slept.sorted())
    #expect(try await messageStatus() == MessageStatus.sending.rawValue)
    #expect(try await itemState() == TransferState.encrypted.rawValue)
  }

  // MARK: - stopping

  @Test("should stop a pass in flight when cancelled, keeping what is stored")
  func stopsPassInFlight() async throws {
    // Given - an upload whose PUT hangs
    try await encryptedItem()
    grants.grant()
    let putStarted = TestGate()
    uploads.onPut {
      putStarted.open()
      try await awaitCancellation()
    }
    let runner = runner()
    let pass = Task { try await runner.run([.upload]) }
    try await putStarted.wait()

    // When - the app lock
    runner.cancelRunning()

    // Then - stopped, the grant kept for the resume after the PIN
    #expect(try await pass.value == .stopped)
    #expect(try await itemState() == TransferState.uploading.rawValue)
    #expect(try await messageStatus() == MessageStatus.sending.rawValue)
  }

  @Test("should take work offered while it runs before it ends")
  func takesOfferedWork() async throws {
    // Given - a pass busy uploading one message
    try await encryptedItem()
    grants.grant()
    uploads.answerPut(.complete)
    let gate = TestGate()
    let putStarted = TestGate()
    uploads.onPut {
      putStarted.open()
      try await gate.wait()
    }
    let runner = runner()
    let pass = Task { try await runner.run([.upload]) }
    try await putStarted.wait()

    // When - a second message is offered
    #expect(runner.offerWork(.prepare) == false)
    let taken = runner.offerWork(.upload)
    try await db.messages.insertMessage(testMessage("message-2", timestamp: 2_000))
    try ciphertextFile(
      attachmentsDir, "second.nyxb", try NyxBlob.ciphertextSize(paddedSize: Self.padded))
    try await db.attachments.insertAttachments([
      testItem(
        "item-2", "message-2", .encrypted, paddedSize: Self.padded, localFile: "second.nyxb",
        blobKey: Data(count: 32), digest: Data(count: 32))
    ])
    grants.grant(blobId: "iy7Z1u_E9jHEhjwiMU7tpg")
    uploads.answerPut(.complete)
    gate.open()

    // Then - the same pass went over the queue again
    #expect(taken)
    #expect(try await pass.value == .done)
    #expect(dispatch.dispatched == [Self.messageID, "message-2"])
    #expect(runner.offerWork(.upload) == false)
  }

  // MARK: - the download pass

  /// A received message whose one item is `DOWNLOADING`, and tapped when `tap`.
  @discardableResult
  func downloadingItem(
    _ itemId: String = "received-item", messageId: String = "received-1", tap: Bool = true
  ) async throws -> String {
    try await db.messages.insertMessage(testReceivedMessage(messageId))
    try await db.attachments.insertAttachments([
      testReceivedItem(
        itemId, messageId, .downloading, sealed,
        blobId: itemId.padding(toLength: 22, withPad: "C", startingAt: 0))
    ])
    if tap { tapped.add(itemId) }
    return itemId
  }

  func stateOf(_ itemId: String) async throws -> String {
    try await db.stored(itemId).transferState
  }

  @Test(
    "should download the tapped items in a download pass, under the download notification")
  func downloadsTappedItems() async throws {
    // Given
    let item = try await downloadingItem()
    grants.grantDownload(ciphertextSize: sealed.ciphertextSize)
    downloads.serve(sealed.bytes)
    let (phases, onPhase) = phaseRecorder()

    // When
    let result = try await runner().run([.download], onPhase: onPhase)

    // Then - and nothing of the sender's side was built for it
    #expect(result == .done)
    #expect(try await stateOf(item) == TransferState.available.rawValue)
    #expect(phases.withLock { $0 } == [.download])
    let built = resolved.events
    #expect(
      !built.contains("ItemPreparer") && !built.contains("ItemUploader")
        && !built.contains("AttachmentDispatch"), "built \(built)")
  }

  @Test("should leave a download nobody tapped to the automatic downloads")
  func leavesUntappedDownload() async throws {
    // Given - started automatically, paused when the app left the foreground
    let item = try await downloadingItem(tap: false)

    // When
    let result = try await runner().run([.download])

    // Then
    #expect(result == .done)
    #expect(try await stateOf(item) == TransferState.downloading.rawValue)
    #expect(grants.downloadRequests.count == 0)
  }

  @Test("should touch no storage in a download pass when the session is not usable")
  func downloadTouchesNothingWithoutSession() async throws {
    // Given
    try await downloadingItem()
    session.usable = false

    // When
    let result = try await runner().run([.download])

    // Then
    #expect(result == .noSession)
    #expect(resolved.events == [])
  }

  @Test("should never dial for a grant, and wait for the next connection instead")
  func neverDialsForGrant() async throws {
    // Given - no socket, so the grant is not sent
    let item = try await downloadingItem()
    webSocket.connected = false
    grants.failDownload(.notSent(.notConnected))

    // When
    let result = try await runner().run([.download])

    // Then - the job checkpoints, the item keeps waiting, and nothing opened a socket
    #expect(result == .waitForConnection)
    #expect(try await stateOf(item) == TransferState.downloading.rawValue)
    #expect(!webSocket.calls.contains(.connect))
    #expect(
      !webSocket.calls.contains {
        if case .awaitConnected = $0 { return true }
        return false
      })
  }

  @Test("should retry a transient failure inside the pass, then ask for the job's back-off")
  func downloadRetriesThenBacksOff() async throws {
    // Given - the host keeps failing
    let item = try await downloadingItem()
    for _ in 0..<5 {
      grants.grantDownload(ciphertextSize: sealed.ciphertextSize)
      downloads.fail(.status(code: 503, retryAfterSeconds: 7))
    }

    // When
    let result = try await runner().run([.download])

    // Then
    #expect(Self.isRetry(result))
    #expect(try await stateOf(item) == TransferState.downloading.rawValue)
    #expect(!sleeps.withLock { $0 }.isEmpty)
  }

  @Test("should forget a tap once its item is settled")
  func forgetsSettledTap() async throws {
    // Given - a blob the mediator no longer has
    let item = try await downloadingItem()
    grants.failDownload(.refused(code: .gone, retryAfterSeconds: nil))

    // When
    _ = try await runner().run([.download])

    // Then
    #expect(try await stateOf(item) == TransferState.expired.rawValue)
    #expect(!tapped.contains(item))
  }

  @Test("should stop a download pass in flight at the lock, keeping what landed")
  func stopsDownloadAtLock() async throws {
    // Given - a GET that hangs after part of the object landed
    let item = try await downloadingItem()
    grants.grantDownload(ciphertextSize: sealed.ciphertextSize)
    let landed = TestGate()
    let firstBytes = Array(sealed.bytes[0..<1_000])
    downloads.answer { _, sink in
      _ = FakeBlobDownloads.write(sink, firstBytes)
      landed.open()
      try await awaitCancellation()
    }
    let runner = runner()
    let pass = Task { try await runner.run([.download]) }
    try await landed.wait()

    // When
    runner.cancelRunning()

    // Then - the item resumes after the PIN
    #expect(try await pass.value == .stopped)
    #expect(try await stateOf(item) == TransferState.downloading.rawValue)
    #expect(tapped.contains(item))
  }

  // MARK: - iOS

  /// The progress of a continued task's run, recording the units each report shows.
  func recordedProgress() -> (OSAllocatedUnfairLock<[Int64]>, TransferProgress) {
    let shown = OSAllocatedUnfairLock(initialState: [Int64]())
    return (shown, TransferProgress { units in shown.withLock { $0.append(units) } })
  }

  @Test("should report each offset an upload stores to the progress of the task the pass runs in")
  func reportsUploadProgress() async throws {
    // Given - three chunks, the host keeping only 5 MiB of the first
    try await encryptedItem(paddedSize: 20 * Self.mib)
    let ciphertextSize = try NyxBlob.ciphertextSize(paddedSize: 20 * Self.mib)
    grants.grant()
    uploads.answerPut(.incomplete(persistedBytes: 5 * Self.mib))
    uploads.answerPut(.incomplete(persistedBytes: 13 * Self.mib))
    uploads.answerPut(.complete)
    let (shown, progress) = recordedProgress()
    let runner = runner()

    // When - in a continued task's run, which the pass's own task inherits
    let result = try await TransferProgress.$current.withValue(progress) {
      try await runner.run([.upload])
    }

    // Then - the share stored after each chunk, then the whole item
    #expect(result == .done)
    let share = { (bytes: Int64) in bytes * TransferProgress.units / ciphertextSize }
    #expect(
      shown.withLock { $0 } == [
        share(5 * Self.mib), share(13 * Self.mib), TransferProgress.units,
      ])
  }

  @Test("should report what a download stores to the progress of the task the pass runs in")
  func reportsDownloadProgress() async throws {
    // Given
    let item = try await downloadingItem()
    grants.grantDownload(ciphertextSize: sealed.ciphertextSize)
    downloads.serve(sealed.bytes)
    let (shown, progress) = recordedProgress()
    let runner = runner()

    // When
    let result = try await TransferProgress.$current.withValue(progress) {
      try await runner.run([.download])
    }

    // Then - one GET, the whole object
    #expect(result == .done)
    #expect(try await stateOf(item) == TransferState.available.rawValue)
    #expect(shown.withLock { $0 } == [TransferProgress.units])
  }

  @Test("should tick the progress of the task it runs in while it waits for a preparation")
  func ticksProgressWhileWaitingForPreparation() async throws {
    // Given - an item a preparation of this process is on (PrepareService announced it)
    sources.add(Self.source, [UInt8](repeating: 0, count: 10))
    try await db.attachments.insertAttachments([
      testItem(Self.itemID, Self.messageID, .preparing, size: 10, sourceUri: Self.source)
    ])
    let runner = runner()
    runner.expectPreparation()
    let (shown, progress) = recordedProgress()

    // When - the iOS 26 upload task waits for it, no byte moving
    let pass = Task {
      try await TransferProgress.$current.withValue(progress) { try await runner.run([.upload]) }
    }
    // The wait and its tick
    #expect(await preparationClock.waitForSleepers(2))
    preparationClock.advance(by: TransferProgress.waitTick)
    #expect(await waitUntil { shown.withLock { $0 } == [2] })
    #expect(await preparationClock.waitForSleepers(2))
    preparationClock.advance(by: TransferProgress.waitTick)

    // Then - each tick moves the units done on, so the system never sees the task stalled
    #expect(await waitUntil { shown.withLock { $0 } == [2, 4] })

    // When - the wait runs out
    preparationClock.advance(by: TransferRunner.preparationWait)

    // Then - the pass ends, the item left to the preparation, and the ticks stop with it
    #expect(try await pass.value == .done)
    #expect(try await itemState() == TransferState.preparing.rawValue)
    let ticked = shown.withLock { $0.count }
    #expect(ticked <= 3)
    preparationClock.advance(by: TransferProgress.waitTick * 10)
    #expect(shown.withLock { $0.count } == ticked)
    #expect(preparationClock.sleeperCount == 0)
  }

  @Test("should keep the ticks of a wait within the first slice, never going back as bytes move")
  func keepsWaitTicksInFirstSlice() {
    // Given
    let (shown, progress) = recordedProgress()

    // When - two ticks, half an item, the slice spent, then the whole item
    progress.waited()
    progress.waited()
    progress.moved("item-1", 500, of: 1_000)
    for _ in 0..<400 { progress.waited() }
    progress.moved("item-1", 1_000, of: 1_000)

    // Then - the waited units, then the bytes' share of the rest: 4 + 500 * 9_996 / 1_000, and
    // 600 + 500 * 9_400 / 1_000 once the 600 units of the slice are spent
    let values = shown.withLock { $0 }
    #expect(Array(values.prefix(3)) == [2, 4, 5_002])
    #expect(values.dropLast().last == 5_300)
    #expect(values.last == TransferProgress.units)
    #expect(zip(values, values.dropFirst()).allSatisfy { $0 <= $1 })
  }

  static func isRetry(_ result: TransferPassResult) -> Bool {
    if case .retry = result { return true }
    return false
  }
}
