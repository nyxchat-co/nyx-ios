import NyxDomain
import NyxFoundation
import NyxNavia
import NyxPersistence
import NyxProtocol
import NyxTestSupport
import Testing

@testable import NyxData

/// `delivered` receipt sending in `MessageRepositoryImpl` (`docs/protocols/whistles.md`, "Messages,
/// receipts and the ratchet"): ported from nyx-android's `MessageRepositoryImplReceiptTest`.
///
/// Two claims worth pinning. The first is that the receipt travels the same pairwise channel the
/// confirmed messages arrived on, which means picking the right DID of ours per conversation type,
/// and that is the only branch in the whole feature. The second is that it is best-effort: this
/// runs at the tail of the message-persistence path, so no failure below it may ever surface as an
/// error to the caller that just committed a row. It also runs inside the inbound dispatch stage,
/// so it packs on an open Navia only and never reopens one the app lock closed.
@Suite(.timeLimit(.minutes(1)))
struct MessageRepositoryImplReceiptTests {
  static let directId = "direct-conversation-1"
  static let groupId = "group-uuid-1"
  static let whistleId = "whistle-conversation-1"

  static let messageId = "message-uuid-1"
  static let otherMessageId = "message-uuid-2"

  static let ourPairwiseDid = "did:peer:2.Ez6LSourPairwise"
  static let peerDid = "did:peer:2.Ez6LSpeerPairwise"
  static let ourGroupDid = "did:peer:2.Ez6LSourGroup"
  static let bobGroupDid = "did:peer:2.Ez6LSbobGroup"
  static let whistleDid = "did:peer:2.Ez6LSwhistle"
  static let threadDid = "did:peer:2.Ez6LSthread"

  static let packed = "packed-delivered-receipt"

  let harness: MessageHarness

  init() throws {
    harness = try MessageHarness()
    harness.navia.answer { _ in Self.packed }
  }

  private var repository: MessageRepositoryImpl { harness.repository }

  // MARK: - Which DIDs the receipt travels between

  @Test("should send a direct receipt from our pairwise DID to the sender")
  func directReceiptFromOurPairwiseDid() async throws {
    // Given a 1:1 chat
    try await harness.db.insert(directConversation())

    // When
    try await repository.sendDeliveredReceipt(
      conversationId: Self.directId, senderDid: Self.peerDid, ids: [Self.messageId])

    // Then the receipt goes back down the same pairwise channel the message arrived on
    #expect(
      harness.navia.receiptPacks.map { [$0.from, $0.to] } == [[Self.ourPairwiseDid, Self.peerDid]])
    #expect(harness.sentMessages == [Self.packed])
  }

  @Test("should send a group receipt from our group DID to the member who sent the message")
  func groupReceiptFromOurGroupDid() async throws {
    // Given a group where every member is a participant, so `isCurrentUser` cannot pick our DID
    // out; the member table is what knows which group DID is ours
    try await harness.db.insert(groupConversation())
    harness.groups.stub { $0.getOurGroupDid = { _ in Self.ourGroupDid } }

    // When
    try await repository.sendDeliveredReceipt(
      conversationId: Self.groupId, senderDid: Self.bobGroupDid, ids: [Self.messageId])

    // Then only the sender is confirmed to, not the whole group: a receipt is a pairwise answer,
    // and the other members never sent us anything to confirm
    #expect(
      harness.navia.receiptPacks.map { [$0.from, $0.to] } == [[Self.ourGroupDid, Self.bobGroupDid]])
    #expect(harness.sentMessages == [Self.packed])
  }

  @Test("should send a whistle receipt from our whistle DID to the organisation thread DID")
  func whistleReceiptFromOurWhistleDid() async throws {
    // Given an accepted whistle: after the rebind the organisation participant is a per-thread DID
    // that behaves exactly like a pairwise one (`docs/protocols/whistles.md`, "Handshake messages")
    try await harness.db.insert(whistleConversation())
    harness.whistleWire.carry(Self.whistleDid, up: true)

    // When
    try await repository.sendDeliveredReceipt(
      conversationId: Self.whistleId, senderDid: Self.threadDid, ids: [Self.messageId])

    // Then nothing is ever addressed to the shared opener DID, and the receipt left on the
    // whistle's own link, never on the main socket
    #expect(
      harness.whistleReceiptSends.map { [$0.from, $0.to] } == [[Self.whistleDid, Self.threadDid]])
    #expect(harness.sentMessages.isEmpty)
    #expect(harness.navia.receiptPacks.isEmpty)
  }

  @Test("should drop a whistle receipt whose link is down, and say so in the log")
  func dropWhenTheWhistleLinkIsDown() async throws {
    try await harness.db.insert(whistleConversation())
    harness.whistleWire.carry(Self.whistleDid, up: false)

    try await repository.sendDeliveredReceipt(
      conversationId: Self.whistleId, senderDid: Self.threadDid, ids: [Self.messageId])

    #expect(harness.whistleWire.sent.isEmpty)
    #expect(harness.sentMessages.isEmpty)
    #expect(
      harness.logSink.messages.contains("The whistle link is down - dropping a delivered receipt"))
  }

  @Test("should drop the receipt when no DID of ours is on the conversation")
  func dropWhenNoDidOfOurs() async throws {
    // Given a row whose participants lost our side
    try await harness.db.insert(
      conversationRecord(
        id: Self.directId, name: "Chat",
        participants: [participant(Self.peerDid, "Bob", isCurrentUser: false)]))

    // When
    try await repository.sendDeliveredReceipt(
      conversationId: Self.directId, senderDid: Self.peerDid, ids: [Self.messageId])

    // Then
    #expect(harness.navia.packs.isEmpty)
    #expect(harness.sentMessages.isEmpty)
  }

  @Test("should drop the receipt when the group has no DID of ours")
  func dropWhenTheGroupHasNoDidOfOurs() async throws {
    // Given a group conversation we are somehow no longer a member of
    try await harness.db.insert(groupConversation())
    harness.groups.stub { $0.getOurGroupDid = { _ in nil } }

    // When
    try await repository.sendDeliveredReceipt(
      conversationId: Self.groupId, senderDid: Self.bobGroupDid, ids: [Self.messageId])

    // Then
    #expect(harness.navia.packs.isEmpty)
  }

  // MARK: - The envelope

  @Test("should build a delivered envelope carrying the ids in the body")
  func deliveredEnvelopeCarriesTheIds() async throws {
    // Given
    try await harness.db.insert(directConversation())

    // When
    try await repository.sendDeliveredReceipt(
      conversationId: Self.directId, senderDid: Self.peerDid,
      ids: [Self.messageId, Self.otherMessageId])

    // Then
    let json = try #require(harness.navia.receiptPacks.first).envelope

    #expect(json.optString("type") == "https://didcomm.org/navia/1.0/delivered")
    #expect(json.optString("from") == Self.ourPairwiseDid)
    #expect(json.optJSONArray("to")?.count == 1)
    #expect(json.optJSONArray("to")?.optString(0) == Self.peerDid)

    let ids = try #require(json.optJSONObject("body")?.optJSONArray("ids"))
    #expect(ids.count == 2)
    #expect(ids.optString(0) == Self.messageId)
    #expect(ids.optString(1) == Self.otherMessageId)
  }

  @Test("should mint a fresh id for the receipt rather than reusing a confirmed one")
  func mintAFreshId() async throws {
    // Given the receipt is its own DIDComm message; the ids it confirms live in the body
    try await harness.db.insert(directConversation())

    // When
    try await repository.sendDeliveredReceipt(
      conversationId: Self.directId, senderDid: Self.peerDid, ids: [Self.messageId])

    // Then
    let id = try #require(harness.navia.receiptPacks.first).id
    #expect(!AndroidText.isBlank(id))
    #expect(id != Self.messageId)
  }

  // MARK: - Best effort

  @Test("should not throw when packing the receipt fails")
  func noThrowWhenPackingFails() async throws {
    // Given
    try await harness.db.insert(directConversation())
    harness.navia.answer { _ in throw TestFailure("pack blew up") }

    // When the caller is the message-persistence path, which has already committed
    try await repository.sendDeliveredReceipt(
      conversationId: Self.directId, senderDid: Self.peerDid, ids: [Self.messageId])

    // Then
    #expect(harness.sentMessages.isEmpty)
  }

  @Test("should not throw when the socket send fails")
  func noThrowWhenTheSocketSendFails() async throws {
    // Given
    try await harness.db.insert(directConversation())
    harness.socket.stub { $0.sendRoutedUnconfirmed = { _ in throw TestFailure("socket gone") } }

    // When
    try await repository.sendDeliveredReceipt(
      conversationId: Self.directId, senderDid: Self.peerDid, ids: [Self.messageId])

    // Then nothing is retried and nothing is queued: a receipt is worth a tick mark, not an outbox
    // entry, and the peer's next message produces the next receipt anyway
    #expect(harness.navia.receiptPacks.count == 1)
    #expect(harness.sentMessages == [Self.packed])
  }

  @Test("should drop the receipt without opening Navia when the app lock has closed it")
  func dropWithoutOpeningNavia() async throws {
    // Given the handler that stored the message is still running when the app lock closes Navia.
    // The lazy NaviaManager.packRouted would open it again behind the lock; the pack on an open
    // Navia fails instead.
    try await harness.db.insert(directConversation())
    harness.navia.answer { _ in throw NaviaClosedError() }

    // When the caller is the message-persistence path, which has already committed
    try await repository.sendDeliveredReceipt(
      conversationId: Self.directId, senderDid: Self.peerDid, ids: [Self.messageId])

    // Then the receipt is dropped, and nothing tried to open Navia
    #expect(
      harness.navia.receiptPacks.map { [$0.from, $0.to] } == [[Self.ourPairwiseDid, Self.peerDid]])
    #expect(harness.navia.chatPacks.isEmpty)
    #expect(harness.sentMessages.isEmpty)

    // ...and it is logged as a closed Navia, by that fixed line alone, not as a failed send
    let lines = harness.logSink.messages
    #expect(lines.contains("Navia closed - dropping a delivered receipt"))
    #expect(!lines.contains("Could not send a delivered receipt"))
  }

  @Test("should rethrow cancellation rather than outliving the disconnect")
  func rethrowCancellation() async throws {
    // Given the socket write interrupted by a reconnect tearing down the socket's task
    try await harness.db.insert(directConversation())
    harness.socket.stub { $0.sendRoutedUnconfirmed = { _ in throw CancellationError() } }

    // When / Then the cancellation propagates. Every other failure is swallowed, but swallowing
    // this one would keep the task alive past the disconnect that caused it.
    await #expect(throws: CancellationError.self) {
      try await repository.sendDeliveredReceipt(
        conversationId: Self.directId, senderDid: Self.peerDid, ids: [Self.messageId])
    }
  }

  @Test("should send no receipt into a closed conversation")
  func noReceiptIntoAClosedConversation() async throws {
    // Given a whistle either side has closed. Beyond the thread DID possibly being gone already,
    // an encrypted frame still leaving the whistle DID after a close would tell a mediator-side
    // observer the source is live on that pairing.
    var closed = whistleConversation()
    closed.status = ConversationStatus.closed.rawValue
    try await harness.db.insert(closed)
    harness.whistleWire.carry(Self.whistleDid, up: true)

    // When
    try await repository.sendDeliveredReceipt(
      conversationId: Self.whistleId, senderDid: Self.threadDid, ids: [Self.messageId])

    // Then
    #expect(harness.navia.packs.isEmpty)
    #expect(harness.sentMessages.isEmpty)
    #expect(harness.whistleWire.sent.isEmpty)
  }

  @Test("should drop the receipt when the conversation is gone")
  func dropWhenTheConversationIsGone() async throws {
    // Given a conversation the user deleted between the message landing and the receipt

    // When
    try await repository.sendDeliveredReceipt(
      conversationId: Self.directId, senderDid: Self.peerDid, ids: [Self.messageId])

    // Then
    #expect(harness.navia.packs.isEmpty)
    #expect(harness.sentMessages.isEmpty)
  }

  @Test("should send nothing while the socket is down")
  func nothingWhileTheSocketIsDown() async throws {
    // Given. Checked before packing, like both send paths: encryption we cannot put on the wire
    // is wasted work, and unlike a chat message there is no outbox to hand it to.
    harness.socket.connected = false
    try await harness.db.insert(directConversation())

    // When
    try await repository.sendDeliveredReceipt(
      conversationId: Self.directId, senderDid: Self.peerDid, ids: [Self.messageId])

    // Then
    #expect(harness.navia.packs.isEmpty)
    #expect(harness.sentMessages.isEmpty)
  }

  @Test("should send nothing when there are no ids to confirm")
  func nothingWithoutIds() async throws {
    // Given a conversation a receipt with ids would go out on
    try await harness.db.insert(directConversation())

    // When
    try await repository.sendDeliveredReceipt(
      conversationId: Self.directId, senderDid: Self.peerDid, ids: [])

    // Then it returns before the conversation is read, so nothing is packed or sent
    #expect(harness.navia.packs.isEmpty)
    #expect(harness.sentMessages.isEmpty)
  }

  @Test("should send nothing when the sender DID is blank")
  func nothingForABlankSenderDid() async throws {
    // Given a conversation a receipt to a sender would go out on
    try await harness.db.insert(directConversation())

    // When
    try await repository.sendDeliveredReceipt(
      conversationId: Self.directId, senderDid: "", ids: [Self.messageId])

    // Then
    #expect(harness.navia.packs.isEmpty)
    #expect(harness.sentMessages.isEmpty)
  }

  // MARK: - Fixtures

  private func directConversation() -> ConversationRecord {
    conversationRecord(
      id: Self.directId,
      name: "Chat",
      participants: [
        participant(Self.ourPairwiseDid, "Me", isCurrentUser: true),
        participant(Self.peerDid, "Bob", isCurrentUser: false),
      ])
  }

  private func groupConversation() -> ConversationRecord {
    conversationRecord(
      id: Self.groupId, type: .group,
      name: "Chat",
      participants: [
        participant(Self.ourGroupDid, "Me", isCurrentUser: true, role: .owner),
        participant(Self.bobGroupDid, "Bobo", isCurrentUser: false),
      ])
  }

  private func whistleConversation() -> ConversationRecord {
    conversationRecord(
      id: Self.whistleId, type: .whistle,
      name: "Chat",
      participants: [
        participant(Self.whistleDid, "", isCurrentUser: true),
        participant(Self.threadDid, "Demo News", isCurrentUser: false),
      ])
  }
}
