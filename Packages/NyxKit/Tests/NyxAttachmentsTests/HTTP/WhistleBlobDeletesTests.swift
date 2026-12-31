import Foundation
import NyxDomain
import NyxPersistence
import NyxProtocol
import NyxTestSupport
import Testing
import os

@testable import NyxAttachments

/// `WhistleBlobDeletes` (`docs/protocols/attachments.md`, "Lifetimes"): once a whistle gateway
/// reports an item `fetched`, one `blob-delete` per item goes through the blob control, the item's
/// marker becomes `DONE` on `blob-deleted` or on a refusal that leaves nothing to do, and stays
/// `PENDING` for the next pass on anything that may pass; the row and the local copy stay. Passes
/// run on a wake and on each connection, only with a usable session. The port of nyx-android's
/// `WhistleBlobDeletesTest`, case for case.
///
/// The store is the real `AttachmentStore` over an encrypted database in a folder of the test's
/// own; the grants are a fake, and the connections a stream the test yields to. Where Android runs
/// the passes with `runCurrent()`, a test waits until they have ended
/// (`WhistleBlobDeletes.passCount`).
@Suite(.timeLimit(.minutes(1)))
final class WhistleBlobDeletesTests: Sendable {
  static let whistleID = "whistle-1"
  /// The conversation id the helper's items carry, which the lane of `grants` serves.
  static let threadID = "conversation-1"
  static let otherWhistleID = "whistle-2"
  static let messageID = "sent-1"
  static let otherMessageID = "sent-2"
  static let firstBlob = "AAAAAAAAAAAAAAAAAAAAAA"
  static let secondBlob = "BBBBBBBBBBBBBBBBBBBBBB"
  static let thirdBlob = "CCCCCCCCCCCCCCCCCCCCCC"

  let folder = TemporaryFolder()
  let database: NyxDatabase
  let store: AttachmentStore
  let grants = FakeBlobGrants()

  /// The grants of the second whistle account, whose link is its own.
  let otherGrants = FakeBlobGrants()
  let lanes = FakeLanesByConversation()
  let session = FakeSessionUsable()
  let sink = RecordingLogSink()
  let storeReads = OSAllocatedUnfairLock(initialState: 0)
  let connections: AsyncStream<String>
  let connection: AsyncStream<String>.Continuation

  /// The accounts, each `did:<conversation>`: the links that are up, and those asked to come up.
  let up = OSAllocatedUnfairLock(initialState: true)
  let dialled = OSAllocatedUnfairLock(initialState: [String]())
  let dropped = OSAllocatedUnfairLock(initialState: [String]())
  let alreadyUp = OSAllocatedUnfairLock(initialState: Set<String>())
  let maximum = OSAllocatedUnfairLock(initialState: false)
  let gaps = TestClock()

  static let thread = "did:\(threadID)"
  static let otherThread = "did:\(otherWhistleID)"

  init() async throws {
    try FileManager.default.createDirectory(at: folder.url, withIntermediateDirectories: true)
    database = try NyxDatabase.open(
      passphraseProvider: FakeDatabasePassphraseProvider(
        passphrase: (0..<32).map { UInt8(truncatingIfNeeded: $0 &* 37 &+ 11) }),
      directory: folder.url.appending(path: "db", directoryHint: .isDirectory))
    store = AttachmentStore(database: database)
    (connections, connection) = AsyncStream<String>.makeStream()
    lanes.set(BlobLane(grantsOnly: grants), for: Self.threadID)
    lanes.set(BlobLane(grantsOnly: otherGrants), for: Self.otherWhistleID)
    try await ConversationStore(database: database).insertConversation(
      ConversationRecord(
        id: Self.whistleID, displayName: nil, participants: "[]", timestamp: 0,
        type: ConversationType.whistle.rawValue))
    try await MessageStore(database: database).insertMessage(
      MessageRecord(
        id: Self.messageID, wireId: Self.messageID, conversationId: Self.whistleID,
        senderId: "did:peer:2.Ez6LSour",
        content: "", timestamp: 1_000, status: MessageStatus.delivered.rawValue,
        type: MessageType.file.rawValue))
  }

  deinit {
    try? database.close()
  }

  private func deletes(
    mailbox: Bool = true, turns: ChatTurns? = nil,
    visibility: DeletesVisibility = DeletesVisibility()
  ) -> WhistleBlobDeletes {
    let store = store
    let lanes = lanes
    let connections = connections
    let storeReads = storeReads
    return WhistleBlobDeletes(
      session: session,
      store: {
        storeReads.withLock { $0 += 1 }
        return store
      },
      lanes: { lanes },
      connections: { connections },
      thread: { conversationId in
        WhistleThread(
          whistleDid: "did:\(conversationId)", organisation: "did:org", isOpen: true,
          isMailbox: mailbox)
      },
      isUp: { [alreadyUp] did in alreadyUp.withLock { $0.contains(did) } },
      awaitUp: { [up, dialled] did in
        dialled.withLock { $0.append(did) }
        return up.withLock { $0 }
      },
      giveUp: { [dropped] did in dropped.withLock { $0.append(did) } },
      maximum: { [maximum] in maximum.withLock { $0 } },
      // A mailbox below Maximum takes no turn: only a test of the turns gives its own line
      turns: turns ?? ChatTurns(clock: gaps, randomUnit: { 0.5 }),
      visible: { visibility.isVisible() }, stops: { visibility.stops },
      log: sink.log(.attachments))
  }

  /// An item this device uploaded to the thread, `index` of `messageId`, with its local copy.
  private func uploaded(
    _ id: String, _ index: Int, _ blobId: String, _ localFile: String,
    messageId: String = WhistleBlobDeletesTests.messageID,
    conversationId: String = WhistleBlobDeletesTests.threadID
  ) async throws {
    try Data(count: 16).write(to: folder.url.appending(path: localFile))
    try await store.insertAttachments([
      AttachmentRecord(
        id: id, messageId: messageId, conversationId: conversationId,
        messageTimestamp: 1_000, itemIndex: index, kind: "FILE",
        mediaType: "application/pdf", filename: "report.pdf", size: 0, paddedSize: 0,
        blobId: blobId, blobKey: Data(count: 32), digest: Data(count: 32), localFile: localFile,
        transferState: TransferState.uploaded.rawValue)
    ])
  }

  /// The gateway's report for `index`, as the fetch-status write applies it.
  private func fetched(_ index: Int, messageId: String = WhistleBlobDeletesTests.messageID)
    async throws
  {
    _ = try await store.setPeerFetchState(
      messageId: messageId, itemIndex: index, state: PeerFetchState.fetched.rawValue)
  }

  private func marker(_ id: String) async throws -> String? {
    try await store.getAttachment(id)?.peerDeleteState
  }

  /// Waits until `deletes` has ended `count` passes.
  private func passes(_ deletes: WhistleBlobDeletes, _ count: Int) async throws {
    try #require(await waitUntil { deletes.passCount >= count })
  }

  // MARK: - Once per item

  @Test("should send one blob-delete per fetched item and mark it DONE on the answer")
  func oncePerItem() async throws {
    // Given - two items, the first fetched
    try await uploaded("a", 0, Self.firstBlob, "a.nyxb")
    try await uploaded("b", 1, Self.secondBlob, "b.nyxb")
    try await fetched(0)
    let deletes = deletes()

    // When
    deletes.wake()
    try await passes(deletes, 1)

    // Then - the first blob only
    #expect(grants.deleted == [Self.firstBlob])
    #expect(try await marker("a") == PeerDeleteState.done.rawValue)
    #expect(try await marker("b") == nil)

    // When - the second is fetched, and the deletes are woken again and again
    try await fetched(1)
    deletes.wake()
    try await passes(deletes, 2)
    deletes.wake()
    connection.yield(Self.thread)
    try await passes(deletes, 3)

    // Then - each blob once
    #expect(grants.deleted == [Self.firstBlob, Self.secondBlob])
    #expect(try await marker("b") == PeerDeleteState.done.rawValue)
  }

  @Test("should keep the row and the local copy")
  func keepsRowAndCopy() async throws {
    // Given
    try await uploaded("a", 0, Self.firstBlob, "a.nyxb")
    try await fetched(0)
    let deletes = deletes()

    // When
    deletes.wake()
    try await passes(deletes, 1)

    // Then
    let row = try #require(try await store.getAttachment("a"))
    #expect(row.transferState == TransferState.uploaded.rawValue)
    #expect(row.blobId == Self.firstBlob)
    #expect(row.localFile == "a.nyxb")
    #expect(row.peerFetchState == PeerFetchState.fetched.rawValue)
    #expect(
      FileManager.default.fileExists(
        atPath: folder.url.appending(path: "a.nyxb").path(percentEncoded: false)))
  }

  // MARK: - Answers

  @Test("should mark DONE on gone and on forbidden, which leave nothing to do")
  func goneAndForbidden() async throws {
    // Given
    try await uploaded("a", 0, Self.firstBlob, "a.nyxb")
    try await uploaded("b", 1, Self.secondBlob, "b.nyxb")
    try await fetched(0)
    try await fetched(1)
    grants.answerDelete(.failed(.refused(code: .gone, retryAfterSeconds: nil)))
    grants.answerDelete(.failed(.refused(code: .forbidden, retryAfterSeconds: nil)))
    let deletes = deletes()

    // When
    deletes.wake()
    try await passes(deletes, 1)
    deletes.wake()
    try await passes(deletes, 2)

    // Then - both settled after one request each
    #expect(grants.deleted == [Self.firstBlob, Self.secondBlob])
    #expect(try await marker("a") == PeerDeleteState.done.rawValue)
    #expect(try await marker("b") == PeerDeleteState.done.rawValue)
  }

  @Test("should keep PENDING on a transient failure and send again on the next pass")
  func transientFailures() async throws {
    // Given - the first answer asks to come back later, the second has no answer at all
    try await uploaded("a", 0, Self.firstBlob, "a.nyxb")
    try await fetched(0)
    grants.answerDelete(.failed(.refused(code: .unavailable, retryAfterSeconds: 30)))
    grants.answerDelete(.failed(.unanswered(connectionLost: false)))
    let deletes = deletes()

    // When - the first two passes
    deletes.wake()
    try await passes(deletes, 1)
    #expect(try await marker("a") == PeerDeleteState.pending.rawValue)
    connection.yield(Self.thread)
    try await passes(deletes, 2)

    // Then - still owed
    #expect(try await marker("a") == PeerDeleteState.pending.rawValue)

    // When - the next connection, which answers
    connection.yield(Self.thread)
    try await passes(deletes, 3)

    // Then
    #expect(grants.deleted == [Self.firstBlob, Self.firstBlob, Self.firstBlob])
    #expect(try await marker("a") == PeerDeleteState.done.rawValue)
  }

  @Test("should pass over the rest of a thread's items at a connection that is gone")
  func connectionGone() async throws {
    // Given - two owed, and no connection for the first
    try await uploaded("a", 0, Self.firstBlob, "a.nyxb")
    try await uploaded("b", 1, Self.secondBlob, "b.nyxb")
    try await fetched(0)
    try await fetched(1)
    grants.answerDelete(.failed(.notSent(.notConnected)))
    let deletes = deletes()

    // When
    deletes.wake()
    try await passes(deletes, 1)

    // Then - the second was not asked on that connection
    #expect(grants.deleted == [Self.firstBlob])
    #expect(try await marker("a") == PeerDeleteState.pending.rawValue)
    #expect(try await marker("b") == PeerDeleteState.pending.rawValue)

    // When - the next connection
    connection.yield(Self.thread)
    try await passes(deletes, 2)

    // Then
    #expect(grants.deleted == [Self.firstBlob, Self.firstBlob, Self.secondBlob])
    #expect(try await marker("a") == PeerDeleteState.done.rawValue)
    #expect(try await marker("b") == PeerDeleteState.done.rawValue)
  }

  @Test("should go on with the other accounts when one has no connection, and ask it again later")
  func otherAccountsGoOn() async throws {
    // Given - the oldest item's account has no link, a newer item of a second account has one,
    // and so has a newer item of the first
    try await ConversationStore(database: database).insertConversation(
      ConversationRecord(
        id: Self.otherWhistleID, displayName: nil, participants: "[]", timestamp: 0,
        type: ConversationType.whistle.rawValue))
    try await MessageStore(database: database).insertMessage(
      MessageRecord(
        id: Self.otherMessageID, wireId: Self.otherMessageID, conversationId: Self.otherWhistleID,
        senderId: "did:peer:2.Ez6LSour", content: "", timestamp: 2_000,
        status: MessageStatus.delivered.rawValue, type: MessageType.file.rawValue))
    try await uploaded("a", 0, Self.firstBlob, "a.nyxb")
    try await uploaded("b", 1, Self.secondBlob, "b.nyxb")
    try await uploaded(
      "c", 0, Self.thirdBlob, "c.nyxb", messageId: Self.otherMessageID,
      conversationId: Self.otherWhistleID)
    try await fetched(0)
    try await fetched(1)
    try await fetched(0, messageId: Self.otherMessageID)
    grants.answerDelete(.failed(.notSent(.notConnected)))
    let deletes = deletes()

    // When
    deletes.wake()
    try await passes(deletes, 1)

    // Then - the first account was asked once and its second item waits behind that answer; the
    // other account's delete went
    #expect(grants.deleted == [Self.firstBlob])
    #expect(otherGrants.deleted == [Self.thirdBlob])
    #expect(try await marker("a") == PeerDeleteState.pending.rawValue)
    #expect(try await marker("b") == PeerDeleteState.pending.rawValue)
    #expect(try await marker("c") == PeerDeleteState.done.rawValue)

    // When - the first account's link comes up
    connection.yield(Self.thread)
    try await passes(deletes, 2)

    // Then
    #expect(grants.deleted == [Self.firstBlob, Self.firstBlob, Self.secondBlob])
    #expect(try await marker("a") == PeerDeleteState.done.rawValue)
    #expect(try await marker("b") == PeerDeleteState.done.rawValue)
  }

  @Test("should settle an item of a whistle whose request the device refused, asking nothing more")
  func refusedOnTheDevice() async throws {
    // Given - the whistle is closed: its lane refuses every request itself
    try await uploaded("a", 0, Self.firstBlob, "a.nyxb")
    try await fetched(0)
    grants.answerDelete(.failed(.invalidRequest))
    let deletes = deletes()

    // When
    deletes.wake()
    try await passes(deletes, 1)

    // Then - done for good, and not asked again
    #expect(try await marker("a") == PeerDeleteState.done.rawValue)
    connection.yield(Self.thread)
    try await passes(deletes, 2)
    #expect(grants.deleted == [Self.firstBlob])
  }

  @Test("should settle an item whose thread has no lane any more, asking no grant")
  func noLane() async throws {
    // Given - a thread that is gone, or whose account cannot be named
    lanes.set(nil, for: Self.threadID)
    try await uploaded("a", 0, Self.firstBlob, "a.nyxb")
    try await fetched(0)
    let deletes = deletes()

    // When
    deletes.wake()
    try await passes(deletes, 1)

    // Then
    #expect(try await marker("a") == PeerDeleteState.done.rawValue)
    #expect(grants.deleted.isEmpty)
  }

  // MARK: - One account at a time

  /// A second whistle thread with one fetched item, beside one of the first.
  private func twoAccounts() async throws {
    try await ConversationStore(database: database).insertConversation(
      ConversationRecord(
        id: Self.otherWhistleID, displayName: nil, participants: "[]", timestamp: 0,
        type: ConversationType.whistle.rawValue))
    try await MessageStore(database: database).insertMessage(
      MessageRecord(
        id: Self.otherMessageID, wireId: Self.otherMessageID, conversationId: Self.otherWhistleID,
        senderId: "did:peer:2.Ez6LSour", content: "", timestamp: 2_000,
        status: MessageStatus.delivered.rawValue, type: MessageType.file.rawValue))
    try await uploaded("a", 0, Self.firstBlob, "a.nyxb")
    try await uploaded(
      "c", 0, Self.thirdBlob, "c.nyxb", messageId: Self.otherMessageID,
      conversationId: Self.otherWhistleID)
    try await fetched(0)
    try await fetched(0, messageId: Self.otherMessageID)
  }

  @Test(
    "should reach the held accounts one at a time, a gap before each, the first too",
    arguments: [false, true])
  func heldAccountsTakeTurns(mailbox: Bool) async throws {
    // Given - two whistle accounts, or two mailboxes at Maximum
    maximum.withLock { $0 = mailbox }
    try await twoAccounts()
    let deletes = deletes(mailbox: mailbox)

    // When
    deletes.wake()

    // Then - nothing is dialled before the first gap
    try #require(await gaps.waitForSleepers(1))
    #expect(dialled.withLock { $0 }.isEmpty)
    #expect(grants.deleted.isEmpty)

    // When
    gaps.advance(by: .seconds(30))

    // Then - one account, and the other after a gap of its own
    try #require(await gaps.waitForSleepers(1))
    #expect(dialled.withLock { $0 } == [Self.thread])
    #expect(grants.deleted == [Self.firstBlob])
    #expect(otherGrants.deleted.isEmpty)
    gaps.advance(by: .seconds(30))
    try await passes(deletes, 1)
    #expect(otherGrants.deleted == [Self.thirdBlob])
  }

  @Test("should give up the dial of a turn whose link did not come up, and ask nothing on it")
  func deadLinkIsGivenUp() async throws {
    // Given
    up.withLock { $0 = false }
    try await uploaded("a", 0, Self.firstBlob, "a.nyxb")
    try await fetched(0)
    let deletes = deletes(mailbox: false)

    // When
    deletes.wake()
    try #require(await gaps.waitForSleepers(1))
    gaps.advance(by: .seconds(30))
    try await passes(deletes, 1)

    // Then
    #expect(dropped.withLock { $0 } == [Self.thread])
    #expect(grants.deleted.isEmpty)
  }

  @Test("should ask the deletes of the account whose link authenticated, and of no other")
  func authenticationAsksItsAccountAlone() async throws {
    // Given - two accounts whose links are down
    up.withLock { $0 = false }
    try await twoAccounts()
    let deletes = deletes(mailbox: false)
    deletes.wake()
    try #require(
      await waitUntil {
        self.gaps.advance(by: .seconds(30))
        return deletes.passCount >= 1
      })
    #expect(grants.deleted.isEmpty)
    #expect(otherGrants.deleted.isEmpty)

    // When
    connection.yield(Self.otherThread)
    try await passes(deletes, 2)

    // Then
    #expect(otherGrants.deleted == [Self.thirdBlob])
    #expect(grants.deleted.isEmpty)
  }

  @Test("should ask at once, in no turn, on a link that is up already")
  func upLinkIsAskedAtOnce() async throws {
    // Given - two whistle accounts, one with its link up
    try await twoAccounts()
    alreadyUp.withLock { $0 = [Self.thread] }
    let deletes = deletes(mailbox: false)

    // When
    deletes.wake()

    // Then - that one needs no gap and no dial, the other takes its turn
    try #require(await waitUntil { self.grants.deleted == [Self.firstBlob] })
    try #require(await gaps.waitForSleepers(1))
    #expect(dialled.withLock { $0 }.isEmpty)
    #expect(otherGrants.deleted.isEmpty)
    gaps.advance(by: .seconds(30))
    try await passes(deletes, 1)
    #expect(dialled.withLock { $0 } == [Self.otherThread])
  }

  @Test("should ask one account while another's answer is still out, on each way in")
  func noAskFollowsAnotherAnswer() async throws {
    // Given - both links up, and an answer on the first that does not come
    try await twoAccounts()
    alreadyUp.withLock { $0 = [Self.thread, Self.otherThread] }
    let gate = TestGate()
    grants.onDelete { _ in try await gate.wait() }

    // When - a pass over every account
    let deletes = deletes()
    deletes.wake()

    // Then
    #expect(await waitUntil { self.otherGrants.deleted == [Self.thirdBlob] })
    gate.open()
  }

  @Test("should ask one account's authentication while another's answer is still out")
  func authenticationsDoNotQueue() async throws {
    // Given - woken with nothing marked, then both marked
    let deletes = deletes()
    deletes.wake()
    try await passes(deletes, 1)
    try await twoAccounts()
    let gate = TestGate()
    grants.onDelete { _ in try await gate.wait() }

    // When
    connection.yield(Self.thread)
    #expect(await waitUntil { !self.grants.deleted.isEmpty })
    connection.yield(Self.otherThread)

    // Then
    #expect(await waitUntil { self.otherGrants.deleted == [Self.thirdBlob] })
    gate.open()
  }

  @Test("should ask a link that is up before it waits for another account's turn")
  func upLinksGoBeforeTurns() async throws {
    // Given - the first account takes a turn, the second is up
    try await twoAccounts()
    alreadyUp.withLock { $0 = [Self.otherThread] }
    maximum.withLock { $0 = true }

    // When - no gap has passed
    let deletes = deletes()
    deletes.wake()

    // Then
    #expect(await waitUntil { self.otherGrants.deleted == [Self.thirdBlob] })
    #expect(grants.deleted.isEmpty)
  }

  @Test("should ask nothing more once the app has left, also on a link that was up")
  func leavingDropsTheAsks() async throws {
    // Given - two items of one chat, and the answer of the first still out
    try await uploaded("a", 0, Self.firstBlob, "a.nyxb")
    try await uploaded("b", 1, Self.secondBlob, "b.nyxb")
    try await fetched(0)
    try await fetched(1)
    alreadyUp.withLock { $0 = [Self.thread] }
    let visibility = DeletesVisibility()
    let gate = TestGate()
    grants.onDelete { _ in try await gate.wait() }
    let deletes = deletes(visibility: visibility)
    deletes.wake()
    #expect(await waitUntil { !self.grants.deleted.isEmpty })

    // When - away and back before the answer comes
    visibility.background()
    try await Task.sleep(for: .milliseconds(100))
    visibility.foreground()
    gate.open()
    try await Task.sleep(for: .milliseconds(100))

    // Then - the pass is given up, and both items are still owed
    #expect(grants.deleted == [Self.firstBlob])
    #expect(try await marker("b") == PeerDeleteState.pending.rawValue)
  }

  @Test("should drop a turn that waits when the app leaves, and dial nothing until it is back")
  func leavingDropsTheTurn() async throws {
    // Given - a turn that waits out its gap
    try await uploaded("a", 0, Self.firstBlob, "a.nyxb")
    try await fetched(0)
    let visibility = DeletesVisibility()
    let deletes = deletes(mailbox: false, visibility: visibility)
    deletes.wake()
    try #require(await gaps.waitForSleepers(1))

    // When
    visibility.background()
    try await passes(deletes, 1)
    gaps.advance(by: .seconds(120))

    // Then
    #expect(dialled.withLock { $0 }.isEmpty)
    #expect(grants.deleted.isEmpty)

    // When - the return, where the account's link comes up for a reason of its own
    visibility.foreground()
    connection.yield(Self.thread)

    // Then - it is asked there, and nothing was dialled for it
    try #require(await waitUntil { self.grants.deleted == [Self.firstBlob] })
    #expect(dialled.withLock { $0 }.isEmpty)
  }

  @Test("should ask the account a fetch was reported to, and no other")
  func reportAsksOneAccount() async throws {
    // Given - two whistle accounts that owe a delete
    try await twoAccounts()
    let deletes = deletes(mailbox: false)

    // When
    deletes.fetched(messageId: Self.messageID)
    try #require(await gaps.waitForSleepers(1))
    gaps.advance(by: .seconds(30))
    try await passes(deletes, 1)

    // Then
    #expect(dialled.withLock { $0 } == [Self.thread])
    #expect(grants.deleted == [Self.firstBlob])
    #expect(otherGrants.deleted.isEmpty)
  }

  // MARK: - Restarts and the session

  @Test("should send what a process that died left owed, once the next one is woken")
  func leftOwed() async throws {
    // Given - marked in a process that died before its delete went out
    try await uploaded("a", 0, Self.firstBlob, "a.nyxb")
    try await fetched(0)

    // When - a new process, at its PIN
    let deletes = deletes()
    deletes.wake()
    try await passes(deletes, 1)

    // Then
    #expect(grants.deleted == [Self.firstBlob])
    #expect(try await marker("a") == PeerDeleteState.done.rawValue)
  }

  @Test("should send nothing and read nothing without a usable session")
  func unusableSession() async throws {
    // Given
    try await uploaded("a", 0, Self.firstBlob, "a.nyxb")
    try await fetched(0)
    session.usable = false
    let deletes = deletes()

    // When
    deletes.wake()
    connection.yield(Self.thread)
    try await passes(deletes, 1)

    // Then
    #expect(grants.deleted.isEmpty)
    #expect(storeReads.withLock { $0 } == 0)
    #expect(try await marker("a") == PeerDeleteState.pending.rawValue)

    // When - the PIN
    session.usable = true
    let before = deletes.passCount
    deletes.wake()
    try await passes(deletes, before + 1)
    try #require(await waitUntil { !self.grants.deleted.isEmpty })

    // Then
    #expect(grants.deleted == [Self.firstBlob])
  }

  @Test("should run on a connection once it was woken, with nothing marked meanwhile")
  func runsOnConnection() async throws {
    // Given - woken with nothing owed
    let deletes = deletes()
    deletes.wake()
    try await passes(deletes, 1)
    try await uploaded("a", 0, Self.firstBlob, "a.nyxb")
    try await fetched(0)

    // When - the next connection
    connection.yield(Self.thread)
    try await passes(deletes, 2)

    // Then
    #expect(grants.deleted == [Self.firstBlob])
  }

  // MARK: - iOS

  @Test("should settle an item with no blob without asking")
  func noBlob() async throws {
    try await store.insertAttachments([
      AttachmentRecord(
        id: "none", messageId: Self.messageID, conversationId: "conversation-1",
        messageTimestamp: 1_000, itemIndex: 0, kind: "FILE",
        mediaType: "application/pdf", size: 0, paddedSize: 0,
        transferState: TransferState.uploaded.rawValue, peerDeleteState: "PENDING")
    ])
    let deletes = deletes()

    deletes.wake()
    try await passes(deletes, 1)

    #expect(grants.deleted.isEmpty)
    #expect(try await marker("none") == PeerDeleteState.done.rawValue)
  }

  @Test("should log a storage failure as such, and go on at the next wake")
  func storageFailure() async throws {
    let failing = WhistleBlobDeletes(
      session: session, store: { throw TestFailure("database at /secret/path unavailable") },
      lanes: { [lanes] in lanes }, connections: { AsyncStream { _ in } }, thread: { _ in nil },
      isUp: { _ in false }, awaitUp: { _ in false }, giveUp: { _ in }, maximum: { false },
      turns: ChatTurns(), log: sink.log(.attachments))

    failing.wake()
    try await passes(failing, 1)
    failing.wake()
    try await passes(failing, 2)

    #expect(
      sink.messages == [
        "Blob deletes not run: storage failed", "Blob deletes not run: storage failed",
      ])
  }
}

/// The app on screen until a test takes it away.
private final class DeletesVisibility: Sendable {
  let stops: AsyncStream<Void>
  private let stopSink: AsyncStream<Void>.Continuation
  private let visible = OSAllocatedUnfairLock(initialState: true)

  init() {
    (stops, stopSink) = AsyncStream.makeStream(of: Void.self)
  }

  func isVisible() -> Bool { visible.withLock { $0 } }

  func foreground() {
    visible.withLock { $0 = true }
  }

  func background() {
    visible.withLock { $0 = false }
    stopSink.yield()
  }
}
