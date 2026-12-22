import NyxFoundation
import NyxProtocol
import NyxTestSupport
import Testing
import os

@testable import NyxDomain
@testable import NyxNetwork

/// Replays the live whistle race end to end through the real inbound path: `WebSocketManager`,
/// `WebSocketRepositoryImpl`, `WebSocketInitializer`, `IncomingWhistleMessageHandler` and
/// `IncomingDeliveredReceiptHandler` (`InboundPipelineFixture`): nyx-android's
/// `WhistleAcceptReceiptOrderingTest`.
///
/// The gateway sends `navia-whistle/2.0/accept` from the opener DID, naming the thread DID, and
/// then, from that thread DID, the `delivered` receipt for the first message
/// (`docs/protocols/whistles.md`, "Messages, receipts and the ratchet"). The receipt resolves its
/// conversation only once the accept has rebound the organisation participant to the thread DID. In
/// an E2E run the receipt was looked up about 26 ms before that rebind, matched
/// nothing and was dropped, so the open text stayed on a single tick. With frames applied in
/// arrival order the receipt always sees the rebound participant.
///
/// An E2E run showed the reverse order too: the mediator re-delivered through a stale
/// half-open socket of the same user, and the receipt arrived minutes before the accept. The
/// receipt handler then holds the ids in `DeferredReceipts`, and the whistle handler replays them
/// once the accept has rebound the participant. Both handlers share one holder here, as they share
/// the singleton in the app.
///
/// The whistle repository is a fake whose accept waits on a `TestClock` before rebinding, and the
/// message repository a fake backed by the same in-memory state, applying the production rule
/// that a `PENDING` whistle resolves to no conversation. While the accept waits, the tests also
/// check that the receipt behind it has not run.
@Suite(.timeLimit(.minutes(1)))
struct WhistleAcceptReceiptOrderingTests {
  static let typeWhistleAccept = DIDCommType.whistleAccept.rawValue
  static let typeDelivered = DIDCommType.delivered.rawValue

  static let whistleDID = "did:peer:2.EzSourceWhistleDid"
  static let openerDID = "did:peer:2.EzOrganisationOpenerDid"
  static let threadDID = "did:peer:2.EzOrganisationThreadDid"

  static let conversationID = "conversation-whistle"
  static let openTextID = "open-text-1"

  static let acceptPayload = "accept-jwe"
  static let deliveredPayload = "delivered-jwe"
  static let acceptFrame = InboundPipelineFixture.delivery("delivery-accept", acceptPayload)
  static let deliveredFrame = InboundPipelineFixture.delivery("delivery-receipt", deliveredPayload)

  /// The gap logcat showed between the receipt lookup and the rebind.
  static let observedRebindDelay: Duration = .milliseconds(26)

  /// The conversation and the open text, as the repositories hold them.
  private struct Store: Sendable {
    var conversation = WhistleAcceptReceiptOrderingTests.pendingWhistle()
    var messages = [
      WhistleAcceptReceiptOrderingTests.openTextID: Message(
        id: WhistleAcceptReceiptOrderingTests.openTextID,
        conversationId: WhistleAcceptReceiptOrderingTests.conversationID,
        senderId: WhistleAcceptReceiptOrderingTests.whistleDID,
        content: "Hello, I have a tip",
        timestamp: 0,
        status: .sent,
        type: .text)
    ]
  }

  private let store = OSAllocatedUnfairLock(initialState: Store())
  private let acceptClock = TestClock()

  @Test("accept followed immediately by delivered moves the open text SENT to DELIVERED")
  func acceptThenDeliveredMovesTheOpenText() async throws {
    // Given
    let pipeline = try await wire(acceptDelay: Self.observedRebindDelay)

    // When - the gateway's two frames arrive back to back
    pipeline.manager.onInboundFrame(Self.acceptFrame)
    pipeline.manager.onInboundFrame(Self.deliveredFrame)
    try await landTheAccept(after: Self.observedRebindDelay, in: pipeline)

    // Then
    #expect(conversationStatus == .active)
    #expect(openTextStatus == .delivered)
  }

  @Test("a slow accept still lands before the receipt that follows it")
  func slowAcceptLandsBeforeTheReceipt() async throws {
    // Given - a device far slower than the one in the E2E run
    let pipeline = try await wire(acceptDelay: .seconds(5))

    // When
    pipeline.manager.onInboundFrame(Self.acceptFrame)
    pipeline.manager.onInboundFrame(Self.deliveredFrame)
    try await landTheAccept(after: .seconds(5), in: pipeline)

    // Then
    #expect(openTextStatus == .delivered)
  }

  @Test(
    """
    a delivered receipt that arrives before the accept moves the open text SENT to DELIVERED once \
    the accept lands
    """)
  func receiptBeforeTheAcceptAppliesOnceTheAcceptLands() async throws {
    // Given - redelivery through a stale socket hands the receipt over first
    let pipeline = try await wire(acceptDelay: Self.observedRebindDelay)

    // When - the receipt is applied while the whistle is still PENDING
    try await pipeline.receive(Self.deliveredFrame)

    // Then - it moves nothing yet and waits in memory
    #expect(openTextStatus == .sent)
    #expect(pipeline.fakes.deferredReceipts.size == 1)

    // When - the accept lands afterwards
    pipeline.manager.onInboundFrame(Self.acceptFrame)
    try await landTheAccept(after: Self.observedRebindDelay, in: pipeline)

    // Then - the rebind resolves the thread DID and the held receipt applies
    #expect(conversationStatus == .active)
    #expect(openTextStatus == .delivered)
    #expect(pipeline.fakes.deferredReceipts.size == 0)
  }

  @Test("a delivered receipt with no accept leaves the open text SENT")
  func receiptWithNoAcceptLeavesTheOpenTextSent() async throws {
    // Given - the whistle is still PENDING, so the thread DID belongs to no conversation
    let pipeline = try await wire(acceptDelay: Self.observedRebindDelay)

    // When
    try await pipeline.receive(Self.deliveredFrame)

    // Then - the authorisation rule is unchanged: the receipt moves nothing and only waits in
    // memory for an accept that binds its DID
    #expect(conversationStatus == .pending)
    #expect(openTextStatus == .sent)
    #expect(pipeline.fakes.deferredReceipts.size == 1)
  }

  // MARK: - Fixtures

  private var conversationStatus: ConversationStatus { store.withLock { $0.conversation.status } }

  private var openTextStatus: MessageStatus? {
    store.withLock { $0.messages[Self.openTextID]?.status }
  }

  /// Waits for the accept to park on its rebind delay, checks that the open text has not moved
  /// meanwhile, then lets the accept land and waits until the pipeline is idle: Android's
  /// `advanceUntilIdle()` over the accept's `delay`.
  private func landTheAccept(
    after delay: Duration, in pipeline: InboundPipelineFixture,
    sourceLocation: SourceLocation = #_sourceLocation
  ) async throws {
    try #require(
      await acceptClock.waitForSleepers(1), "the accept never waited",
      sourceLocation: sourceLocation)
    #expect(openTextStatus == .sent, "the receipt ran ahead of the accept")
    acceptClock.advance(by: delay)
    try await pipeline.waitForIdle(sourceLocation: sourceLocation)
  }

  /// Wires the real inbound path over the in-memory state and starts the session.
  private func wire(acceptDelay: Duration) async throws -> InboundPipelineFixture {
    let pipeline = try InboundPipelineFixture()
    let store = store
    let acceptClock = acceptClock

    // Both frames arrive authenticated, as the gateway's authcrypt frames do under Navia 1.4.0.
    // IncomingDeliveredReceiptHandler applies a receipt only from a proven sender, so the flag
    // keeps these tests about frame order alone.
    pipeline.navia.stubUnpack(
      Self.acceptPayload,
      to: InboundPipelineFixture.message(
        "accept-1", type: Self.typeWhistleAccept,
        body:
          #"{"org_id":"org_demo_desk","nonce":"nonce-1","thread_id":"wh_1","thread_did":"\#(Self.threadDID)"}"#,
        from: Self.openerDID, to: Self.whistleDID))
    pipeline.navia.stubUnpack(
      Self.deliveredPayload,
      to: InboundPipelineFixture.message(
        "delivered-1", type: Self.typeDelivered, body: #"{"ids":["\#(Self.openTextID)"]}"#,
        from: Self.threadDID, to: Self.whistleDID))

    // Rebinds the organisation participant after the delay, as the real repository does.
    pipeline.fakes.whistles.stub {
      $0.handleWhistleAccept = { messageJson in
        try await acceptClock.sleep(for: acceptDelay)
        let body = try JSONObject(parsing: messageJson).optJSONObject("body")
        let threadDID = body?.optString("thread_did") ?? ""
        return store.withLock { store in
          for index in store.conversation.participants.indices
          where !store.conversation.participants[index].isCurrentUser {
            store.conversation.participants[index].userId = threadDID
          }
          store.conversation.status = .active
          return .applied(
            isMuted: store.conversation.isMuted, isHidden: store.conversation.isHidden)
        }
      }
    }

    // Production rule: a PENDING whistle resolves to nothing, and only a participant's DID
    // resolves the conversation.
    pipeline.fakes.messages.stub {
      $0.findConversationByParticipantDid = { did in
        store.withLock { store in
          let current = store.conversation
          guard current.status != .pending,
            current.participants.contains(where: { !$0.isCurrentUser && $0.userId == did })
          else { return nil }
          return current
        }
      }
      $0.findMessage = { senderDid, wireId in
        store.withLock { $0.messages[wireId].flatMap { $0.wireSenderId == senderDid ? $0 : nil } }
      }
      $0.markDelivered = { id in
        store.withLock { store in
          store.messages[id]?.status = .delivered
          return true
        }
      }
    }

    try await pipeline.start()
    return pipeline
  }

  private static func pendingWhistle() -> Conversation {
    Conversation(
      id: conversationID,
      name: "Nyx Demo Desk",
      participants: [
        Participant(
          userId: whistleDID, displayName: "Me", avatarUrl: nil, role: .member, joinedAt: 0,
          isCurrentUser: true),
        Participant(
          userId: openerDID, displayName: "Nyx Demo Desk", avatarUrl: nil, role: .owner,
          joinedAt: 0, isCurrentUser: false),
      ],
      lastMessage: nil,
      unreadCount: 0,
      isPinned: false,
      createdAt: 0,
      updatedAt: 0,
      type: .whistle,
      status: .pending,
      avatarUrl: nil,
      orgId: "org_demo_desk")
  }
}
