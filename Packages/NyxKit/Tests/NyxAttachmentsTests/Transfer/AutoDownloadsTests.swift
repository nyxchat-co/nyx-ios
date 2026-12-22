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

/// The automatic downloads (`docs/protocols/attachments.md`, "On the device"): in this process,
/// two at a time, only in the foreground, only while the session is usable, paused when the network
/// goes and resumed on the next network or foregrounding; each item as the policy says, a tapped one
/// left to the download job; one held to unmetered networks stopped once the network is not, and
/// moved on the next unmetered one only. Nothing here ever dials. The port of nyx-android's
/// `AutoDownloadsTest`, case for case, over the real SQLCipher database.
///
/// The downloads run on tasks of their own, where Android runs them in the test's background scope
/// with `runCurrent()`: a step that leaves nothing to happen waits for `isIdle`, and a step that
/// ends a download waits for what it ends in. Nothing here sleeps for real.
@Suite(.timeLimit(.minutes(1)))
final class AutoDownloadsTests: Sendable {
  static let now: Int64 = 20_000 * 86_400_000
  static let groupID = "group-1"
  static let whistleID = "whistle-1"

  let db: TransferTestDatabase
  let store: DownloadStore
  let noBackupDir: URL
  let grants = FakeBlobGrants()
  let downloads = FakeBlobDownloads()
  let tapped = TappedDownloads()
  let session = FakeSessionUsable()
  let conditions = FakeDownloadConditions(foreground: true, network: .unmetered)

  let sealed: SealedObject

  init() async throws {
    db = try TransferTestDatabase()
    store = db.downloadStore()
    noBackupDir = db.folder.url.appending(path: "no_backup", directoryHint: .isDirectory)
    sealed = try sealObject(seededBytes(100_000, seed: 7))
    try await db.conversations.insertConversation(testConversation())
    try await db.conversations.insertConversation(testConversation(Self.groupID, type: .group))
    try await db.conversations.insertConversation(testConversation(Self.whistleID, type: .whistle))
  }

  /// A new downloader for each call, as Android's `dagger.Lazy { downloader() }` makes one.
  private func downloaderFactory() -> @Sendable () throws -> ItemDownloader {
    let store = store
    let grants = grants
    let downloads = downloads
    let session = session
    let files = testFileStore(noBackupDir)
    return {
      ItemDownloader(
        store: store, grants: grants, downloads: downloads, files: files, session: session,
        whistleLanes: NoWhistleBlobLanes())
    }
  }

  private func autoDownloads() -> AutoDownloads {
    let store = store
    return AutoDownloads(
      session: session, store: { store }, downloader: downloaderFactory(),
      policy: testAutoDownloadPolicy { Self.now }, tapped: tapped, conditions: conditions,
      // No connection comes: Android's `MutableSharedFlow<Unit>()` nothing emits to
      connections: { AsyncStream { _ in } },
      sleep: { _ in }, log: NyxLog(.attachments))
  }

  /// A received message `messageId` with one item of `kind` in `state`, in `conversationId`, of a
  /// blob of its own.
  @discardableResult
  private func received(
    _ messageId: String,
    kind: String = "VOICE",
    conversationId: String = testConversationID,
    state: TransferState = .remote,
    localFile: String? = nil
  ) async throws -> String {
    try await db.messages.insertMessage(
      testReceivedMessage(messageId, conversationId: conversationId))
    let itemId = "\(messageId)-item"
    let blobId = messageId.padding(toLength: 22, withPad: "A", startingAt: 0)
    try await db.attachments.insertAttachments([
      testReceivedItem(
        itemId, messageId, state, sealed, kind: kind, blobId: blobId, localFile: localFile)
    ])
    return itemId
  }

  private func state(_ itemId: String) async throws -> String {
    try await db.stored(itemId).transferState
  }

  /// Queues a grant and a GET of the whole object for each of `count` downloads.
  private func answers(_ count: Int) {
    for _ in 0..<count {
      grants.grantDownload(ciphertextSize: sealed.ciphertextSize)
      downloads.serve(sealed.bytes)
    }
  }

  /// What `runCurrent()` leaves: nothing more to happen until something changes.
  private func settled(_ auto: AutoDownloads, _ also: () -> Bool = { true }) async {
    #expect(await waitUntil { auto.isIdle && also() }, "the downloads never settled")
  }

  /// Waits until `itemId` is in `state`, as a download that ends puts it.
  private func reached(_ itemId: String, _ state: TransferState) async throws {
    while try await self.state(itemId) != state.rawValue {
      try await Task.sleep(for: .milliseconds(1))
    }
    #expect(try await self.state(itemId) == state.rawValue)
  }

  private func partLength(_ itemId: String) async throws -> Int64 {
    let name = try #require(try await db.stored(itemId).localFile)
    let path = noBackupDir.appending(path: "attachments/\(name).part").path(percentEncoded: false)
    let attributes = try FileManager.default.attributesOfItem(atPath: path)
    return (attributes[.size] as? NSNumber)?.int64Value ?? -1
  }

  private func writePart(_ name: String, _ bytes: [UInt8]) throws {
    let file = noBackupDir.appending(path: "attachments/\(name).part")
    try FileManager.default.createDirectory(
      at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(bytes).write(to: file)
  }

  /// Answers the next GET by writing `landed` bytes of the object, then waiting until it is
  /// cancelled, which sets `cancelled` and throws, as a GET in flight does. A cancel that comes
  /// while the bytes are written counts too.
  private func hangingAnswer(landed: Int, cancelled: OSAllocatedUnfairLock<Bool>? = nil) {
    let landedBytes = Array(sealed.bytes[0..<landed])
    downloads.answer { _, sink in
      _ = FakeBlobDownloads.write(sink, landedBytes)
      do {
        try await awaitCancellation()
      } catch {
        cancelled?.withLock { $0 = true }
        throw error
      }
    }
  }

  @Test("should download what the policy lets in, two at a time")
  func twoAtATime() async throws {
    // Given - three voice notes, each GET held until the gate opens
    var items: [String] = []
    for messageId in ["m1", "m2", "m3"] { items.append(try await received(messageId)) }
    answers(3)
    let gate = TestGate()
    let counts = OSAllocatedUnfairLock(initialState: (inFlight: 0, most: 0))
    downloads.onGet {
      counts.withLock { counts in
        counts.inFlight += 1
        counts.most = max(counts.most, counts.inFlight)
      }
      try await gate.wait()
      counts.withLock { $0.inFlight -= 1 }
    }
    let auto = autoDownloads()

    // When
    for messageId in ["m1", "m2", "m3"] { auto.enqueue(messageId) }
    await settled(auto) { counts.withLock { $0.inFlight } == 2 }

    // Then - two run, the third waits for a slot
    #expect(counts.withLock { $0.inFlight } == 2)
    #expect(downloads.offsets.count == 2)

    // When
    gate.open()
    for item in items { try await reached(item, .available) }

    // Then
    #expect(counts.withLock { $0.most } == 2)
    for item in items { #expect(try await state(item) == TransferState.available.rawValue) }
  }

  @Test("should leave to a tap what the policy does not download")
  func leavesToATap() async throws {
    // Given - a direct video and file, and an organisation's image in a whistle thread
    let video = try await received("video", kind: "VIDEO")
    let file = try await received("file", kind: "FILE")
    let whistle = try await received("org", kind: "IMAGE", conversationId: Self.whistleID)
    let auto = autoDownloads()

    // When
    for messageId in ["video", "file", "org"] { auto.enqueue(messageId) }
    await settled(auto)

    // Then
    for item in [video, file, whistle] {
      #expect(try await state(item) == TransferState.remote.rawValue)
    }
    #expect(grants.downloadRequests.isEmpty)
  }

  @Test("should hold a group image for an unmetered network")
  func holdsGroupImage() async throws {
    // Given
    conditions.network = .metered
    let image = try await received("image", kind: "IMAGE", conversationId: Self.groupID)
    answers(1)
    let auto = autoDownloads()

    // When - on a metered network
    auto.enqueue("image")
    await settled(auto)

    // Then
    #expect(try await state(image) == TransferState.remote.rawValue)
    #expect(grants.downloadRequests.isEmpty)

    // When - on Wi-Fi
    conditions.network = .unmetered

    // Then
    try await reached(image, .available)
  }

  @Test(
    "should stop a group image when Wi-Fi gives way to a metered network, and go on only on the next unmetered one"
  )
  func stopsGroupImageOffWiFi() async throws {
    // Given - a group image downloading over Wi-Fi, its GET in flight after 70 000 bytes
    let image = try await received("image", kind: "IMAGE", conversationId: Self.groupID)
    grants.grantDownload(ciphertextSize: sealed.ciphertextSize)
    let cancelled = OSAllocatedUnfairLock(initialState: false)
    hangingAnswer(landed: 70_000, cancelled: cancelled)
    let auto = autoDownloads()
    auto.enqueue("image")
    await settled(auto) { self.downloads.offsets.count == 1 }
    #expect(try await state(image) == TransferState.downloading.rawValue)

    // When - the default network becomes cellular, with no gap
    conditions.network = .metered
    await settled(auto) { cancelled.withLock { $0 } && auto.runningCount == 0 }

    // Then - stopped, with what landed kept
    #expect(cancelled.withLock { $0 })
    #expect(try await state(image) == TransferState.downloading.rawValue)
    #expect(try await partLength(image) == 70_000)

    // When - through no network to cellular again, which starts a new round
    answers(1)
    conditions.network = .none
    await settled(auto)
    conditions.network = .metered
    await settled(auto)

    // Then - nothing fetched over cellular
    #expect(downloads.offsets == [0])
    #expect(try await state(image) == TransferState.downloading.rawValue)

    // When - Wi-Fi again
    conditions.network = .unmetered

    // Then - the rest from where it stopped
    try await reached(image, .available)
    #expect(downloads.offsets == [0, 70_000])
  }

  @Test("should resume a group image a process that died left only on an unmetered network")
  func resumesGroupImageOnlyUnmetered() async throws {
    // Given - DOWNLOADING with a part, on cellular
    conditions.network = .metered
    let image = try await received(
      "image", kind: "IMAGE", conversationId: Self.groupID, state: .downloading,
      localFile: "left.nyxb")
    try writePart("left.nyxb", Array(sealed.bytes[0..<1_000]))
    answers(1)
    let auto = autoDownloads()

    // When
    try await auto.resumeAfterPin()
    await settled(auto)

    // Then
    #expect(grants.downloadRequests.isEmpty)
    #expect(try await state(image) == TransferState.downloading.rawValue)

    // When
    conditions.network = .unmetered

    // Then
    try await reached(image, .available)
    #expect(downloads.offsets == [1_000])
  }

  @Test("should go on with a voice note when Wi-Fi gives way to a metered network")
  func voiceGoesOnOffWiFi() async throws {
    // Given - a voice note, which downloads on any network, its GET in flight
    let voice = try await received("voice")
    grants.grantDownload(ciphertextSize: sealed.ciphertextSize)
    let gate = TestGate()
    let cancelled = OSAllocatedUnfairLock(initialState: false)
    let bytes = sealed.bytes
    downloads.answer { offset, sink in
      do {
        try await gate.wait()
      } catch {
        cancelled.withLock { $0 = true }
        throw error
      }
      return FakeBlobDownloads.write(sink, Array(bytes[Int(offset)...]))
    }
    let auto = autoDownloads()
    auto.enqueue("voice")
    await settled(auto) { self.downloads.offsets.count == 1 }

    // When
    conditions.network = .metered
    await settled(auto)
    gate.open()
    try await reached(voice, .available)

    // Then
    #expect(!cancelled.withLock { $0 })
    #expect(try await state(voice) == TransferState.available.rawValue)
  }

  @Test("should start nothing in the background, and start on the next foregrounding")
  func nothingInTheBackground() async throws {
    // Given - a descriptor stored over a socket still open in the background (decision B)
    conditions.foreground = false
    let voice = try await received("voice")
    answers(1)
    let auto = autoDownloads()

    // When
    auto.enqueue("voice")
    await settled(auto)

    // Then
    #expect(try await state(voice) == TransferState.remote.rawValue)
    #expect(grants.downloadRequests.isEmpty)

    // When
    conditions.foreground = true

    // Then
    try await reached(voice, .available)
  }

  @Test("should pause when the network goes and resume from the part when one is back")
  func pausesWithoutNetwork() async throws {
    // Given - the first GET lands 70 000 bytes and then hangs
    let voice = try await received("voice")
    grants.grantDownload(ciphertextSize: sealed.ciphertextSize)
    hangingAnswer(landed: 70_000)
    let auto = autoDownloads()
    auto.enqueue("voice")
    await settled(auto) { self.downloads.offsets.count == 1 }
    #expect(try await state(voice) == TransferState.downloading.rawValue)

    // When - the network goes
    conditions.network = .none
    await settled(auto)

    // Then - stopped with what landed kept, and nothing asked meanwhile
    #expect(try await state(voice) == TransferState.downloading.rawValue)
    #expect(try await partLength(voice) == 70_000)
    #expect(grants.downloadRequests.count == 1)

    // When - a network is back
    answers(1)
    conditions.network = .metered

    // Then - a fresh grant, and the rest from where it stopped
    try await reached(voice, .available)
    #expect(downloads.offsets == [0, 70_000])
  }

  @Test("should pause when the app leaves the foreground")
  func pausesInTheBackground() async throws {
    // Given - a GET in flight
    let voice = try await received("voice")
    grants.grantDownload(ciphertextSize: sealed.ciphertextSize)
    let cancelled = OSAllocatedUnfairLock(initialState: false)
    hangingAnswer(landed: 0, cancelled: cancelled)
    let auto = autoDownloads()
    auto.enqueue("voice")
    await settled(auto) { self.downloads.offsets.count == 1 }

    // When
    conditions.foreground = false
    await settled(auto)

    // Then
    #expect(cancelled.withLock { $0 })
    #expect(try await state(voice) == TransferState.downloading.rawValue)
  }

  @Test("should start nothing while the session is not usable, and start after the PIN")
  func nothingWithoutSession() async throws {
    // Given
    session.usable = false
    let voice = try await received("voice")
    answers(1)
    let auto = autoDownloads()

    // When
    auto.enqueue("voice")
    await settled(auto)

    // Then
    #expect(try await state(voice) == TransferState.remote.rawValue)
    #expect(grants.downloadRequests.isEmpty)

    // When
    session.usable = true
    try await auto.resumeAfterPin()

    // Then
    try await reached(voice, .available)
  }

  @Test("should stop at the lock and start nothing again until the next PIN")
  func stopsAtTheLock() async throws {
    // Given - a GET in flight
    let voice = try await received("voice")
    grants.grantDownload(ciphertextSize: sealed.ciphertextSize)
    hangingAnswer(landed: 0)
    let auto = autoDownloads()
    auto.enqueue("voice")
    await settled(auto) { self.downloads.offsets.count == 1 }

    // When - the lock deadline passes, while the app is still in the foreground
    auto.stop()
    conditions.network = .metered
    await settled(auto)

    // Then - stopped, and nothing asked again
    #expect(try await state(voice) == TransferState.downloading.rawValue)
    #expect(grants.downloadRequests.count == 1)

    // When
    answers(1)
    try await auto.resumeAfterPin()

    // Then
    try await reached(voice, .available)
  }

  @Test("should resume after the PIN a download a process that died left")
  func resumesAfterPin() async throws {
    // Given - DOWNLOADING with a part, and nothing enqueued in this process
    let file = try await received(
      "file", kind: "FILE", state: .downloading, localFile: "left.nyxb")
    try writePart("left.nyxb", Array(sealed.bytes[0..<1_000]))
    answers(1)
    let auto = autoDownloads()

    // When
    try await auto.resumeAfterPin()

    // Then - resumed with no new decision, though a file never starts on its own: it was started
    // before
    try await reached(file, .available)
    #expect(downloads.offsets == [1_000])
  }

  @Test(
    "should never resume on its own an organisation image a process that died left, handing it back to a tap"
  )
  func neverResumesAnOrganisationImage() async throws {
    // Given - an organisation's image the source tapped, DOWNLOADING with a part, in a process
    // that died
    let image = try await received(
      "org", kind: "IMAGE", conversationId: Self.whistleID, state: .downloading,
      localFile: "org.nyxb")
    try writePart("org.nyxb", Array(sealed.bytes[0..<1_000]))
    answers(1)
    let auto = autoDownloads()

    // When - the next process's PIN
    try await auto.resumeAfterPin()
    await settled(auto)

    // Then - no grant, no GET, and the item waits for another tap
    #expect(grants.downloadRequests.isEmpty)
    #expect(downloads.offsets.isEmpty)
    #expect(try await state(image) == TransferState.remote.rawValue)
  }

  @Test(
    "should choose no whistle item of a stored descriptor, in any state, on any network")
  func choosesNoWhistleItem() async throws {
    // Given - an organisation's image waiting, and one left DOWNLOADING by a tap this process no
    // longer knows of
    let waiting = try await received("org-1", kind: "IMAGE", conversationId: Self.whistleID)
    let started = try await received(
      "org-2", kind: "IMAGE", conversationId: Self.whistleID, state: .downloading)
    answers(2)
    let auto = autoDownloads()

    // When - on Wi-Fi, in the foreground, and on every network change after
    auto.enqueue("org-1")
    auto.enqueue("org-2")
    await settled(auto)
    conditions.network = .metered
    await settled(auto)
    conditions.network = .unmetered
    await settled(auto)

    // Then
    #expect(grants.downloadRequests.isEmpty)
    #expect(try await state(waiting) == TransferState.remote.rawValue)
    #expect(try await state(started) == TransferState.downloading.rawValue)
  }

  @Test("should leave an item the user tapped to the download job")
  func leavesTappedItems() async throws {
    // Given
    let voice = try await received("voice", state: .downloading)
    tapped.add(voice)
    let auto = autoDownloads()

    // When
    auto.enqueue("voice")
    try await auto.resumeAfterPin()
    await settled(auto)

    // Then
    #expect(grants.downloadRequests.isEmpty)
  }

  @Test("should never dial, and ask again on the next connection")
  func neverDials() async throws {
    // Given - no socket: the grant is never sent
    let webSocketRepository = FakeWebSocketRepository(connected: false)
    let voice = try await received("voice")
    grants.failDownload(.notSent(.notConnected))
    let store = store
    let auto = AutoDownloads(
      session: session, store: { store }, downloader: downloaderFactory(),
      policy: testAutoDownloadPolicy { Self.now }, tapped: tapped, conditions: conditions,
      webSocketRepository: webSocketRepository)

    // When
    auto.enqueue("voice")
    await settled(auto) { self.grants.downloadRequests.count == 1 && auto.runningCount == 0 }

    // Then - it waits, and nothing opened a socket for it
    #expect(try await state(voice) == TransferState.downloading.rawValue)
    #expect(grants.downloadRequests.count == 1)
    #expect(!webSocketRepository.calls.contains(.connect))
    #expect(!webSocketRepository.calls.contains { Self.isAwaitConnected($0) })

    // When - the app's own connection authenticates
    answers(1)
    webSocketRepository.connected = true

    // Then
    try await reached(voice, .available)
    #expect(!webSocketRepository.calls.contains(.connect))
  }

  private static func isAwaitConnected(_ call: FakeWebSocketRepository.Call) -> Bool {
    if case .awaitConnected = call { return true }
    return false
  }

  @Test("should leave an item refused for good to a tap, deciding it no more")
  func leavesRefusedForGood() async throws {
    // Given - a daily limit on the mediator
    let voice = try await received("voice")
    grants.failDownload(.refused(code: .rateLimited, retryAfterSeconds: 3_600))
    let auto = autoDownloads()
    auto.enqueue("voice")
    await settled(auto) { self.grants.downloadRequests.count == 1 && auto.runningCount == 0 }
    #expect(try await state(voice) == TransferState.remote.rawValue)

    // When - something else wakes the downloads, and a network change too
    try await received("other", kind: "FILE")
    auto.enqueue("other")
    conditions.network = .metered
    await settled(auto)

    // Then - asked once, and not again
    #expect(grants.downloadRequests.count == 1)
    #expect(try await state(voice) == TransferState.remote.rawValue)
  }

  @Test("should stop the download the user stops, keep its part, and leave the item to a tap")
  func leavesAStoppedDownloadToATap() async throws {
    // Given - a voice note downloading, its GET hanging after 70 000 bytes
    let voice = try await received("voice")
    grants.grantDownload(ciphertextSize: sealed.ciphertextSize)
    hangingAnswer(landed: 70_000)
    let auto = autoDownloads()
    auto.enqueue("voice")
    await settled(auto) { self.downloads.offsets.count == 1 }
    #expect(try await state(voice) == TransferState.downloading.rawValue)

    // When - the user stops it, and the transfer layer moves the row as it does
    auto.leaveToTap(voice)
    _ = try await store.transition(voice, from: [.downloading], to: .remote)
    await settled(auto) { auto.runningCount == 0 }

    // Then - the download ended with what landed kept, and nothing asked again
    #expect(try await state(voice) == TransferState.remote.rawValue)
    #expect(try await partLength(voice) == 70_000)
    #expect(grants.downloadRequests.count == 1)

    // When - something else wakes the downloads, and a network change too
    try await received("other", kind: "FILE")
    auto.enqueue("other")
    conditions.network = .metered
    await settled(auto)

    // Then - the voice note is a tap's now, decided no more
    #expect(grants.downloadRequests.count == 1)
    #expect(try await state(voice) == TransferState.remote.rawValue)
  }

  @Test("should hold to 50 automatic downloads from one sender a day")
  func holdsToTheDailyCap() async throws {
    // Given - 51 voice notes from one contact
    var items: [String] = []
    for index in 1...51 { items.append(try await received("v\(index)")) }
    answers(50)
    let auto = autoDownloads()

    // When
    for index in 1...51 { auto.enqueue("v\(index)") }
    for item in items.dropLast() { try await reached(item, .available) }
    await settled(auto) { auto.runningCount == 0 }

    // Then - the 51st waits for a tap
    #expect(grants.downloadRequests.count == 50)
    var available = 0
    for item in items {
      if try await state(item) == TransferState.available.rawValue { available += 1 }
    }
    #expect(available == 50)
    #expect(try await state(items[50]) == TransferState.remote.rawValue)
  }
}
