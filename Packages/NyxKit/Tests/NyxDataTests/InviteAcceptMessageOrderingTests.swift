import Foundation
import NyxFoundation
import NyxPersistence
import NyxProtocol
import NyxTestSupport
import Testing
import os

@testable import NyxData
@testable import NyxDomain
@testable import NyxNetwork

/// The same QR code scanned twice, replayed through the real inbound path (`WebSocketManager`,
/// `WebSocketRepositoryImpl`, `IncomingInvitationHandler` with the real
/// `ProcessInviteAcceptUseCase`, and `IncomingChatMessageHandler`) against a real database behind
/// the real `MessageRepositoryImpl` and `ContactRepositoryImpl`: the port of nyx-android's
/// `InviteAcceptMessageOrderingTest`.
///
/// Each scan leaves a PENDING DIRECT row for the same peer, each with its own pairwise DID of ours,
/// and the inviter accepts one INVITE only. The accept is bound to its row by `to`, activates it,
/// and folds the other rows into it. A chat message is filed by its `from` alone, so which row it
/// lands in depends on whether the accept was applied first:
///
///  - accept, then message (the order the inviter sends them): the handler applies the accept
///    before the pipeline dispatches the next frame, so the message finds the leftover row gone
///    and lands straight in the row that went live, and its `delivered` receipt goes out from the
///    DID the inviter paired with.
///  - message, then accept (redelivery through a stale socket can hand them over in that order):
///    the message lands in a PENDING row, and the accept's fold moves it into the row that went
///    live, with its unread count. Its receipt already went out from the row it first landed in,
///    which is the known limitation documented on `ProcessInviteAcceptUseCase`.
///
/// Android registers the handlers through `WebSocketInitializer`, which is not ported yet; the
/// wiring below registers the two these cases need on the repository, under the initializer's ids
/// and in its order. Android's `advanceUntilIdle()` is a wait until the pipeline holds no frame.
@Suite(.timeLimit(.minutes(1)))
struct InviteAcceptMessageOrderingTests {
  private static let typeInviteAccept = "https://didcomm.org/navia/1.0/invite-accept"
  private static let typeChatMessage = "https://example.org/protocols/basic/1.0/message"

  /// The inviter's DID from the QR code: the `from` of its accept and of its messages.
  private static let peerDid = "did:peer:2.Ez6LSpeerFromTheQrCode0000000000000000000000000000"
  private static let firstScanDid = "did:peer:2.Ez6LSfirstScanPairwiseDid000000000000000000000000"
  private static let secondScanDid =
    "did:peer:2.Ez6LSsecondScanPairwiseDid00000000000000000000000"

  private static let firstScanId = "conversation-first-scan"
  private static let secondScanId = "conversation-second-scan"

  private static let messageId = "5b0f1d0e-8f7c-4a52-9d5e-1c2b3a4d5e6f"
  private static let messagePayload = "message-jwe"
  private static let messageFrame =
    #"{"delivery_id":"delivery-message","json":"\#(messagePayload)"}"#

  /// The real message repository over its own database; its socket takes the receipts and its
  /// Navia records their packs.
  private let messages: MessageHarness
  private let navia = PayloadNavia()
  private let sink = RecordingLogSink()
  /// The real queue the handler puts receipts in, on a clock nobody advances: a receipt leaves when
  /// a test reads `receiptSenders()`, which flushes it.
  private let receipts: DeliveredReceiptBatcher

  init() throws {
    let harness = try MessageHarness()
    messages = harness
    receipts = DeliveredReceiptBatcher(
      messages: { harness.repository }, visibility: FakeAppVisibility(), ridesAlong: { _ in false },
      clock: TestClock())
    navia.register(
      Self.messagePayload,
      UnpackedMessage(
        id: Self.messageId, msgType: Self.typeChatMessage, body: "zdravo", from: Self.peerDid,
        to: [Self.secondScanDid], createdTime: 1_750_000_000, expiresTime: 1_750_086_400))
  }

  // MARK: - Tests

  @Test("a message right behind the accept lands in the row that went live")
  func messageRightBehindTheAcceptLandsInTheLiveRow() async throws {
    // Given the QR code scanned twice, and the inviter accepted the INVITE of the second scan
    let manager = try wire()
    try await givenPendingRow(Self.firstScanId, selfDid: Self.firstScanDid)
    try await givenPendingRow(Self.secondScanId, selfDid: Self.secondScanDid)

    // When the inviter's accept and its first message arrive back to back
    manager.onInboundFrame(acceptFrame(to: Self.secondScanDid))
    manager.onInboundFrame(Self.messageFrame)
    try await waitForIdle(manager)

    // Then
    try await assertMessageInLiveRow()
    // and the receipt comes from the DID the inviter paired with, so it can apply it
    #expect(try await receiptSenders() == [Self.secondScanDid])
  }

  @Test("a slow accept still lands before the message that follows it")
  func slowAcceptStillLandsBeforeTheMessage() async throws {
    // Given an accept whose compare-and-set holds until the message behind it is decoded: a device
    // far slower than any in the field, so no scheduling detail decides the order
    let acceptHeld = TestGate()
    let manager = try wire(holdingAcceptAt: acceptHeld)
    try await givenPendingRow(Self.firstScanId, selfDid: Self.firstScanDid)
    try await givenPendingRow(Self.secondScanId, selfDid: Self.secondScanDid)

    // When
    manager.onInboundFrame(acceptFrame(to: Self.secondScanDid))
    manager.onInboundFrame(Self.messageFrame)
    let navia = navia
    #expect(await waitUntil { navia.unpacked.contains(Self.messagePayload) })
    #expect(
      try await messages.db.messages.findBySenderAndWireId(
        senderDid: Self.peerDid, wireId: Self.messageId) == nil)
    acceptHeld.open()
    try await waitForIdle(manager)

    // Then the message was never filed in the leftover row: its receipt would have left from the
    // first scan's DID, which the inviter never paired with
    try await assertMessageInLiveRow()
    #expect(try await receiptSenders() == [Self.secondScanDid])
  }

  @Test("a message that arrives before its accept is moved into the row that went live")
  func messageBeforeItsAcceptIsMovedIntoTheLiveRow() async throws {
    // Given
    let manager = try wire()
    try await givenPendingRow(Self.firstScanId, selfDid: Self.firstScanDid)
    try await givenPendingRow(Self.secondScanId, selfDid: Self.secondScanDid)

    // When the message is handed over first
    manager.onInboundFrame(Self.messageFrame)
    try await waitForIdle(manager)

    // Then it is filed by its `from` alone, in the first PENDING row the lookup lists
    #expect(
      try await messages.db.messages.findBySenderAndWireId(
        senderDid: Self.peerDid, wireId: Self.messageId)?.conversationId
        == Self.firstScanId)
    // and its receipt leaves from that row's DID: the known limitation, not recovered below
    #expect(try await receiptSenders() == [Self.firstScanDid])

    // When the accept for the second scan lands afterwards
    manager.onInboundFrame(acceptFrame(to: Self.secondScanDid))
    try await waitForIdle(manager)

    // Then the message moved with its unread count, and the leftover row is gone
    try await assertMessageInLiveRow()
    #expect(try await receiptSenders() == [Self.firstScanDid])
  }

  @Test("two PENDING rows with the same DID of ours end as one ACTIVE row")
  func twoPendingRowsWithOneDidEndAsOneActiveRow() async throws {
    // Given a retried invite: the INVITE failed to send, the rollback delete failed too, and the
    // retry wrote a second row with the same pairwise DID
    let manager = try wire()
    try await givenPendingRow(Self.firstScanId, selfDid: Self.firstScanDid)
    try await givenPendingRow(Self.secondScanId, selfDid: Self.firstScanDid)

    // When the accept for that DID arrives
    manager.onInboundFrame(acceptFrame(to: Self.firstScanDid))
    try await waitForIdle(manager)

    // Then one row went ACTIVE and the other was folded into it
    let rows = try await messages.db.conversations.getConversationsByType(
      ConversationType.direct.rawValue)
    #expect(rows.count == 1)
    let live = try #require(rows.first)
    #expect(
      [Self.firstScanId, Self.secondScanId].contains(live.id),
      "Expected one of the two rows, got \(live.id)")
    #expect(live.status == ConversationStatus.active.rawValue)
    // and the contact is filed under the row that survived
    #expect(try await messages.db.contacts.getContactById(live.id)?.did == Self.peerDid)
  }

  // MARK: - Assertions

  /// The message sits in the second scan's row, now ACTIVE and unread once; the first is gone.
  private func assertMessageInLiveRow(sourceLocation: SourceLocation = #_sourceLocation)
    async throws
  {
    let db = messages.db
    #expect(
      try await db.messages.findBySenderAndWireId(
        senderDid: Self.peerDid, wireId: Self.messageId)?.conversationId == Self.secondScanId,
      sourceLocation: sourceLocation)
    let live = try await db.conversations.getConversationById(Self.secondScanId)
    #expect(live?.status == ConversationStatus.active.rawValue, sourceLocation: sourceLocation)
    #expect(live?.unreadCount == 1, sourceLocation: sourceLocation)
    #expect(
      try await db.conversations.getConversationById(Self.firstScanId) == nil,
      sourceLocation: sourceLocation)
    #expect(
      try await db.contacts.getContactById(Self.secondScanId)?.did == Self.peerDid,
      sourceLocation: sourceLocation)
    #expect(
      try await db.contacts.getContactById(Self.firstScanId) == nil,
      sourceLocation: sourceLocation)
  }

  /// Our DID on every `delivered` receipt the repository packed, in order, once the queue has sent
  /// what it holds.
  private func receiptSenders() async throws -> [String] {
    try await receipts.flushNow()
    return messages.navia.packs.filter { $0.type.hasSuffix("/delivered") }.map(\.from)
  }

  private func waitForIdle(
    _ manager: WebSocketManager, sourceLocation: SourceLocation = #_sourceLocation
  ) async throws {
    try #require(
      await waitUntil { manager.inboundBacklog == 0 },
      "\(manager.inboundBacklog) item(s) still in the pipeline", sourceLocation: sourceLocation)
  }

  // MARK: - Wiring

  /// Wires the real inbound path over the database and returns the manager frames are fed into.
  /// With `holdingAcceptAt`, the accept's PENDING → ACTIVE compare-and-set waits for that gate.
  private func wire(holdingAcceptAt acceptHeld: TestGate? = nil) throws -> WebSocketManager {
    let db = messages.db
    let messageRepository = messages.repository
    let realVerification = ContactVerificationRepositoryImpl(
      conversationStore: db.conversations, contactStore: db.contacts,
      outboxStore: MessageControlOutboxStore(database: db.database),
      transaction: GRDBTransactionRunner(database: db.database),
      advertiser: FakeMediatorAdvertising(), navia: RecordingDidKeyRemover(),
      folding: RecordingChatFolding(), shownCodes: { [] },
      parkMerge: { _, _, _, _ in false }, sessionCount: { _, _ in 1 }, mended: { _, _, _ in },
      clock: messages.wallClock, log: sink.log(.contacts))
    let verification: any ContactVerificationRepository
    if let acceptHeld {
      // The real repository, with the compare-and-set held: Android's delayed DAO
      let held = FakeContactVerificationRepository()
      held.stub { stubs in
        stubs.activateScan = { conversationId, shown, pair in
          try await acceptHeld.wait()
          return try await realVerification.activateScan(
            conversationId: conversationId, shown: shown, pair: pair)
        }
      }
      verification = held
    } else {
      verification = realVerification
    }
    let acceptUseCase = ProcessInviteAcceptUseCase(
      messageRepository: messageRepository,
      contactRepository: ContactRepositoryImpl(
        contactStore: db.contacts, conversationStore: db.conversations),
      contactVerification: verification)

    let keyGate = KeyGate.opened(log: sink.log(.keys))
    let endpoint = try #require(
      MediatorEndpoint(
        webSocketURL: "wss://mediator.example.org/ws", mediatorDID: MessageHarness.mediatorDid))
    let webSocketManager = WebSocketManager(
      dialer: ClearnetMediatorDialer(connecting: NeverDialing(), url: endpoint.webSocketURL),
      routeStore: MediatorRouteStore.chosen(),
      powSolver: FakePowSolver(),
      endpoint: endpoint,
      packer: FakeFramePacker(), navia: navia, readSocketDID: { nil }, saveSocketDID: { _ in },
      mediatorDidRepository: FakeMediatorDidRepository(did: "did:peer:2.EzServerFacingDid"),
      inboxJournal: { InboxJournalRecorder(store: db.inboxJournal, maxAttempts: 5) },
      ackTracker: AckTracker(), controlCorrelator: ControlCorrelator(),
      lockDeadlineCheck: FakeLockDeadlineCheck(), keyGate: keyGate, isInForeground: { true },
      clock: TestClock(), wallClock: messages.wallClock, newID: WireLimits.newID,
      log: sink.log(.websocket), inboundLog: sink.log(.inbound))
    let invitationHandler = IncomingInvitationHandler(
      processIncomingInvitation: { _ in .error(message: "not an invite") },
      processInviteAccept: { try await acceptUseCase($0) },
      inviteRepository: FakeInviteRepository(), invitationPrompter: SilentInvitationPrompter(),
      incomingNotifier: RecordingIncomingNotifier(), flushControlOutbox: {},
      log: sink.log(.contacts))
    let chatMessageHandler = IncomingChatMessageHandler(
      messageRepository: messageRepository, groupRepository: messages.groups,
      incomingNotifier: RecordingIncomingNotifier(), receipts: receipts,
      pendingFrames: RecordingPendingGroupFrames())

    // As WebSocketInitializer registers them, in its order and under its ids
    let webSocketRepository = WebSocketRepositoryImpl(webSocketManager: webSocketManager)
    webSocketRepository.addMessageHandler(id: "invitation_handler") {
      try await invitationHandler.handleMessage($0)
    }
    webSocketRepository.addMessageHandler(id: "chat_message_handler") {
      try await chatMessageHandler.handleMessage($0)
    }
    return webSocketManager
  }

  /// An INVITE-ACCEPT from the peer addressed to `to`, registered for the pipeline to unpack.
  private func acceptFrame(to: String) -> String {
    let n = navia.registeredCount
    let payload = "accept-jwe-\(n)"
    navia.register(
      payload,
      UnpackedMessage(
        id: "accept-\(n)", msgType: Self.typeInviteAccept,
        body: #"{"nonce":"9f86d081884c7d659a2feaa0c55ad015","ime":"Bojana"}"#, from: Self.peerDid,
        to: [to], createdTime: 1_750_000_000, expiresTime: 1_750_086_400))
    return #"{"delivery_id":"delivery-accept-\#(n)","json":"\#(payload)"}"#
  }

  /// A PENDING DIRECT row for `peerDid`, as a scan of its QR code writes it.
  private func givenPendingRow(_ id: String, selfDid: String) async throws {
    let now = messages.wallClock.currentTimeMillis
    try await messages.db.insert(
      conversationRecord(
        id: id, status: .pending,
        participants: [
          participant(Self.peerDid, "Bojana sa posla", isCurrentUser: false, joinedAt: now),
          participant(selfDid, "Sara", isCurrentUser: true, joinedAt: now),
        ],
        timestamp: now))
  }
}

/// The pipeline's Navia: unpacks the payloads registered with it, by the payload string in the
/// frame, and records every payload it was asked to unpack.
private final class PayloadNavia: MediatorSocketNavia {
  private let state = OSAllocatedUnfairLock(
    initialState: (messages: [String: UnpackedMessage](), unpacked: [String]()))

  /// How many payloads are registered.
  var registeredCount: Int { state.withLock { $0.messages.count } }

  /// The payloads handed to `unpackIfOpen(_:)`, in order.
  var unpacked: [String] { state.withLock { $0.unpacked } }

  func register(_ payload: String, _ message: UnpackedMessage) {
    state.withLock { $0.messages[payload] = message }
  }

  func generateDid(uri: String, routingKeys: [String]) async throws -> String {
    throw TestFailure("generateDid is not stubbed")
  }

  func unpackIfOpen(_ packedMessage: String) async throws -> MediatorUnpack {
    let message = state.withLock { state in
      state.unpacked.append(packedMessage)
      return state.messages[packedMessage]
    }
    guard let message else { throw TestFailure("unexpected payload") }
    return .unpacked(message)
  }

  func whistleVerdictIfOpen(_ did: String) async throws -> WhistleDidVerdict { .notWhistle }

  func getIfOpen(category: String, key: String) async throws -> String {
    throw TestFailure("getIfOpen is not stubbed")
  }
}

/// A dialler these cases never use: the frames are fed to the manager directly.
private struct NeverDialing: WebSocketConnecting {
  func connect(to url: URL) -> any WebSocketTransport { SilentTransport() }
}

private final class SilentTransport: WebSocketTransport {
  let events = AsyncStream<WebSocketEvent> { _ in }
  func send(_ text: String) -> Bool { false }
  func close(code: Int, reason: String?) {}
  func cancel() {}
}

/// An invitation prompter that shows nothing.
private struct SilentInvitationPrompter: InvitationPrompter {
  func announceConnectionActive() {}
}
