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

/// The tests of `TransferManagerTests` on the watchdog on the waiting flag; the app lock; the preparation's background time.
extension TransferManagerTests {
  // MARK: - the watchdog on the waiting flag

  /// A message with an `ENCRYPTED` item, which a pass would upload.
  func uploadableWork() async throws {
    try await message()
    try await encrypted()
  }

  /// How long the watchdog's sleep, once it is parked on the clock, has still to run.
  var watchdogDelay: Duration? {
    watchdogClock.nextDeadline.map { watchdogClock.now.duration(to: $0) }
  }

  /// Waits for the watchdog to sleep, and says for how long.
  func watchdogSleep() async throws -> Duration {
    try #require(await watchdogClock.waitForSleepers(1))
    return try #require(watchdogDelay)
  }

  @Test(
    "should reschedule 5 seconds after a job ended waiting, with no connection and no foreground start"
  )
  func watchdogReschedulesAParkedQueue() async throws {
    // Given - a job that ended waiting for a socket, on a socket that is up, in the foreground
    try await uploadableWork()
    let manager = manager()

    // When
    manager.rescheduleLater()

    // Then - nothing before 5 s, the upload then
    #expect(try await watchdogSleep() == .seconds(5))
    #expect(scheduler.scheduled == [])
    watchdogClock.advance(by: .seconds(5))
    #expect(await waitUntil { scheduler.scheduled.count == 1 })
    #expect(
      scheduler.scheduled == [
        FakeTransferScheduler.Scheduled(
          prepare: false, upload: true, bytes: try NyxBlob.ciphertextSize(paddedSize: Self.padded))
      ])
  }

  @Test("should reschedule once the platform that refused a job takes it, with no event between")
  func watchdogRetriesARefusedJob() async throws {
    // Given - the platform refuses the job at the send
    try await uploadableWork()
    scheduler.result = .notAllowed
    let manager = manager()
    try await manager.enqueueSend(messageId: Self.messageID)
    #expect(scheduler.scheduled.count == 1)

    // When - it takes the job a moment later
    scheduler.result = .scheduled
    #expect(try await watchdogSleep() == .seconds(5))
    watchdogClock.advance(by: .seconds(5))

    // Then
    #expect(await waitUntil { scheduler.scheduled.count == 2 })
  }

  @Test("should wait 5, 10, 20, 40 and then 60 seconds as the flag is armed again and again")
  func watchdogBacksOff() async throws {
    // Given - every pass ends waiting again
    try await uploadableWork()
    let manager = manager()

    // When / Then - one sleep for each arming, and none of its own between
    for (index, seconds) in [5, 10, 20, 40, 60, 60].enumerated() {
      manager.rescheduleLater()
      #expect(try await watchdogSleep() == .seconds(seconds))
      #expect(watchdogClock.sleepRequestCount == index + 1)
      watchdogClock.advance(by: .seconds(seconds))
      #expect(await waitUntil { scheduler.scheduled.count == index + 1 })
    }
  }

  /// What starts the watchdog's delay again at 5 s.
  enum WatchdogRestart: CaseIterable {
    case send, cancel, pin, connection
  }

  @Test(
    "should start at 5 seconds again after a send, a cancel, a PIN or a connection",
    arguments: WatchdogRestart.allCases)
  func watchdogStartsAgain(_ restart: WatchdogRestart) async throws {
    // Given - a watchdog that has backed off to 10 s
    try await uploadableWork()
    try await message(id: "message-2")
    let manager = manager()
    manager.rescheduleLater()
    #expect(try await watchdogSleep() == .seconds(5))
    watchdogClock.advance(by: .seconds(5))
    #expect(await waitUntil { scheduler.scheduled.count == 1 })
    manager.rescheduleLater()
    #expect(try await watchdogSleep() == .seconds(10))

    // When
    switch restart {
    case .send: try await manager.enqueueSend(messageId: Self.messageID)
    case .cancel: #expect(try await manager.cancel(messageId: "message-2"))
    case .pin: try await manager.rescheduleAfterPin()
    case .connection:
      triggers.emit()
      #expect(await waitUntil { scheduler.scheduled.count == 2 })
    }
    manager.rescheduleLater()

    // Then
    #expect(await waitUntil { watchdogDelay == .seconds(5) })
  }

  @Test(
    "should leave a job the platform runs again to its back-off, and reschedule it at the next connection"
  )
  func watchdogLeavesARetryToThePlatform() async throws {
    // Given - a job that ended asking the platform for a retry
    try await uploadableWork()
    let manager = manager()

    // When
    manager.rescheduleOnNextEvent()
    triggers.emit()

    // Then - the connection rescheduled it, and the watchdog never slept
    #expect(await waitUntil { scheduler.scheduled.count == 1 })
    #expect(watchdogClock.sleepRequestCount == 0)
  }

  /// What the watchdog needs, and how a test takes it away.
  enum WatchdogCondition: CaseIterable {
    case background, socketDown, locked
  }

  @Test(
    "should do nothing in the background, with the socket down or while locked, and leave the event to reschedule",
    arguments: WatchdogCondition.allCases)
  func watchdogWaitsForItsConditions(_ missing: WatchdogCondition) async throws {
    // Given
    try await uploadableWork()
    let manager = manager()
    switch missing {
    case .background: visible.withLock { $0 = false }
    case .socketDown: webSocket.connected = false
    case .locked: session.usable = false
    }

    // When - the look finds the condition missing, and the flag is armed again behind it
    manager.rescheduleLater()
    #expect(try await watchdogSleep() == .seconds(5))
    watchdogClock.advance(by: .seconds(5))
    manager.rescheduleLater()
    #expect(try await watchdogSleep() == .seconds(5))

    // Then - nothing was handed over, and the flag still waits for its event
    #expect(scheduler.scheduled == [])
    visible.withLock { $0 = true }
    webSocket.connected = true
    session.usable = true
    triggers.emit()
    #expect(await waitUntil { scheduler.scheduled.count == 1 })
  }

  @Test("should drop the wait at the app lock and at a logout", arguments: [false, true])
  func watchdogStopsAtLockAndLogout(_ logout: Bool) async throws {
    // Given
    try await uploadableWork()
    let manager = manager()
    manager.rescheduleLater()
    #expect(try await watchdogSleep() == .seconds(5))

    // When
    if logout {
      try await manager.stopAtLogout()
    } else {
      manager.stopForLock()
    }

    // Then - the sleep ended with the flag, and nothing runs when the time would have come
    #expect(await waitUntil { watchdogClock.sleeperCount == 0 })
    watchdogClock.advance(by: .seconds(300))
    manager.rescheduleLater()
    #expect(try await watchdogSleep() == .seconds(5))
    #expect(scheduler.scheduled == [])
  }

  @Test(
    "should hand an item whose preparation outlasted the upload pass's wait to a new upload job")
  func handsLongPreparationToNewUpload() async throws {
    // Given - a send, which asks for the preparation and the upload pass together
    try await message()
    sources.add(Self.source, [UInt8](repeating: 3, count: 5_000))
    try await db.attachments.insertAttachments([
      testItem("item-1", Self.messageID, .preparing, size: 5_000, sourceUri: Self.source)
    ])
    let runner = runner()
    let manager = manager(runner)
    try await manager.enqueueSend(messageId: Self.messageID)
    // ...and an upload pass that stops waiting for a preparation that takes longer than it waits
    let pass = Task { try await runner.run([.upload]) }
    #expect(await preparationClock.waitForSleepers(1))
    preparationClock.advance(by: TransferRunner.preparationWait)
    #expect(try await pass.value == .done)
    #expect(try await state("item-1") == TransferState.preparing.rawValue)

    // When - the preparation (PrepareService) ends
    _ = try await prepareJob(runner, manager).run([.prepare]) { _ in }

    // Then - what it prepared goes to a new upload job rather than waiting for the next PIN
    #expect(try await state("item-1") == TransferState.encrypted.rawValue)
    #expect(scheduler.scheduled.count == 2)
    let deliver = try #require(scheduler.scheduled.last)
    #expect([deliver.prepare, deliver.upload] == [false, true])
    #expect(deliver.bytes > 5_000)
  }

  @Test("should leave what a preparation prepared to the upload pass still running")
  func leavesPreparedToRunningUpload() async throws {
    // Given - an upload pass busy with one message
    try await message()
    try await encrypted()
    let runner = runner()
    let manager = manager(runner)
    let pass = try await uploadInFlight(runner)
    // ...and a second whose item a preparation has just encrypted
    try await message(id: "message-2")
    try await encrypted("item-2", messageId: "message-2", localFile: "b.nyxb")

    // When
    try await manager.afterPreparation()

    // Then - the running pass takes it; no job replaces it
    #expect(scheduler.scheduled == [])
    runner.cancelRunning()
    #expect(try await pass.value == .stopped)
  }

  @Test("should start only the preparation for a send while an upload pass runs")
  func startsOnlyPreparationDuringUpload() async throws {
    // Given - an upload in flight
    try await message()
    try await encrypted()
    let runner = runner()
    let manager = manager(runner)
    let pass = try await uploadInFlight(runner)

    // When - the user sends another file
    try await message(id: "message-2")
    try await db.attachments.insertAttachments([
      testItem("item-2", "message-2", .preparing, size: 100, sourceUri: Self.source)
    ])
    try await manager.enqueueSend(messageId: "message-2")

    // Then - an upload task under the same identifier would stop the pass in flight
    #expect(pairs() == [[true, false]])
    runner.cancelRunning()
    #expect(try await pass.value == .stopped)
  }

  @Test(
    "should ask the platform for a send that comes while the last job waits out its back-off")
  func schedulesSendDuringBackOff() async throws {
    // Given - the iOS 17 to 25 job ended asking for its back-off
    try await message()
    try await encrypted()
    for _ in 0..<5 { grants.fail(.refused(code: .unavailable, retryAfterSeconds: nil)) }
    let runner = runner()
    let manager = manager(runner)
    let result = try await runner.run([.prepare, .upload])
    #expect(Self.isRetry(result))

    // When - the user sends another file
    try await message(id: "message-2")
    try await db.attachments.insertAttachments([
      testItem("item-2", "message-2", .preparing, size: 100, sourceUri: Self.source)
    ])
    try await manager.enqueueSend(messageId: "message-2")

    // Then - a job now, which the platform scheduler puts in place of the one backing off
    #expect(pairs() == [[true, true]])
  }

  // MARK: - the app lock

  @Test(
    "should stop every pass and job, release the players, clear the image cache and empty tmp at the lock"
  )
  func stopsEverythingAtLock() async throws {
    // Given - an upload in flight, a preparation's plaintext in tmp, a voice note playing and
    // a decoded image in the memory cache
    try await message()
    try await encrypted()
    let draft = try ciphertextFile(tmpDir, "recording.mp4", 1_000)
    let players = FakeAttachmentPlayers()
    let imageCache = FakeAttachmentImageCache()
    let runner = runner()
    let manager = manager(runner)
    let pass = try await uploadInFlight(runner)

    // When - the lock deadline passes
    try await lock(lockCleanup(manager, players: players, imageCache: imageCache))

    // Then - the chunk in flight aborted, the jobs cancelled, the player paused and released,
    // the image cache empty, tmp/ empty; the grant kept to resume
    #expect(try await pass.value == .stopped)
    #expect(scheduler.cancelled == 1)
    #expect(!players.playing)
    #expect(players.releases == 1)
    #expect(imageCache.size == 0)
    #expect(!Self.exists(draft))
    #expect(try await state("item-1") == TransferState.uploading.rawValue)
    #expect(try await messageStatus() == MessageStatus.sending.rawValue)
  }

  @Test("should take the system player down at the lock, before the copies it plays are swept")
  func closesExportPlayerAtLock() async throws {
    // Given - a copy handed to another app, and the system player up over it
    let copy = try exports.exported()
    let player = FakeExportPlayer()
    let copyThere = OSAllocatedUnfairLock(initialState: [Bool]())
    player.onClose { copyThere.withLock { $0.append(Self.exists(copy)) } }

    // When - the lock deadline passes
    try await lock(lockCleanup(manager(), exportPlayer: player))

    // Then - closed once, while its copy was still there, and the copy is swept after
    #expect(player.closes == 1)
    #expect(copyThere.withLock { $0 } == [true])
    #expect(!Self.exists(copy))
  }

  @Test(
    "should stop a transcode at the lock, leaving nothing of the video in tmp, and prepare it again after the PIN"
  )
  func stopsTranscodeAtLock() async throws {
    // Given - a picked video whose transcode has written part of its output to tmp/
    try await message()
    sources.add(Self.source, [UInt8](repeating: 0, count: 10), mediaType: "video/mp4")
    var row = testItem("item-1", Self.messageID, .preparing, size: 10, sourceUri: Self.source)
    row.kind = AttachmentKind.video.rawValue
    row.mediaType = "video/mp4"
    row.filename = nil
    try await db.attachments.insertAttachments([row])
    transcoder.probeAnswer = .probed(
      VideoProbe(width: 1_920, height: 1_080, rotationDegrees: 90, durationMs: 5_000))
    let started = TestGate()
    transcoder.onTranscode = { output, _ in
      try Data(repeating: 3, count: 64_000).write(to: output)
      started.open()
      try await awaitCancellation()
    }
    let runner = runner()
    let manager = manager(runner)
    let pass = Task { try await runner.run([.prepare]) }
    try await started.wait()
    #expect(Self.names(tmpDir).count == 1)

    // When - the lock deadline passes
    try await lock(lockCleanup(manager))

    // Then - the transcode stopped, its output gone, the item still to prepare from its source
    #expect(try await pass.value == .stopped)
    #expect(transcoder.stoppedBy.count == 1)
    #expect(transcoder.stoppedBy.first is CancellationError)
    #expect(Self.names(tmpDir) == [])
    #expect(Self.names(attachmentsDir) == [])
    let item = try await db.stored("item-1")
    #expect(item.transferState == TransferState.preparing.rawValue)
    #expect(item.sourceUri == Self.source)
    #expect(item.blobKey == nil)
    #expect(sources.released == [])
    #expect(try await messageStatus() == MessageStatus.sending.rawValue)

    // When - after the PIN the preparation runs again
    let transcoder = transcoder
    transcoder.onTranscode = { output, _ in
      try Data(transcoder.output).write(to: output)
      return transcoder.transcodedAnswer
    }
    let again = try await runner.run([.prepare])

    // Then
    #expect(again == .done)
    #expect(try await state("item-1") == TransferState.encrypted.rawValue)
    #expect(sources.released == [Self.source])
  }

  @Test(
    "should stop the rest and still empty tmp at the lock when a part of the cleanup cannot be built"
  )
  func cleansUpPastPartsNotBuilt() async throws {
    // Given - an upload in flight, a preparation's plaintext in tmp, a copy handed to another app
    // and a decoded image in the memory cache; the players and the recorder cannot be built
    try await message()
    try await encrypted()
    let draft = try ciphertextFile(tmpDir, "recording.mp4", 1_000)
    let copy = try exports.exported()
    let imageCache = FakeAttachmentImageCache()
    let runner = runner()
    let manager = manager(runner)
    let pass = try await uploadInFlight(runner)
    let drafts = drafts()
    let exports = exports
    let cleanup = TransferLockCleanup(
      transferManager: { manager }, players: { throw TestFailure("no players") },
      imageCache: { imageCache }, voiceDrafts: { drafts },
      voiceRecorder: { throw TestFailure("no recorder") },
      exportPlayer: { throw TestFailure("no export player") }, exports: { exports })

    // When - the lock deadline passes
    try await lock(cleanup)

    // Then - every other step ran, and tmp/ is empty
    #expect(try await pass.value == .stopped)
    #expect(scheduler.cancelled == 1)
    #expect(autoDownloads.stopped == 1)
    #expect(imageCache.size == 0)
    #expect(!Self.exists(copy))
    #expect(!Self.exists(draft))
  }

  @Test(
    "should cancel the jobs and stop the automatic downloads at the lock and a logout when the runner cannot be built"
  )
  func stopsJobsWithoutRunner() async throws {
    // Given - a preparation's plaintext in tmp and a copy handed to another app
    let leftover = try ciphertextFile(tmpDir, "recording.mp4", 100)
    let copy = try exports.exported()
    let manager = manager(runnerFactory: { throw TestFailure("no runner") })

    // When - the lock's part that cannot wait
    manager.stopForLock()

    // Then
    #expect(scheduler.cancelled == 1)
    #expect(autoDownloads.stopped == 1)

    // When - a logout
    try await manager.stopAtLogout()

    // Then - and both directories are emptied
    #expect(scheduler.cancelled == 2)
    #expect(autoDownloads.stopped == 2)
    #expect(!Self.exists(leftover))
    #expect(!Self.exists(copy))
  }

  @Test("should stop every pass and job and empty tmp at a logout")
  func stopsEverythingAtLogout() async throws {
    // Given - an upload in flight, and a preparation's plaintext in tmp
    try await message()
    try await encrypted()
    let draft = try ciphertextFile(tmpDir, "recording.mp4", 1_000)
    let runner = runner()
    let manager = manager(runner)
    let pass = try await uploadInFlight(runner)

    // When
    try await manager.stopAtLogout()

    // Then - as at the lock
    #expect(try await pass.value == .stopped)
    #expect(scheduler.cancelled == 1)
    #expect(!Self.exists(draft))
  }

  // MARK: - the preparation's background time

  @Test(
    "should stop only the preparation when its background time runs out, and ask for it again at the next foregrounding"
  )
  func stopsOnlyPreparationWhenItsTimeRunsOut() async throws {
    // Given - an upload pass in flight in its continued task, its PUT hanging
    try await message()
    try await encrypted()
    grants.grant()
    let putStarted = TestGate()
    let putCancelled = OSAllocatedUnfairLock(initialState: false)
    uploads.onPut {
      putStarted.open()
      do {
        try await awaitCancellation()
      } catch {
        putCancelled.withLock { $0 = true }
        throw error
      }
    }
    let runner = runner()
    let manager = manager(runner)
    let upload = Task { try await runner.run([.upload]) }
    try await putStarted.wait()
    // ...and the video of another message being transcoded in the preparation's background time
    try await message(id: "message-2")
    sources.add(Self.source, [UInt8](repeating: 0, count: 10), mediaType: "video/mp4")
    var row = testItem("item-2", "message-2", .preparing, size: 10, sourceUri: Self.source)
    row.kind = AttachmentKind.video.rawValue
    row.mediaType = "video/mp4"
    row.filename = nil
    try await db.attachments.insertAttachments([row])
    transcoder.probeAnswer = .probed(
      VideoProbe(width: 1_920, height: 1_080, rotationDegrees: 90, durationMs: 5_000))
    let transcoding = TestGate()
    transcoder.onTranscode = { _, _ in
      transcoding.open()
      try await awaitCancellation()
    }
    let job = prepareJob(runner, manager)
    let prepareEnded = TestGate()
    let preparation = FakeTransferJob { phases, startForeground in
      defer { prepareEnded.open() }
      return try await job.run(phases, startForeground: startForeground)
    }
    let time = FakeBackgroundTime()
    let service = PrepareService(
      transferJob: { preparation }, transferRunner: { runner }, manager: { manager }, time: time,
      visible: { true })
    #expect(service.start())
    try await transcoding.wait()

    // When - the app has been in the background a short while
    time.expire()

    // Then - the transcode stops, its item still to prepare
    try await prepareEnded.wait()
    #expect(transcoder.stoppedBy.count == 1)
    #expect(try await state("item-2") == TransferState.preparing.rawValue)

    // When - the app comes back
    triggers.emit()

    // Then - the preparation is asked for again, and the upload pass, which holds time of its
    // own, went on and takes the upload
    #expect(await waitUntil { !scheduler.scheduled.isEmpty })
    #expect(pairs() == [[true, false]])
    #expect(!putCancelled.withLock { $0 })
    runner.cancelRunning()
    #expect(try await upload.value == .stopped)
  }
}
