import NyxFoundation
import NyxLogicTestSupport
import NyxProtocol
import Testing

@testable import NyxDomain

/// `IncomingDeliveredReceiptHandler` (`docs/protocols/whistles.md`, "Messages, receipts and the
/// ratchet"): nyx-android's `IncomingDeliveredReceiptHandlerTest`.
///
/// Two things are worth pinning here. One is the status machine: `SENDING` and `SENT` are the
/// statuses a receipt may move, plus `FAILED` in a direct or whistle conversation (a group's
/// `FAILED` row stays for the outbox), and `DELIVERED`/`READ` are terminal, which is what makes
/// redeliveries idempotent and what makes "the first group member to confirm wins" fall out with no
/// per-recipient bookkeeping. The other is authorisation: the mediator forwards a `delivered` frame
/// from anybody who knows our DID, so a receipt that cannot be tied to the message's own
/// conversation must move nothing at all. The sender is proven before a frame gets here (Navia
/// unpacks only a proven one), so no test sets a sender flag.
///
/// A receipt whose sender resolves to no conversation moves nothing, and is held in a real
/// `DeferredReceipts` for `replayDeferred`, which the whistle handler calls once an accept has
/// bound the thread DID. The replay tests pin that it runs the same checks as a live receipt.
@Suite(.timeLimit(.minutes(1)))
struct IncomingDeliveredReceiptHandlerTests {
  static let typeDelivered = "https://didcomm.org/navia/1.0/delivered"

  static let messageId = "message-uuid-1"
  static let otherMessageId = "message-uuid-2"

  static let directConversationId = "direct-conversation-1"
  static let groupId = "group-uuid-1"
  static let whistleConversationId = "whistle-conversation-1"

  static let ourDid = "did:peer:2.Ez6LSourPairwise"
  static let peerDid = "did:peer:2.Ez6LSpeerPairwise"
  private static let strangerDid = "did:peer:2.Ez6LSstranger"

  static let ourGroupDid = "did:peer:2.Ez6LSourGroup"
  static let bobGroupDid = "did:peer:2.Ez6LSbobGroup"
  static let carolGroupDid = "did:peer:2.Ez6LScarolGroup"

  static let whistleDid = "did:peer:2.Ez6LSwhistle"
  static let threadDid = "did:peer:2.Ez6LSthread"
  private static let openerDid = "did:peer:2.Ez6LSopener"

  let messageRepository = FakeMessageRepository()
  private let groupRepository = FakeGroupRepository()
  let deferredReceipts = DeferredReceipts()
  let logSink = RecordingLogSink()
  let handler: IncomingDeliveredReceiptHandler

  /// The stubs by argument, as the Android test piles up its `whenever` lines.
  let conversationsByDid = StubTable<Conversation?>()
  let groupIdsByMemberDid = StubTable<String?>()
  let conversationsById = StubTable<Conversation?>()
  let ourGroupDids = StubTable<String?>()
  let messages = StubTable<Message?>()
  /// What `markDelivered` answers per id; the compare-and-set wins unless a test says otherwise.
  private let markDeliveredAnswers = StubTable<Bool>()

  init() {
    let conversationsByDid = conversationsByDid
    let groupIdsByMemberDid = groupIdsByMemberDid
    let conversationsById = conversationsById
    let ourGroupDids = ourGroupDids
    let messages = messages
    let markDeliveredAnswers = markDeliveredAnswers
    messageRepository.stub { stubs in
      stubs.findConversationByParticipantDid = { conversationsByDid.answer($0) ?? nil }
      stubs.getConversationById = { conversationsById.answer($0) ?? nil }
      stubs.findMessage = { sender, wireId in
        guard let message = messages.answer(wireId) ?? nil, message.wireSenderId == sender else {
          return nil
        }
        return message
      }
      stubs.markDelivered = { markDeliveredAnswers.answer($0) ?? true }
    }
    groupRepository.stub { stubs in
      stubs.findGroupIdByMemberDid = { groupIdsByMemberDid.answer($0) ?? nil }
      stubs.getOurGroupDid = { ourGroupDids.answer($0) ?? nil }
    }
    handler = IncomingDeliveredReceiptHandler(
      messageRepository: messageRepository,
      groupRepository: groupRepository,
      deferredReceipts: deferredReceipts,
      log: NyxLog(.chat, sink: logSink, debugLevelsEnabled: true))
  }

  // MARK: The happy path

  @Test("should move our sent message to DELIVERED when the peer confirms it")
  func movesSent() async throws {
    givenDirectConversation()
    messages.set(Self.messageId, outboundMessage(.sent))

    try await handler.handleMessage(receipt(from: Self.peerDid, ids: [Self.messageId]))

    #expect(markedDelivered == [Self.messageId])
  }

  @Test("should confirm every id a batched receipt carries")
  func batched() async throws {
    givenDirectConversation()
    messages.set(Self.messageId, outboundMessage(.sent))
    messages.set(Self.otherMessageId, outboundMessage(.sent, id: Self.otherMessageId))

    try await handler.handleMessage(
      receipt(from: Self.peerDid, ids: [Self.messageId, Self.otherMessageId]))

    #expect(markedDelivered == [Self.messageId, Self.otherMessageId])
    #expect(
      logSink.messages(at: .debug) == ["Delivered receipt moved 2 of 2 id(s) to DELIVERED"])
  }

  // MARK: Ids that move nothing

  @Test("should ignore an id no message on this device carries")
  func unknownId() async throws {
    givenDirectConversation()

    try await handler.handleMessage(receipt(from: Self.peerDid, ids: [Self.messageId]))

    #expect(markedDelivered.isEmpty)
  }

  @Test("should ignore a receipt for an inbound message")
  func inboundMessage() async throws {
    givenDirectConversation()
    messages.set(Self.messageId, outboundMessage(.sent, senderId: Self.peerDid))

    try await handler.handleMessage(receipt(from: Self.peerDid, ids: [Self.messageId]))

    #expect(markedDelivered.isEmpty)
  }

  @Test("should ignore a receipt from a DID that matches no conversation")
  func stranger() async throws {
    try await handler.handleMessage(receipt(from: Self.strangerDid, ids: [Self.messageId]))

    // Nothing moves and the message is never even looked up.
    #expect(lookedUp.isEmpty)
    #expect(markedDelivered.isEmpty)
  }

  @Test("should ignore a receipt for a message that belongs to another conversation")
  func otherConversation() async throws {
    givenDirectConversation()
    messages.set(
      Self.messageId, outboundMessage(.sent, conversationId: "some-other-conversation"))

    try await handler.handleMessage(receipt(from: Self.peerDid, ids: [Self.messageId]))

    #expect(markedDelivered.isEmpty)
  }

  @Test("should leave a message that is already DELIVERED untouched")
  func alreadyDelivered() async throws {
    givenDirectConversation()
    messages.set(Self.messageId, outboundMessage(.delivered))

    try await handler.handleMessage(receipt(from: Self.peerDid, ids: [Self.messageId]))

    #expect(markedDelivered.isEmpty)
  }

  @Test("should leave a message that is already READ untouched")
  func alreadyRead() async throws {
    givenDirectConversation()
    messages.set(Self.messageId, outboundMessage(.read))

    try await handler.handleMessage(receipt(from: Self.peerDid, ids: [Self.messageId]))

    #expect(markedDelivered.isEmpty)
  }

  @Test("should move a message still SENDING to DELIVERED")
  func movesSending() async throws {
    givenDirectConversation()
    messages.set(Self.messageId, outboundMessage(.sending))

    try await handler.handleMessage(receipt(from: Self.peerDid, ids: [Self.messageId]))

    #expect(markedDelivered == [Self.messageId])
  }

  @Test("should leave the decision to the compare-and-set when the row moved after it was read")
  func compareAndSetDecides() async throws {
    givenDirectConversation()
    messages.set(Self.messageId, outboundMessage(.sent))
    markDeliveredAnswers.set(Self.messageId, false)

    try await handler.handleMessage(
      receipt(from: Self.peerDid, ids: [Self.messageId, Self.otherMessageId]))

    // The one attempt is the whole of it, and the rest of the batch is still processed.
    #expect(markedDelivered == [Self.messageId])
    #expect(lookedUp.contains(Self.otherMessageId))
  }

  // MARK: FAILED rows

  @Test("should settle no member copy for a direct receipt")
  func noMemberCopyForDirect() async throws {
    givenDirectConversation()
    messages.set(Self.messageId, outboundMessage(.sent))

    try await handler.handleMessage(receipt(from: Self.peerDid, ids: [Self.messageId]))

    // The message alone moves: a direct message has no recipient rows.
    #expect(markedDelivered == [Self.messageId])
    #expect(recipientsDelivered.isEmpty)
  }

  @Test("should move a FAILED direct message to DELIVERED when the peer confirms it")
  func failedDirect() async throws {
    givenDirectConversation()
    messages.set(Self.messageId, outboundMessage(.failed))

    try await handler.handleMessage(receipt(from: Self.peerDid, ids: [Self.messageId]))

    #expect(markedDelivered == [Self.messageId])
  }

  @Test("should move a FAILED whistle message to DELIVERED when the thread DID confirms it")
  func failedWhistle() async throws {
    givenAcceptedWhistle()
    messages.set(Self.messageId, whistleMessage(.failed))

    try await handler.handleMessage(receipt(from: Self.threadDid, ids: [Self.messageId]))

    #expect(markedDelivered == [Self.messageId])
  }

  @Test("should leave a FAILED group message for the outbox")
  func failedGroup() async throws {
    givenGroupConversation()
    messages.set(Self.messageId, groupMessage(.failed))

    try await handler.handleMessage(receipt(from: Self.bobGroupDid, ids: [Self.messageId]))

    #expect(markedDelivered.isEmpty)
  }

  @Test("should ignore a receipt for a FAILED message from a DID that matches no conversation")
  func failedFromStranger() async throws {
    messages.set(Self.messageId, outboundMessage(.failed))

    try await handler.handleMessage(receipt(from: Self.strangerDid, ids: [Self.messageId]))

    #expect(lookedUp.isEmpty)
    #expect(markedDelivered.isEmpty)
  }

  @Test("should ignore a receipt for a FAILED message that belongs to another conversation")
  func failedOtherConversation() async throws {
    givenDirectConversation()
    messages.set(
      Self.messageId, outboundMessage(.failed, conversationId: "some-other-conversation"))

    try await handler.handleMessage(receipt(from: Self.peerDid, ids: [Self.messageId]))

    #expect(markedDelivered.isEmpty)
  }

  @Test("should ignore a receipt for a FAILED inbound message")
  func failedInbound() async throws {
    givenDirectConversation()
    messages.set(Self.messageId, outboundMessage(.failed, senderId: Self.peerDid))

    try await handler.handleMessage(receipt(from: Self.peerDid, ids: [Self.messageId]))

    #expect(markedDelivered.isEmpty)
  }

  // MARK: Groups

  @Test("should move a group message to DELIVERED on the first member confirmation")
  func groupFirstConfirmation() async throws {
    givenGroupConversation()
    messages.set(Self.messageId, groupMessage(.sent))

    try await handler.handleMessage(receipt(from: Self.bobGroupDid, ids: [Self.messageId]))

    #expect(markedDelivered == [Self.messageId])
  }

  @Test("should let the first group confirmation win and ignore the rest")
  func firstConfirmationWins() async throws {
    givenGroupConversation()
    groupIdsByMemberDid.set(Self.carolGroupDid, Self.groupId)
    messages.set(Self.messageId, groupMessage(.sent), groupMessage(.delivered))

    try await handler.handleMessage(receipt(from: Self.bobGroupDid, ids: [Self.messageId]))
    try await handler.handleMessage(receipt(from: Self.carolGroupDid, ids: [Self.messageId]))

    // Exactly one write to the message.
    #expect(markedDelivered == [Self.messageId])
  }

  @Test("should settle the copy of the linked device a direct receipt came through")
  func directDeviceCopy() async throws {
    givenDirectConversation()
    messages.set(Self.messageId, outboundMessage(.sent))
    let device = "did:peer:2.EzPeerPhone"

    try await handler.handleMessage(receipt(from: Self.peerDid, ids: [Self.messageId], via: device))

    #expect(
      recipientsDelivered == [
        .markRecipientDelivered(messageId: Self.messageId, recipientDid: device)
      ])
    #expect(markedDelivered == [Self.messageId])
  }

  @Test("should settle the copy of the member's device a group receipt came through")
  func groupDeviceCopy() async throws {
    givenGroupConversation()
    messages.set(Self.messageId, groupMessage(.sent))
    let device = "did:key:zBobPhone00000000000"

    try await handler.handleMessage(
      receipt(from: Self.bobGroupDid, ids: [Self.messageId], via: device))

    #expect(
      recipientsDelivered == [
        .markRecipientDelivered(messageId: Self.messageId, recipientDid: device)
      ])
  }

  @Test("should settle the copy of every member who confirms, also after the first")
  func everyMemberCopy() async throws {
    givenGroupConversation()
    groupIdsByMemberDid.set(Self.carolGroupDid, Self.groupId)
    messages.set(Self.messageId, groupMessage(.sent), groupMessage(.delivered))

    try await handler.handleMessage(receipt(from: Self.bobGroupDid, ids: [Self.messageId]))
    try await handler.handleMessage(receipt(from: Self.carolGroupDid, ids: [Self.messageId]))

    // Each member's own copy is settled under their DID (docs/protocols/groups.md, "Reliability").
    #expect(
      recipientsDelivered == [
        .markRecipientDelivered(messageId: Self.messageId, recipientDid: Self.bobGroupDid),
        .markRecipientDelivered(messageId: Self.messageId, recipientDid: Self.carolGroupDid),
      ])
  }

  @Test("should settle a member's FAILED copy and leave the FAILED group message for the outbox")
  func failedMemberCopy() async throws {
    givenGroupConversation()
    messages.set(Self.messageId, groupMessage(.failed))

    try await handler.handleMessage(receipt(from: Self.bobGroupDid, ids: [Self.messageId]))

    #expect(
      recipientsDelivered == [
        .markRecipientDelivered(messageId: Self.messageId, recipientDid: Self.bobGroupDid)
      ])
    #expect(markedDelivered.isEmpty)
  }

  @Test("should not settle a member copy for a receipt on a member's own message")
  func memberOwnMessage() async throws {
    givenGroupConversation()
    messages.set(Self.messageId, groupMessage(.sent, senderId: Self.bobGroupDid))

    try await handler.handleMessage(receipt(from: Self.bobGroupDid, ids: [Self.messageId]))

    #expect(recipientsDelivered.isEmpty)
  }

  @Test("should ignore a receipt that claims to come from our own group DID")
  func ownGroupDid() async throws {
    // `findGroupIdByMemberDid` never resolves our own group DID, so the DID resolves to no
    // conversation.
    try await handler.handleMessage(receipt(from: Self.ourGroupDid, ids: [Self.messageId]))

    #expect(markedDelivered.isEmpty)
  }

  @Test("should ignore a receipt that claims to come from our own pairwise DID")
  func ownPairwiseDid() async throws {
    // `findConversationByParticipantDid` matches on any participant, ours included, so the
    // conversation does resolve here: the `ourDid == from` guard is what stops it.
    conversationsByDid.set(Self.ourDid, directConversation())

    try await handler.handleMessage(receipt(from: Self.ourDid, ids: [Self.messageId]))

    // A message cannot confirm itself: the row is never even read.
    #expect(lookedUp.isEmpty)
    #expect(markedDelivered.isEmpty)
    #expect(
      logSink.messages(at: .debug) == ["Receipt with no usable sender relationship - ignored"])
  }

  // MARK: Whistles

  @Test("should confirm the whistle open text when the receipt arrives from the thread DID")
  func whistleOpenText() async throws {
    givenAcceptedWhistle()
    messages.set(Self.messageId, whistleMessage(.sent))

    try await handler.handleMessage(receipt(from: Self.threadDid, ids: [Self.messageId]))

    #expect(markedDelivered == [Self.messageId])
  }

  @Test("should ignore a whistle receipt that arrives from the opener DID before the rebind")
  func openerDid() async throws {
    // A whistle still PENDING: the repository's lookup excludes it, so the opener DID resolves to
    // nothing.
    try await handler.handleMessage(receipt(from: Self.openerDid, ids: [Self.messageId]))

    #expect(lookedUp.isEmpty)
    #expect(markedDelivered.isEmpty)
  }

  // MARK: Receipts held until the accept

  @Test("should hold a receipt when its DID matches no conversation yet")
  func holdsUnresolved() async throws {
    try await handler.handleMessage(receipt(from: Self.threadDid, ids: [Self.messageId]))

    // The resolve is the whole of the lookup work, and the ids wait under the DID.
    #expect(messageRepository.calls == [.findConversationByParticipantDid(Self.threadDid)])
    #expect(groupRepository.calls == [.findGroupIdByMemberDid(Self.threadDid)])
    #expect(deferredReceipts.take(Self.threadDid) == [Self.messageId])
    #expect(
      logSink.messages(at: .debug) == [
        "Receipt from did:peer:2.E… matches no conversation - ignored, 1 id(s) held for a later accept"
      ])
  }

  @Test("should apply a held receipt when replayed after the accept binds its DID")
  func replayAfterAccept() async throws {
    try await handler.handleMessage(receipt(from: Self.threadDid, ids: [Self.messageId]))
    givenAcceptedWhistle()
    messages.set(Self.messageId, whistleMessage(.sent))

    let moved = try await handler.replayDeferred(Self.threadDid)

    // The open text moves once, and nothing stays held.
    #expect(moved == 1)
    #expect(markedDelivered == [Self.messageId])
    #expect(deferredReceipts.size == 0)
  }

  @Test("should keep the held ids when replayed while the DID still matches no conversation")
  func replayStillUnresolved() async throws {
    try await handler.handleMessage(receipt(from: Self.threadDid, ids: [Self.messageId]))

    let moved = try await handler.replayDeferred(Self.threadDid)

    #expect(moved == 0)
    #expect(lookedUp.isEmpty)
    #expect(deferredReceipts.take(Self.threadDid) == [Self.messageId])
  }

  @Test("should hold a replayed receipt to its own conversation when the id belongs elsewhere")
  func replayOtherConversation() async throws {
    try await handler.handleMessage(receipt(from: Self.threadDid, ids: [Self.messageId]))
    givenAcceptedWhistle()
    messages.set(Self.messageId, outboundMessage(.sent))

    let moved = try await handler.replayDeferred(Self.threadDid)

    // The replay applies check 2 like a live receipt.
    #expect(moved == 0)
    #expect(markedDelivered.isEmpty)
  }

  @Test(
    "no log line of a failed replay carries a DID, the failure's text or a throwable, and the failure is rethrown"
  )
  func replayLookupThrows() async throws {
    try await handler.handleMessage(receipt(from: Self.threadDid, ids: [Self.messageId]))
    givenAcceptedWhistle()
    messageRepository.stub { stubs in
      stubs.findMessage = { _, _ in throw TestFailure("database is locked for \(Self.threadDid)") }
    }

    // The whistle accept that triggered the replay fails with it, and the journal runs it again.
    await #expect(throws: TestFailure.self) {
      _ = try await handler.replayDeferred(Self.threadDid)
    }

    // Nothing moved and the ids wait for the next receipt from that DID.
    #expect(deferredReceipts.take(Self.threadDid) == [Self.messageId])
    // The failure is logged by type only: no text, no DID
    let errors = logSink.messages(at: .error)
    #expect(errors == ["Exception while applying held delivered receipts: TestFailure"])
    #expect(errors.allSatisfy { !$0.contains("did:") && !$0.contains("database is locked") })
  }

  @Test("should rethrow a cancellation that interrupts the replay, with the held ids put back")
  func replayCancelled() async throws {
    try await handler.handleMessage(receipt(from: Self.threadDid, ids: [Self.messageId]))
    givenAcceptedWhistle()
    messageRepository.stub { stubs in
      stubs.findMessage = { _, _ in throw CancellationError() }
    }

    // The WebSocket task stops with the disconnect instead of carrying on past it.
    await #expect(throws: CancellationError.self) {
      _ = try await handler.replayDeferred(Self.threadDid)
    }

    // The ids were taken and looked up, then went back for the next receipt from that DID, and a
    // cancellation is no error.
    #expect(lookedUp == [Self.messageId])
    #expect(deferredReceipts.take(Self.threadDid) == [Self.messageId])
    #expect(logSink.messages(at: .error).isEmpty)
  }

  @Test("should rethrow a cancellation that interrupts a live receipt, with the held ids put back")
  func liveReceiptCancelled() async throws {
    // Ids held for the thread DID, as a replay a failure interrupted leaves them.
    deferredReceipts.defer(Self.threadDid, ids: [Self.messageId])
    givenAcceptedWhistle()
    messageRepository.stub { stubs in
      stubs.findMessage = { _, _ in throw CancellationError() }
    }

    await #expect(throws: CancellationError.self) {
      try await handler.handleMessage(receipt(from: Self.threadDid, ids: [Self.otherMessageId]))
    }

    // The cancellation lands on the receipt's own id, after the held one left the holder. Only
    // what was taken from the holder goes back: the live id was never held and stays out of it.
    #expect(lookedUp == [Self.otherMessageId])
    #expect(markedDelivered.isEmpty)
    #expect(deferredReceipts.take(Self.threadDid) == [Self.messageId])
    #expect(logSink.messages(at: .error).isEmpty)
  }

  @Test("should apply ids held for a DID with the next receipt that resolves it")
  func heldIdsWithNextReceipt() async throws {
    // Ids held for the thread DID, as a replay a failure interrupted leaves them.
    deferredReceipts.defer(Self.threadDid, ids: [Self.messageId])
    givenAcceptedWhistle()
    messages.set(Self.messageId, whistleMessage(.sent))
    messages.set(Self.otherMessageId, whistleMessage(.sent, id: Self.otherMessageId))

    try await handler.handleMessage(receipt(from: Self.threadDid, ids: [Self.otherMessageId]))

    // The receipt's own id and the held one both move, and nothing stays held.
    #expect(markedDelivered == [Self.otherMessageId, Self.messageId])
    #expect(deferredReceipts.size == 0)
  }

  @Test("should leave an inbound row alone when a held receipt names it")
  func replayInbound() async throws {
    try await handler.handleMessage(receipt(from: Self.threadDid, ids: [Self.messageId]))
    givenAcceptedWhistle()
    messages.set(Self.messageId, whistleMessage(.sent, senderId: Self.threadDid))

    let moved = try await handler.replayDeferred(Self.threadDid)

    // The replay applies check 3 like a live receipt.
    #expect(moved == 0)
    #expect(markedDelivered.isEmpty)
  }

  @Test("should look nothing up when replaying a DID with nothing held")
  func replayNothingHeld() async throws {
    let moved = try await handler.replayDeferred(Self.threadDid)

    #expect(moved == 0)
    #expect(messageRepository.calls.isEmpty)
    #expect(groupRepository.calls.isEmpty)
  }

  @Test("should leave the holder empty when a receipt carries no usable ids")
  func noUsableIdsNotHeld() async throws {
    try await handler.handleMessage(receipt(from: Self.threadDid, ids: ["", "has space"]))

    #expect(deferredReceipts.size == 0)
  }
}
