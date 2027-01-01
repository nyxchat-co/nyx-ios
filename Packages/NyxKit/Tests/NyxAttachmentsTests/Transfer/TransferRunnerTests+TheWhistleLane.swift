import Foundation
import NyxBlobCrypto
import NyxDomain
import NyxPersistence
import NyxProtocol
import NyxTestSupport
import Testing
import os

@testable import NyxAttachments

/// The tests of `TransferRunnerTests` on the whistle lane.
extension TransferRunnerTests {
  // MARK: - the whistle lane

  /// An `ENCRYPTED` item of a message in the whistle thread `conversationId`.
  func givenWhistleItem(
    _ conversationId: String = "whistle-1", messageId: String = "whistle-message",
    itemId: String = "whistle-item", timestamp: Int64 = 1_000
  ) async throws {
    try await db.conversations.insertConversation(testConversation(conversationId, type: .whistle))
    try await db.messages.insertMessage(
      testMessage(messageId, timestamp: timestamp, conversationId: conversationId))
    try ciphertextFile(
      attachmentsDir, "\(itemId).nyxb", try NyxBlob.ciphertextSize(paddedSize: Self.padded))
    try await db.attachments.insertAttachments([
      testItem(
        itemId, messageId, .encrypted, size: Self.padded - 100, paddedSize: Self.padded,
        localFile: "\(itemId).nyxb", blobKey: Data(repeating: 1, count: 32),
        digest: Data(repeating: 2, count: 32), conversationId: conversationId)
    ])
  }

  /// A received item of a whistle thread, `DOWNLOADING` and tapped.
  func givenWhistleDownload(
    _ conversationId: String, messageId: String, itemId: String, timestamp: Int64
  ) async throws {
    try await db.conversations.insertConversation(testConversation(conversationId, type: .whistle))
    try await db.messages.insertMessage(
      testReceivedMessage(messageId, conversationId: conversationId, timestamp: timestamp))
    try await db.attachments.insertAttachments([
      testReceivedItem(
        itemId, messageId, .downloading, sealed,
        blobId: itemId.padding(toLength: 22, withPad: "C", startingAt: 0),
        conversationId: conversationId)
    ])
    tapped.add(itemId)
  }

  /// A lane with its own grants, uploads and downloads, which the test fills.
  struct TestLane {
    let grants = FakeBlobGrants()
    let uploads = FakeBlobUploads()
    let downloads = FakeBlobDownloads()
    var mailbox = false

    var lane: BlobLane {
      BlobLane(grants: grants, uploads: uploads, downloads: downloads, mailbox: mailbox)
    }
  }

  /// A repository that says each of `conversationIds` takes files.
  func takingFiles(_ conversationIds: String...) -> FakeWhistleAttachmentsRepository {
    let whistles = FakeWhistleAttachmentsRepository()
    let taking = Set(conversationIds)
    whistles.stub {
      $0.support = { id in
        taking.contains(id) ? .supported(receive: [.file], maxBytes: 104_857_600) : .unknown
      }
    }
    return whistles
  }

  /// The lanes of whistle threads by conversation id.
  func lanesOf(_ lanes: [String: TestLane]) -> FakeLanesByConversation {
    let accounts = FakeLanesByConversation()
    for (id, lane) in lanes { accounts.set(lane.lane, for: id) }
    return accounts
  }

  static let notConnected = BlobControlFailure.notSent(.notConnected)

  @Test("should leave a whistle thread's message to the whistle lane, the main pass never reads it")
  func mainPassLeavesWhistleMessage() async throws {
    // Given - a main message and a whistle message, both encrypted
    try await encryptedItem()
    try await givenWhistleItem()
    grants.grant()
    uploads.answerPut(.complete)

    // When - the main lane's pass
    _ = try await runner().run([.prepare, .upload])

    // Then - only the main message went
    #expect(dispatch.dispatched == [Self.messageID])
    #expect(try await stateOf("whistle-item") == TransferState.encrypted.rawValue)
  }

  @Test("should send a whistle descriptor with no wait for the main socket, which is not its link")
  func whistleDescriptorNeedsNoMainSocket() async throws {
    // Given - a whistle item whose lane has the grant, and a main socket that is down
    try await givenWhistleItem()
    webSocket.connected = false
    let lane = TestLane()
    lane.grants.grant()
    lane.uploads.answerPut(.complete)

    // When - the whistle lane's pass
    let result = try await runner(
      lane: .whistle, whistleLanes: lanesOf(["whistle-1": lane]), whistles: takingFiles("whistle-1")
    ).run([.prepare, .upload, .download])

    // Then - the grant went by the whistle lane, and the descriptor was handed over
    #expect(result == .done)
    #expect(dispatch.dispatched == ["whistle-message"])
    #expect(lane.grants.uploadRequests.count == 1)
    #expect(grants.uploadRequests.isEmpty)
  }

  @Test("should make an object the account was granted anew, and upload it by the mailbox")
  func accountObjectGoesAgainByTheMailbox() async throws {
    // Given - a linked device, and an item of a chat now on its mailbox that the account uploaded
    try await db.conversations.insertConversation(testConversation("mail-1"))
    try await db.messages.insertMessage(testMessage("mail-message", conversationId: "mail-1"))
    try await db.linkOnMailbox("mail-1")
    try FileManager.default.createDirectory(at: attachmentsDir, withIntermediateDirectories: true)
    try Data(sealed.bytes).write(to: attachmentsDir.appending(path: "mail-item.nyxb"))
    try await db.attachments.insertAttachments([
      testItem(
        "mail-item", "mail-message", .uploaded, size: sealed.size, paddedSize: sealed.paddedSize,
        localFile: "mail-item.nyxb", blobId: "account-blob", blobKey: sealed.key,
        digest: sealed.digest, uploadedAt: 1, conversationId: "mail-1")
    ])
    let lane = TestLane(mailbox: true)
    lane.grants.grant()
    lane.uploads.answerPut(.complete)

    let runner = runner(lane: .whistle, whistleLanes: lanesOf(["mail-1": lane]))

    // When / Then - a pass that only sends leaves the account's object unnamed and unsent
    #expect(try await runner.run([.upload]) == .done)
    #expect(try await stateOf("mail-item") == TransferState.uploaded.rawValue)
    #expect(dispatch.dispatched.isEmpty)

    // When - the pass that prepares, then one that sends
    #expect(try await runner.run([.prepare]) == .done)
    #expect(try await runner.run([.upload]) == .done)

    // Then - a fresh object by the mailbox, marked as one, and nothing by the account
    let item = try await db.stored("mail-item")
    #expect(item.blobId != nil && item.blobId != "account-blob")
    #expect(item.blobKey != sealed.key)
    #expect(item.uploadUrl == UploadSession.complete(mailbox: true))
    #expect(lane.grants.uploadRequests.count == 1)
    #expect(grants.uploadRequests.isEmpty)
    #expect(dispatch.dispatched == ["mail-message"])
  }

  @Test("should not send what the preparing pass took back after the send pass read it")
  func staleReadOfAnItemTakenBack() async throws {
    // Given - the items of a message as a pass that only sends read them, all uploaded by the account
    try await db.conversations.insertConversation(testConversation("mail-1"))
    try await db.messages.insertMessage(testMessage("mail-message", conversationId: "mail-1"))
    try await db.linkOnMailbox("mail-1")
    try await db.attachments.insertAttachments([
      testItem(
        "mail-item", "mail-message", .uploaded, size: sealed.size, paddedSize: sealed.paddedSize,
        localFile: "mail-item.nyxb", blobId: "account-blob", blobKey: sealed.key,
        digest: sealed.digest, uploadedAt: 1, conversationId: "mail-1")
    ])
    let read = try await store.items("mail-message")

    // When - the preparing pass takes the item back before that pass works on what it read
    #expect(try await store.encryptAccountBlobsAgain("mail-message"))
    let outcome = try await runner(lane: .whistle).message(
      "mail-message", read, [.upload], { _ in }, TransferRunner.Run(token: 0, conversationId: nil))

    // Then - it waits for the preparation
    guard case .preparationPending = outcome else {
      Issue.record("Expected the message to wait for its preparation")
      return
    }
    #expect(dispatch.dispatched.isEmpty)
  }

  @Test("should pass over a whistle message whose link is down and go on with another account's")
  func whistlePassesOverDownLink() async throws {
    // Given - the older message's account has no link up, the newer one's has
    try await givenWhistleItem(
      "whistle-1", messageId: "whistle-message-1", itemId: "whistle-item-1")
    try await givenWhistleItem(
      "whistle-2", messageId: "whistle-message-2", itemId: "whistle-item-2", timestamp: 2_000)
    let down = TestLane()
    down.grants.fail(Self.notConnected)
    let up = TestLane()
    up.grants.grant()
    up.uploads.answerPut(.complete)

    // When
    let result = try await runner(
      lane: .whistle, whistleLanes: lanesOf(["whistle-1": down, "whistle-2": up]),
      whistles: takingFiles("whistle-1", "whistle-2")
    ).run([.prepare, .upload])

    // Then - the account with a link sent, the other was asked once and waits for its link
    #expect(result == .done)
    #expect(dispatch.dispatched == ["whistle-message-2"])
    #expect(down.grants.uploadRequests.count == 1)
    #expect(try await stateOf("whistle-item-1") == TransferState.encrypted.rawValue)
    #expect(try await messageStatus("whistle-message-1") == MessageStatus.sending.rawValue)
  }

  @Test("should still end a main pass at the first message that waits for the socket")
  func mainPassEndsAtFirstWait() async throws {
    // Given - two messages, and a grant that finds the socket not connected for the first
    try await encryptedItem()
    try await secondEncryptedMessage()
    grants.fail(Self.notConnected)
    grants.fail(Self.notConnected)
    webSocket.connected = false

    // When
    let result = try await runner().run([.upload])

    // Then - the main account has one socket, so nothing behind the first message is tried
    #expect(result == .waitForConnection)
    #expect(grants.uploadRequests.count == 1)
    #expect(webSocket.calls.contains(.awaitConnected(timeoutMs: 10_000)))
  }

  @Test("should pass over a whistle download whose link is down and download another account's")
  func whistleDownloadPassesOverDownLink() async throws {
    // Given - the older download's account has no link, the newer one's serves
    try await givenWhistleDownload(
      "whistle-1", messageId: "org-message-1", itemId: "org-item-1", timestamp: 1_000)
    try await givenWhistleDownload(
      "whistle-2", messageId: "org-message-2", itemId: "org-item-2", timestamp: 2_000)
    let down = TestLane()
    down.grants.failDownload(Self.notConnected)
    let up = TestLane()
    up.grants.grantDownload(
      ciphertextSize: sealed.ciphertextSize,
      blobId: "org-item-2".padding(toLength: 22, withPad: "C", startingAt: 0))
    up.downloads.serve(sealed.bytes)

    // When
    let result = try await runner(
      lane: .whistle, whistleLanes: lanesOf(["whistle-1": down, "whistle-2": up])
    ).run([.download])

    // Then
    #expect(result == .done)
    #expect(try await stateOf("org-item-2") == TransferState.available.rawValue)
    #expect(try await stateOf("org-item-1") == TransferState.downloading.rawValue)
    #expect(down.grants.downloadRequests.count == 1)
  }

  @Test("should leave an upload alone while a download of the same lane runs, as the two loops do")
  func whistleUploadAndDownloadRunTogether() async throws {
    // Given - an upload that holds its grant request open, and a tapped download behind it
    try await givenWhistleItem()
    try await givenWhistleDownload(
      "whistle-2", messageId: "org-message", itemId: "org-item", timestamp: 2_000)
    let sending = TestLane()
    sending.grants.grant()
    sending.uploads.answerPut(.complete)
    let held = TestGate()
    let reached = TestGate()
    sending.grants.onRequest { _ in
      reached.open()
      try await held.wait()
    }
    let receiving = TestLane()
    receiving.grants.grantDownload(
      ciphertextSize: sealed.ciphertextSize,
      blobId: "org-item".padding(toLength: 22, withPad: "C", startingAt: 0))
    receiving.downloads.serve(sealed.bytes)
    let runner = runner(
      lane: .whistle, whistleLanes: lanesOf(["whistle-1": sending, "whistle-2": receiving]),
      whistles: takingFiles("whistle-1"))

    // When - the sending pass is held at its grant, and a download pass runs beside it
    let upload = Task { try await runner.run([.prepare, .upload]) }
    try await reached.wait()
    let download = try await runner.run([.download])

    // Then - the download finished while the upload was still waiting
    #expect(download == .done)
    #expect(try await stateOf("org-item") == TransferState.available.rawValue)
    #expect(dispatch.dispatched.isEmpty)
    held.open()
    #expect(try await upload.value == .done)
    #expect(dispatch.dispatched == ["whistle-message"])
  }

  @Test("should run the uploads of two whistle accounts side by side, each given its conversation")
  func whistleAccountsRunSideBySide() async throws {
    // Given - the first account's upload holds its grant request open, the second's is ready
    try await givenWhistleItem(
      "whistle-1", messageId: "whistle-message-1", itemId: "whistle-item-1")
    try await givenWhistleItem(
      "whistle-2", messageId: "whistle-message-2", itemId: "whistle-item-2", timestamp: 2_000)
    let slow = TestLane()
    slow.grants.grant()
    slow.uploads.answerPut(.complete)
    let held = TestGate()
    let reached = TestGate()
    slow.grants.onRequest { _ in
      reached.open()
      try await held.wait()
    }
    let quick = TestLane()
    quick.grants.grant()
    quick.uploads.answerPut(.complete)
    let runner = runner(
      lane: .whistle, whistleLanes: lanesOf(["whistle-1": slow, "whistle-2": quick]),
      whistles: takingFiles("whistle-1", "whistle-2"))

    // When - the first account's pass is held at its grant, and the second's runs beside it
    let first = Task { try await runner.run([.prepare, .upload], conversationId: "whistle-1") }
    try await reached.wait()
    let second = try await runner.run([.prepare, .upload], conversationId: "whistle-2")

    // Then - the second account's message went while the first was still waiting
    #expect(second == .done)
    #expect(dispatch.dispatched == ["whistle-message-2"])
    #expect(quick.grants.uploadRequests.count == 1)
    held.open()
    #expect(try await first.value == .done)
    #expect(dispatch.dispatched == ["whistle-message-2", "whistle-message-1"])
  }

  @Test("should make a second pass of a phase wait for the first, in a whistle conversation")
  func whistlePassesOfOnePhaseTakeTurns() async throws {
    // Given - a pass holding its grant request open
    try await givenWhistleItem()
    let lane = TestLane()
    lane.grants.grant()
    lane.uploads.answerPut(.complete)
    let held = TestGate()
    let reached = TestGate()
    lane.grants.onRequest { _ in
      reached.open()
      try await held.wait()
    }
    let runner = runner(
      lane: .whistle, whistleLanes: lanesOf(["whistle-1": lane]),
      whistles: takingFiles("whistle-1"))
    let first = Task { try await runner.run([.prepare, .upload], conversationId: "whistle-1") }
    try await reached.wait()

    // When - a second pass of the same phase starts
    let second = Task { try await runner.run([.upload], conversationId: "whistle-1") }
    try await Task.sleep(for: .milliseconds(50))

    // Then - it asks for nothing until the first lets go, and finds the message sent
    #expect(lane.grants.uploadRequests.count == 1)
    held.open()
    #expect(try await first.value == .done)
    #expect(try await second.value == .done)
    #expect(lane.grants.uploadRequests.count == 1)
    #expect(dispatch.dispatched == ["whistle-message"])
  }

  @Test("should make a second pass of a phase wait for the first on the main lane")
  func mainPassesOfOnePhaseTakeTurns() async throws {
    // Given - a pass holding its grant request open
    try await encryptedItem()
    grants.grant()
    uploads.answerPut(.complete)
    let held = TestGate()
    let reached = TestGate()
    grants.onRequest { _ in
      reached.open()
      try await held.wait()
    }
    let runner = runner()
    let first = Task { try await runner.run([.upload]) }
    try await reached.wait()

    // When - a second pass of the same phase starts
    let second = Task { try await runner.run([.upload]) }
    try await Task.sleep(for: .milliseconds(50))

    // Then - it asks for nothing until the first lets go
    #expect(grants.uploadRequests.count == 1)
    held.open()
    #expect(try await first.value == .done)
    #expect(try await second.value == .done)
    #expect(grants.uploadRequests.count == 1)
  }

  @Test("should leave every other conversation's message alone in a pass given one conversation")
  func conversationPassReadsOnlyItsOwn() async throws {
    // Given
    try await givenWhistleItem(
      "whistle-1", messageId: "whistle-message-1", itemId: "whistle-item-1")
    try await givenWhistleItem(
      "whistle-2", messageId: "whistle-message-2", itemId: "whistle-item-2", timestamp: 2_000)
    let first = TestLane()
    first.grants.grant()
    first.uploads.answerPut(.complete)
    let second = TestLane()
    second.grants.grant()
    second.uploads.answerPut(.complete)

    // When
    _ = try await runner(
      lane: .whistle, whistleLanes: lanesOf(["whistle-1": first, "whistle-2": second]),
      whistles: takingFiles("whistle-1", "whistle-2")
    ).run([.prepare, .upload], conversationId: "whistle-1")

    // Then
    #expect(dispatch.dispatched == ["whistle-message-1"])
    #expect(second.grants.uploadRequests.isEmpty)
    #expect(try await stateOf("whistle-item-2") == TransferState.encrypted.rawValue)
  }

  @Test("should keep the order of the queue in a pass given one conversation")
  func conversationPassHoldsNoUploadBack() async throws {
    // Given - an encrypted message, and a newer one still to prepare
    try await givenWhistleItem(
      "whistle-1", messageId: "whistle-message-1", itemId: "whistle-item-1")
    try await db.messages.insertMessage(
      testMessage("whistle-message-2", timestamp: 2_000, conversationId: "whistle-1"))
    sources.add(Self.source, [UInt8](repeating: 3, count: 5_000))
    try await db.attachments.insertAttachments([
      testItem(
        "whistle-item-2", "whistle-message-2", .preparing, size: 5_000, sourceUri: Self.source,
        conversationId: "whistle-1")
    ])
    let lane = TestLane()
    for blobId in [testBlobID, "iy7Z1u_E9jHEhjwiMU7tpg"] {
      lane.grants.grant(blobId: blobId)
      lane.uploads.answerPut(.complete)
    }
    let (phases, onPhase) = phaseRecorder()

    // When
    _ = try await runner(
      lane: .whistle, whistleLanes: lanesOf(["whistle-1": lane]), whistles: takingFiles("whistle-1")
    ).run([.prepare, .upload], conversationId: "whistle-1", onPhase: onPhase)

    // Then - the older one did not wait for the preparation
    #expect(Self.turns(phases.withLock { $0 }) == [.upload, .prepare, .upload])
    #expect(dispatch.dispatched == ["whistle-message-1", "whistle-message-2"])
  }

  @Test("should download only the tapped items of the conversation a pass is given")
  func conversationPassDownloadsOnlyItsOwn() async throws {
    // Given - a tapped download in each of two whistle threads
    try await givenWhistleDownload(
      "whistle-1", messageId: "org-message-1", itemId: "org-item-1", timestamp: 1_000)
    try await givenWhistleDownload(
      "whistle-2", messageId: "org-message-2", itemId: "org-item-2", timestamp: 2_000)
    let first = TestLane()
    first.grants.grantDownload(
      ciphertextSize: sealed.ciphertextSize,
      blobId: "org-item-1".padding(toLength: 22, withPad: "C", startingAt: 0))
    first.downloads.serve(sealed.bytes)
    let second = TestLane()

    // When
    _ = try await runner(
      lane: .whistle, whistleLanes: lanesOf(["whistle-1": first, "whistle-2": second])
    ).run([.download], conversationId: "whistle-1")

    // Then
    #expect(try await stateOf("org-item-1") == TransferState.available.rawValue)
    #expect(try await stateOf("org-item-2") == TransferState.downloading.rawValue)
    #expect(second.grants.downloadRequests.isEmpty)
  }

  @Test("should name the whistle conversations that have work, and no other")
  func namesConversationsWithWork() async throws {
    // Given - a sending message and a tapped download in two whistle threads, an untapped
    // download in a third, and a main message
    try await encryptedItem()
    try await givenWhistleItem(
      "whistle-1", messageId: "whistle-message-1", itemId: "whistle-item-1")
    try await givenWhistleDownload(
      "whistle-2", messageId: "org-message-2", itemId: "org-item-2", timestamp: 2_000)
    try await givenWhistleDownload(
      "whistle-3", messageId: "org-message-3", itemId: "org-item-3", timestamp: 3_000)
    tapped.remove("org-item-3")

    // When
    let whistle = try await runner(lane: .whistle).conversationsWithWork()
    let main = try await runner(lane: .main).conversationsWithWork()

    // Then
    #expect(whistle == ["whistle-1", "whistle-2"])
    #expect(main == [testConversationID])
  }

  @Test("should name no conversation, and read no storage, when the session is not usable")
  func namesNothingWithoutSession() async throws {
    try await givenWhistleItem()
    session.usable = false

    let named = try await runner(lane: .whistle).conversationsWithWork()

    #expect(named.isEmpty)
    #expect(resolved.events == [])
  }

  @Test("should not count a whistle pass that spent its tries while Tor was not ready as stalled")
  func whistleOutageIsNotStalled() async throws {
    // Given - an upload whose grant is never given, over more passes than the stall rule allows,
    // with Tor down
    try await givenWhistleItem()
    let lane = TestLane()
    let tor = OSAllocatedUnfairLock(initialState: false)
    let runner = runner(
      lane: .whistle, whistleLanes: lanesOf(["whistle-1": lane]),
      whistles: takingFiles("whistle-1"), networkReady: { tor.withLock { $0 } })
    func pass() async throws -> TransferPassResult {
      for _ in 0..<5 { lane.grants.fail(.refused(code: .unavailable, retryAfterSeconds: nil)) }
      return try await runner.run([.upload], conversationId: "whistle-1")
    }

    // When - passes with Tor down, then as many as the rule allows less one with Tor up
    for _ in 0..<(TransferRunner.maxStalledPasses + 2) { _ = try await pass() }
    tor.withLock { $0 = true }
    var up: [TransferPassResult] = []
    for _ in 0..<(TransferRunner.maxStalledPasses - 1) { up.append(try await pass()) }

    // Then - the outage cost the message nothing
    #expect(up.allSatisfy(Self.isRetry))
    #expect(try await messageStatus("whistle-message") == MessageStatus.sending.rawValue)

    // When - one more with Tor up is the fifth that counts
    _ = try await pass()

    // Then
    #expect(try await messageStatus("whistle-message") == MessageStatus.failed.rawValue)
    #expect(failures.of("whistle-message")?.reason == .retriesSpent)
  }

  @Test("should not count a whistle download pass that spent its tries while Tor was not ready")
  func whistleDownloadOutageIsNotStalled() async throws {
    // Given - a tapped download whose grant is never given
    try await givenWhistleDownload(
      "whistle-1", messageId: "org-message", itemId: "org-item", timestamp: 1_000)
    let lane = TestLane()
    let tor = OSAllocatedUnfairLock(initialState: false)
    let runner = runner(
      lane: .whistle, whistleLanes: lanesOf(["whistle-1": lane]),
      networkReady: { tor.withLock { $0 } })
    func pass() async throws {
      for _ in 0..<5 {
        lane.grants.failDownload(.refused(code: .unavailable, retryAfterSeconds: nil))
      }
      _ = try await runner.run([.download], conversationId: "whistle-1")
    }

    // When - passes with Tor down, then as many as the rule allows less one with Tor up
    for _ in 0..<(TransferRunner.maxStalledPasses + 2) { try await pass() }
    tor.withLock { $0 = true }
    for _ in 0..<(TransferRunner.maxStalledPasses - 1) { try await pass() }

    // Then - still waiting for its retry, still tapped
    #expect(try await stateOf("org-item") == TransferState.downloading.rawValue)

    // When - the fifth that counts
    try await pass()

    // Then - it stops, REMOTE again, and a tap tries once more
    #expect(try await stateOf("org-item") == TransferState.remote.rawValue)
  }

  @Test("should run nothing of the main account in the whistle lane")
  func whistleLaneRunsNothingOfMain() async throws {
    // Given
    try await encryptedItem()
    grants.grant()
    uploads.answerPut(.complete)

    // When
    let result = try await runner(lane: .whistle).run([.prepare, .upload, .download])

    // Then
    #expect(result == .done)
    #expect(dispatch.dispatched.isEmpty)
    #expect(grants.uploadRequests.isEmpty)
  }

  @Test("should reach for the link no more for a message that waits only for the other side")
  func waitingForThePeerIsNoNetworkWork() async throws {
    // Given - a whistle message uploaded, its descriptor not sent
    try await givenWhistleItem()
    let lane = TestLane()
    lane.grants.grant()
    lane.uploads.answerPut(.complete)
    // The descriptor leaves the message `sending`
    dispatch.onDispatch { _ in }
    let runner = runner(
      lane: .whistle, whistleLanes: lanesOf(["whistle-1": lane]), whistles: takingFiles("whistle-1")
    )
    _ = try await runner.run([.upload], conversationId: "whistle-1")
    #expect(try await runner.needsNetwork(conversationId: "whistle-1"))
    #expect(await runner.hasUnsent())

    // When - it waits for a session, so that no pass can send it
    dispatch.waits("whistle-message")

    // Then - it takes no turn and holds no other lane's wait, and stays queued
    #expect(try await !runner.needsNetwork(conversationId: "whistle-1"))
    #expect(await !runner.hasUnsent())
    #expect(try await runner.conversationsWithWork() == ["whistle-1"])
  }

  @Test("should bring the link up before a grant and a descriptor, and send neither without it")
  func linkIsWaitedForBeforeEachStep() async throws {
    // Given
    try await givenWhistleItem()
    let lane = TestLane()
    lane.grants.grant()
    lane.uploads.answerPut(.complete)
    let up = OSAllocatedUnfairLock(initialState: false)
    let asked = OSAllocatedUnfairLock(initialState: 0)
    let runner = runner(
      lane: .whistle, whistleLanes: lanesOf(["whistle-1": lane]),
      whistles: takingFiles("whistle-1"),
      linkReady: { _ in
        asked.withLock { $0 += 1 }
        return up.withLock { $0 }
      })

    // When - the link does not come up
    let down = try await runner.run([.upload], conversationId: "whistle-1")

    // Then - nothing was asked of it
    #expect(down == .done)
    #expect(lane.grants.uploadRequests.isEmpty)

    // When - it comes up
    up.withLock { $0 = true }
    _ = try await runner.run([.upload], conversationId: "whistle-1")

    // Then - once before the grant, and once more before the descriptor
    #expect(dispatch.dispatched == ["whistle-message"])
    #expect(asked.withLock { $0 } == 3)
    #expect(runner.tally(conversationId: "whistle-1").moved == 1)
  }
}
