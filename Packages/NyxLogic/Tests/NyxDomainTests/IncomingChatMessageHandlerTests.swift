import NyxFoundation
import NyxLogicTestSupport
import NyxProtocol
import Testing
import os

@testable import NyxDomain

/// `IncomingChatMessageHandler`: how a sender DID becomes a conversation. nyx-android's
/// `IncomingChatMessageHandlerTest`.
///
/// A 1:1 message arrives from a pairwise DID that a DIRECT conversation names. A group message
/// arrives from a member's group DID, which no DIRECT conversation knows about. These tests pin
/// both paths and the case where neither resolves.
///
/// The sender of a message is proven before the frame gets here (Navia unpacks only a proven
/// one), so no test sets a sender flag.
///
/// A stored message also goes to `IncomingNotifier` with its conversation's kind
/// (`docs/protocols/push.md`, "What a woken app does"): the chat kind for a contact or a group, the
/// whistle kind for a whistle.
@Suite(.timeLimit(.minutes(1)))
struct IncomingChatMessageHandlerTests {
  static let typeChatMessage = "https://example.org/protocols/basic/1.0/message"
  static let messageId = "message-uuid-1"
  static let peerPairwiseDid = "did:key:zPeerPairwise00000000"
  static let memberGroupDid = "did:key:zMemberGroup000000000"
  static let directConversationId = "direct-conversation-1"
  static let groupId = "group-uuid-1"
  static let orgThreadDid = "did:key:zOrgThread00000000000"
  static let whistleConversationId = "whistle-conversation-1"

  let messageRepository = FakeMessageRepository()
  let groupRepository = FakeGroupRepository()
  private let incomingNotifier = RecordingIncomingNotifier()
  let receiptQueue = RecordingDeliveredReceiptQueue()
  let pendingFrames = RecordingPendingGroupFrames()
  private let logSink = RecordingLogSink()
  let handler: IncomingChatMessageHandler

  init() {
    handler = IncomingChatMessageHandler(
      messageRepository: messageRepository,
      groupRepository: groupRepository,
      incomingNotifier: incomingNotifier,
      receipts: receiptQueue,
      pendingFrames: pendingFrames,
      clock: SystemClock(),
      log: NyxLog(.chat, sink: logSink, debugLevelsEnabled: true))
  }

  @Test("should file message against the direct conversation when the sender is a pairwise peer")
  func directPeer() async throws {
    givenDirect(Self.peerPairwiseDid, conversation(Self.directConversationId, .direct))

    try await handler.handleMessage(chatMessage(from: Self.peerPairwiseDid, body: "hi"))

    let stored = try savedMessage()
    #expect(stored.conversationId == Self.directConversationId)
    #expect(stored.senderId == Self.peerPairwiseDid)
    #expect(groupLookups.isEmpty)
  }

  @Test("should store a message handed over late and notify nobody of it")
  func lateNotifiesNobody() async throws {
    givenDirect(Self.peerPairwiseDid, conversation(Self.directConversationId, .direct))
    var late = try JSONObject(parsing: chatMessage(from: Self.peerPairwiseDid, body: "hi"))
    late.put(InboundMessageJson.fieldLate, true)

    try await handler.handleMessage(try #require(late.serialized()))

    #expect(try savedMessage().conversationId == Self.directConversationId)
    #expect(incomingNotifier.kinds.isEmpty)
  }

  @Test("should file message against the group conversation when the sender is a group member DID")
  func groupMember() async throws {
    givenGroupMember()

    try await handler.handleMessage(chatMessage(from: Self.memberGroupDid, body: "zdravo svima"))

    let stored = try savedMessage()
    #expect(stored.conversationId == Self.groupId)
    // senderId stays the member's group DID: it matches a participant on the group conversation,
    // which is how the UI resolves it to a name.
    #expect(stored.senderId == Self.memberGroupDid)
    // The frame's id is the wire id; the row's own id is a local key that never leaves the device.
    #expect(stored.wireId == Self.messageId)
    #expect(stored.wireSenderId == Self.memberGroupDid)
    #expect(stored.id != Self.messageId)
    #expect(stored.content == "zdravo svima")
    // An inbound row is already on this device, which is what DELIVERED means for it.
    #expect(stored.status == .delivered)
  }

  @Test("should ignore a redelivered message completely")
  func redelivered() async throws {
    givenDirect(Self.peerPairwiseDid, conversation(Self.directConversationId, .direct))
    givenStored(storedMessage(.read))

    try await handler.handleMessage(chatMessage(from: Self.peerPairwiseDid, body: "hi"))

    // Not just a no-op insert: the save also bumps the timestamp and the unread count, which would
    // resurface a conversation the user has already read.
    #expect(savedMessages.isEmpty)
  }

  @Test("should drop message when the sender matches neither a conversation nor a member")
  func unknownSender() async throws {
    try await handler.handleMessage(chatMessage(from: Self.memberGroupDid, body: "who is this"))

    #expect(savedMessages.isEmpty)
  }

  @Test("should drop message when the member row points at a group with no local conversation")
  func orphanedMember() async throws {
    // A member row survived but the group conversation did not: inserting would break the foreign
    // key on messages.
    groupRepository.stub { stubs in
      stubs.findGroupIdByMemberDid = { $0 == Self.memberGroupDid ? Self.groupId : nil }
    }

    try await handler.handleMessage(chatMessage(from: Self.memberGroupDid, body: "orphaned"))

    // The member lookup says why, and the frame goes to the buffer, which drops what no group of
    // ours is addressed by.
    #expect(savedMessages.isEmpty)
    #expect(logSink.messages(at: .error) == ["Group member has no local conversation"])
    #expect(pendingFrames.held.map(\.from) == [Self.memberGroupDid])
  }

  @Test("should not match a direct conversation on a peer-chosen display name")
  func displayNameSpoof() async throws {
    // A contact who set their display name to somebody else's DID: the exact-match lookup in the
    // repository yields nothing, and the message is dropped.
    try await handler.handleMessage(chatMessage(from: Self.memberGroupDid, body: "spoofed"))

    #expect(savedMessages.isEmpty)
  }

  @Test("should ignore messages that are not chat messages")
  func notAChatMessage() async throws {
    try await handler.handleMessage(groupMembersFrame())

    #expect(savedMessages.isEmpty)
    #expect(groupLookups.isEmpty)
  }

  @Test(
    "should store a text of exactly the budget and drop one a byte over it",
    arguments: [false, true])
  func chatTextBudget(inObject: Bool) async throws {
    givenGroupMember()
    // Two-byte characters and quotes, which the wire escapes
    let full = String(repeating: "ж\"", count: MessageText.maxChatTextBytes / 4)
    #expect(MessageText.wireBytes(full) == Int64(MessageText.maxChatTextBytes))

    for text in [full + "a", full] {
      let body = ReplyToCodec.bodyOf(
        text, replyTo: nil, timer: inObject ? ChatTimer(secs: 86_400, rev: 1) : nil)
      let bodyText = body.objectValue?.serialized() ?? text
      try await handler.handleMessage(chatMessage(from: Self.memberGroupDid, body: bodyText))
    }

    #expect(savedMessages.map(\.content) == [full])
    #expect(pendingFrames.held.isEmpty)
  }

  // MARK: Sender authentication

  // MARK: Message id limits (`docs/protocols/whistles.md`, "Transport: one socket over Tor per
  // whistle")

  @Test("should store nothing for a message whose id falls outside section 2")
  func badIds() async throws {
    givenDirect(Self.peerPairwiseDid, conversation(Self.directConversationId, .direct))
    let badIds = [
      "", String(repeating: "a", count: 129), "has space", "\u{FC}mlaut", "nul\u{0000}",
      "del\u{007F}",
    ]

    for id in badIds {
      try await handler.handleMessage(chatMessage(from: Self.peerPairwiseDid, body: "hi", id: id))
    }

    // Each is treated like a message with no id: no lookup, no row, no receipt.
    #expect(messageRepository.calls.isEmpty)
    #expect(
      logSink.messages(at: .error)
        == Array(
          repeating: "Invalid message: missing or malformed required fields", count: badIds.count))
  }

  @Test("should store a message whose id is 128 printable ASCII characters")
  func longestId() async throws {
    givenDirect(Self.peerPairwiseDid, conversation(Self.directConversationId, .direct))
    let longest = String(repeating: "~", count: 128)

    try await handler.handleMessage(
      chatMessage(from: Self.peerPairwiseDid, body: "hi", id: longest))

    #expect(try savedMessage().wireId == longest)
    #expect(
      receipts == [
        .init(
          conversationId: Self.directConversationId, senderDid: Self.peerPairwiseDid, id: longest)
      ])
  }

  // MARK: Delivered receipts

  @Test("should queue the receipt of a message of a linked device for that device, not its root")
  func receiptGoesToTheSendingDevice() async throws {
    givenDirect(Self.peerPairwiseDid, conversation(Self.directConversationId, .direct))
    let device = "did:key:zPeerPhone000000000000"

    try await handler.handleMessage(
      chatMessage(from: Self.peerPairwiseDid, body: "hi", via: device))

    #expect(
      receipts == [
        .init(conversationId: Self.directConversationId, senderDid: device, id: Self.messageId)
      ])
    // The message is filed under the root
    #expect(try savedMessage().senderId == Self.peerPairwiseDid)
  }

  @Test("should queue the receipt of a stored message for its sender, after the save")
  func receiptAfterSave() async throws {
    givenDirect(Self.peerPairwiseDid, conversation(Self.directConversationId, .direct))
    // The receipt names this id, on this conversation, back to the DID it came from
    // (`docs/protocols/whistles.md`, "Messages, receipts and the ratchet"), and it is queued after
    // the save, never before: the sender stops chasing a message once it is confirmed.
    let messageRepository = messageRepository
    let savedWhenQueued = OSAllocatedUnfairLock(initialState: [Bool]())
    receiptQueue.onEnqueue { _ in
      let saved = messageRepository.calls.contains {
        if case .saveIncomingMessage = $0 { true } else { false }
      }
      savedWhenQueued.withLock { $0.append(saved) }
    }

    try await handler.handleMessage(chatMessage(from: Self.peerPairwiseDid, body: "hi"))

    #expect(savedWhenQueued.withLock { $0 } == [true])
    #expect(
      receipts == [
        .init(
          conversationId: Self.directConversationId, senderDid: Self.peerPairwiseDid,
          id: Self.messageId)
      ])
    // Queued only: the handler sends no frame of its own
    #expect(
      !messageRepository.calls.contains {
        if case .sendDeliveredReceipt = $0 { true } else { false }
      })
  }

  @Test("should confirm a group message back to the member who sent it")
  func groupReceipt() async throws {
    givenGroupMember()

    try await handler.handleMessage(chatMessage(from: Self.memberGroupDid, body: "zdravo svima"))

    // Only the sender is confirmed to. The other members never sent us this copy.
    #expect(
      receipts == [
        .init(conversationId: Self.groupId, senderDid: Self.memberGroupDid, id: Self.messageId)
      ])
  }

  @Test("should queue the receipt again, and nothing else, for a message already stored")
  func receiptForReplay() async throws {
    // The first run died after the row and before its receipt, or the receipt was lost.
    givenDirect(Self.peerPairwiseDid, conversation(Self.directConversationId, .direct))
    givenStored(storedMessage(.delivered))

    try await handler.handleMessage(chatMessage(from: Self.peerPairwiseDid, body: "hi"))

    #expect(
      receipts == [
        .init(
          conversationId: Self.directConversationId, senderDid: Self.peerPairwiseDid,
          id: Self.messageId)
      ])
    #expect(savedMessages.isEmpty)
    #expect(logSink.messages(at: .debug) == ["Replayed message already stored - receipt only"])
  }

  @Test("should find a stored message by its sender: the same id from another sender is new")
  func sameIdFromAnotherSender() async throws {
    // Two members of a group may pick the same id; both messages are stored
    givenGroupMember()
    messageRepository.stub { stubs in
      stubs.findMessage = { sender, wireId in
        sender == "did:key:zSomeoneElse" && wireId == Self.messageId
          ? self.storedMessage(.delivered) : nil
      }
    }

    try await handler.handleMessage(chatMessage(from: Self.memberGroupDid, body: "mine"))

    #expect(try savedMessage().wireId == Self.messageId)
    #expect(try savedMessage().content == "mine")
  }

  @Test("should queue a receipt and no notification when the save finds the pair already stored")
  func raceLostInsideTheTransaction() async throws {
    // The lookup missed, and the repository, inside its transaction, found the row
    givenDirect(Self.peerPairwiseDid, conversation(Self.directConversationId, .direct))
    messageRepository.stub { $0.saveIncomingMessage = { _ in .replayed } }

    try await handler.handleMessage(chatMessage(from: Self.peerPairwiseDid, body: "hi"))

    #expect(incomingNotifier.kinds.isEmpty)
    #expect(
      receipts == [
        .init(
          conversationId: Self.directConversationId, senderDid: Self.peerPairwiseDid,
          id: Self.messageId)
      ])
  }

  @Test("should queue no receipt when the message was dropped")
  func noReceiptWhenDropped() async throws {
    try await handler.handleMessage(chatMessage(from: Self.memberGroupDid, body: "who is this"))

    #expect(savedMessages.isEmpty)
    #expect(receipts.isEmpty)
    #expect(pendingFrames.held.map(\.from) == [Self.memberGroupDid])
  }

  @Test(
    "no log line of a failed receive carries a DID, the failure's text or a throwable, and the failure is rethrown so the journal keeps the frame"
  )
  func saveFailure() async throws {
    givenDirect(Self.peerPairwiseDid, conversation(Self.directConversationId, .direct))
    messageRepository.stub { stubs in
      stubs.saveIncomingMessage = { _ in
        throw TestFailure("database gone while saving for \(Self.peerPairwiseDid)")
      }
    }

    // The error escapes: the frame stays PENDING and is handled again, which queues the receipt.
    await #expect(throws: TestFailure.self) {
      try await handler.handleMessage(chatMessage(from: Self.peerPairwiseDid, body: "hi"))
    }

    // The failure is logged by type only: no text, no DID, and no receipt for what is not stored
    let errors = logSink.messages(at: .error)
    #expect(errors == ["Exception during message receive: TestFailure"])
    #expect(errors.allSatisfy { !$0.contains("did:") && !$0.contains("database gone") })
    #expect(receipts.isEmpty)
  }

  @Test("should rethrow a cancellation while the message is saved, and queue no receipt")
  func saveCancelled() async throws {
    givenDirect(Self.peerPairwiseDid, conversation(Self.directConversationId, .direct))
    messageRepository.stub { stubs in
      stubs.saveIncomingMessage = { _ in throw CancellationError() }
    }

    // The WebSocket task stops with the disconnect instead of logging it as a receive failure.
    await #expect(throws: CancellationError.self) {
      try await handler.handleMessage(chatMessage(from: Self.peerPairwiseDid, body: "hi"))
    }

    #expect(logSink.messages(at: .error).isEmpty)
    #expect(receipts.isEmpty)
  }

  @Test("should confirm an organisation reply back to the whistle thread DID")
  func whistleReceipt() async throws {
    // The per-thread DID the accept bound, never the organisation's shared opener DID.
    givenDirect(Self.orgThreadDid, conversation(Self.whistleConversationId, .whistle))

    try await handler.handleMessage(
      chatMessage(from: Self.orgThreadDid, body: "We received your report."))

    #expect(
      receipts == [
        .init(
          conversationId: Self.whistleConversationId, senderDid: Self.orgThreadDid,
          id: Self.messageId)
      ])
  }

  @Test("should queue no receipt for a message that is not a basic chat message")
  func noReceiptForControlFrame() async throws {
    try await handler.handleMessage(groupMembersFrame())

    #expect(receipts.isEmpty)
  }

  // MARK: Whistles

  @Test("should file a message from an organisation thread DID against the whistle conversation")
  func whistleMessage() async throws {
    givenDirect(Self.orgThreadDid, conversation(Self.whistleConversationId, .whistle))

    try await handler.handleMessage(
      chatMessage(from: Self.orgThreadDid, body: "We received your report."))

    let stored = try savedMessage()
    #expect(stored.conversationId == Self.whistleConversationId)
    #expect(stored.senderId == Self.orgThreadDid)
    #expect(groupLookups.isEmpty)
  }

  @Test("should drop a message from a thread DID that has not been bound to a whistle yet")
  func unboundThreadDid() async throws {
    try await handler.handleMessage(chatMessage(from: Self.orgThreadDid, body: "premature"))

    #expect(savedMessages.isEmpty)
  }

  // MARK: Mediator received time

  @Test("should stamp a message with the time the mediator took it, not the time it arrived")
  func stampsMediatorTime() async throws {
    givenDirect(Self.peerPairwiseDid, conversation(Self.directConversationId, .direct))
    let sentAt = SystemClock().currentTimeMillis - 3 * 60 * 60 * 1_000

    try await handler.handleMessage(
      chatMessage(from: Self.peerPairwiseDid, body: "hi", receivedAt: sentAt))

    #expect(try savedMessage().timestamp == sentAt)
  }

  @Test("should hold a time in the future to now")
  func holdsFutureTimeToNow() async throws {
    givenDirect(Self.peerPairwiseDid, conversation(Self.directConversationId, .direct))
    let before = SystemClock().currentTimeMillis

    try await handler.handleMessage(
      chatMessage(from: Self.peerPairwiseDid, body: "hi", receivedAt: before + 60_000))

    let stamped = try savedMessage().timestamp
    #expect(stamped >= before && stamped <= SystemClock().currentTimeMillis)
  }

  @Test("should stamp the arrival time when the frame carries no usable time")
  func stampsArrivalWithoutTime() async throws {
    givenDirect(Self.peerPairwiseDid, conversation(Self.directConversationId, .direct))
    let before = SystemClock().currentTimeMillis

    try await handler.handleMessage(chatMessage(from: Self.peerPairwiseDid, body: "hi"))

    let stamped = try savedMessage().timestamp
    #expect(stamped >= before && stamped <= SystemClock().currentTimeMillis)
  }

  // MARK: Notifications (`docs/protocols/push.md`, "What a woken app does")

  @Test("should notify the chat kind once a message from a contact is stored")
  func notifiesChat() async throws {
    givenDirect(Self.peerPairwiseDid, conversation(Self.directConversationId, .direct))
    let notifier = incomingNotifier
    // After the row is stored, never before.
    messageRepository.stub { stubs in
      stubs.saveIncomingMessage = { _ in
        #expect(notifier.kinds.isEmpty)
        return IncomingSave(stored: true)
      }
    }

    try await handler.handleMessage(chatMessage(from: Self.peerPairwiseDid, body: "hi"))

    #expect(savedMessages.count == 1)
    #expect(incomingNotifier.kinds == [.chat])
  }

  @Test("should notify the chat kind once a group message is stored")
  func notifiesGroup() async throws {
    givenGroupMember()

    try await handler.handleMessage(chatMessage(from: Self.memberGroupDid, body: "zdravo svima"))

    #expect(incomingNotifier.kinds == [.chat])
  }

  @Test("should notify the whistle kind once an organisation reply is stored")
  func notifiesWhistle() async throws {
    givenDirect(Self.orgThreadDid, conversation(Self.whistleConversationId, .whistle))

    try await handler.handleMessage(
      chatMessage(from: Self.orgThreadDid, body: "we read your report"))

    #expect(incomingNotifier.kinds == [.whistle])
  }

  @Test(
    "should notify as a chat for an organisation reply in a hidden whistle, so the shade says nothing of a whistle"
  )
  func notifiesHiddenWhistleAsChat() async throws {
    var hidden = conversation(Self.whistleConversationId, .whistle)
    hidden.isHidden = true
    givenDirect(Self.orgThreadDid, hidden)

    try await handler.handleMessage(
      chatMessage(from: Self.orgThreadDid, body: "we read your report"))

    #expect(incomingNotifier.kinds == [.chat])
  }

  @Test("should not notify for a message stored in a muted conversation")
  func mutedDirect() async throws {
    var muted = conversation(Self.directConversationId, .direct)
    muted.mutedUntil = .max
    givenDirect(Self.peerPairwiseDid, muted)

    try await handler.handleMessage(chatMessage(from: Self.peerPairwiseDid, body: "hi"))

    // Stored all the same.
    #expect(savedMessages.count == 1)
    #expect(incomingNotifier.kinds.isEmpty)
  }

  @Test("should not notify for a message in a muted group")
  func mutedGroup() async throws {
    givenGroupMember()
    var mutedGroup = conversation(Self.groupId, .group)
    mutedGroup.mutedUntil = .max
    let muted = mutedGroup
    messageRepository.stub { stubs in
      stubs.getConversationById = { $0 == Self.groupId ? muted : nil }
    }

    try await handler.handleMessage(chatMessage(from: Self.memberGroupDid, body: "zdravo svima"))

    #expect(incomingNotifier.kinds.isEmpty)
  }

  @Test(
    "a mention in a muted group posts no notification, whether the mute is always or timed",
    arguments: [true, false])
  func mentionDoesNotBreakAMute(always: Bool) async throws {
    givenGroupMember()
    var mutedGroup = conversation(Self.groupId, .group)
    mutedGroup.mutedUntil = always ? .max : SystemClock().currentTimeMillis + 3_600_000
    let muted = mutedGroup
    messageRepository.stub { stubs in
      stubs.getConversationById = { $0 == Self.groupId ? muted : nil }
    }
    let body = #"{"text":"hi @Bob","mentions":[{"start":3,"len":4,"did":"did:key:zB"}]}"#

    try await handler.handleMessage(chatMessage(from: Self.memberGroupDid, body: body))

    #expect(incomingNotifier.kinds.isEmpty)
    #expect(savedMessages.last?.mentions == [Mention(start: 3, len: 4, did: "did:key:zB")])
  }

  @Test("a direct thread keeps the text of a body with mentions and none of the mentions")
  func directIgnoresMentions() async throws {
    givenDirect(Self.peerPairwiseDid, conversation(Self.directConversationId, .direct))
    let body = #"{"text":"hi @Bob","mentions":[{"start":3,"len":4,"did":"did:key:zB"}]}"#

    try await handler.handleMessage(chatMessage(from: Self.peerPairwiseDid, body: body))

    let stored = try savedMessage()
    #expect(stored.content == "hi @Bob")
    #expect(stored.mentions.isEmpty)
  }

  @Test("should not notify for a redelivered message")
  func noNotificationForRedelivery() async throws {
    givenDirect(Self.peerPairwiseDid, conversation(Self.directConversationId, .direct))
    givenStored(storedMessage(.read))

    try await handler.handleMessage(chatMessage(from: Self.peerPairwiseDid, body: "hi"))

    #expect(incomingNotifier.kinds.isEmpty)
  }

  @Test("should not notify for a message it drops")
  func noNotificationWhenDropped() async throws {
    // A sender that resolves to no conversation.
    givenDirect(Self.peerPairwiseDid, conversation(Self.directConversationId, .direct))

    try await handler.handleMessage(chatMessage(from: Self.memberGroupDid, body: "who is this"))

    #expect(incomingNotifier.kinds.isEmpty)
  }

  // MARK: Disappearing messages

  @Test("should drop a message with a tombstone: no row, no receipt, no notification")
  func tombstonedMessage() async throws {
    givenDirect(Self.peerPairwiseDid, conversation(Self.directConversationId, .direct))
    messageRepository.stub { stubs in
      stubs.isTombstoned = { sender, wireId in
        sender == Self.peerPairwiseDid && wireId == Self.messageId
      }
    }

    try await handler.handleMessage(chatMessage(from: Self.peerPairwiseDid, body: "again"))

    #expect(savedMessages.isEmpty)
    #expect(receipts.isEmpty)
    #expect(incomingNotifier.kinds.isEmpty)
    #expect(logSink.messages(at: .debug) == ["Message with a tombstone dropped"])
  }

  @Test("should ask for the tombstone of the sender and the wire id the frame carries")
  func asksForTheTombstone() async throws {
    givenGroupMember()

    try await handler.handleMessage(chatMessage(from: Self.memberGroupDid, body: "hi"))

    #expect(
      messageRepository.calls.contains(
        .isTombstoned(senderDid: Self.memberGroupDid, wireId: Self.messageId)))
    #expect(savedMessages.count == 1)
  }

  @Test("should hand the repository the timer a message carries, to adopt with the row")
  func timerOfAMessage() async throws {
    givenDirect(Self.peerPairwiseDid, conversation(Self.directConversationId, .direct))
    let body = #"{"text":"hi","timer":{"secs":3600,"rev":2}}"#

    try await handler.handleMessage(chatMessage(from: Self.peerPairwiseDid, body: body))

    #expect(try savedMessage().content == "hi")
    #expect(messageRepository.calls.contains(.adoptedTimer(ChatTimer(secs: 3_600, rev: 2))))
  }

  @Test("should store a message with no timer through the plain save")
  func noTimer() async throws {
    givenDirect(Self.peerPairwiseDid, conversation(Self.directConversationId, .direct))

    try await handler.handleMessage(chatMessage(from: Self.peerPairwiseDid, body: "hi"))

    #expect(
      !messageRepository.calls.contains {
        if case .adoptedTimer = $0 { true } else { false }
      })
  }

  @Test("should store a message whose timer cannot be read, and adopt none")
  func unreadableTimerAdoptsNone() async throws {
    givenDirect(Self.peerPairwiseDid, conversation(Self.directConversationId, .direct))
    let body = #"{"text":"hi","timer":{"secs":"soon","rev":2}}"#

    try await handler.handleMessage(chatMessage(from: Self.peerPairwiseDid, body: body))

    #expect(try savedMessage().content == "hi")
    #expect(
      !messageRepository.calls.contains {
        if case .adoptedTimer = $0 { true } else { false }
      })
  }

  // MARK: Replies

  @Test("should store the quote of a reply and the reply text apart, in a direct chat")
  func replyInADirectChat() async throws {
    givenDirect(Self.peerPairwiseDid, conversation(Self.directConversationId, .direct))
    let body =
      #"{"text":"yes","reply_to":{"id":"orig-1","from":"\#(Self.peerPairwiseDid)","kind":"image","text":"the beach"}}"#

    try await handler.handleMessage(chatMessage(from: Self.peerPairwiseDid, body: body))

    let stored = try savedMessage()
    #expect(stored.content == "yes")
    #expect(
      stored.replyTo
        == ReplyTo(
          id: "orig-1", senderId: Self.peerPairwiseDid, kind: .image, text: "the beach"))
  }

  @Test("should store the quote of a reply in a group too")
  func replyInAGroup() async throws {
    givenGroupMember()
    let body =
      #"{"text":"agreed","reply_to":{"id":"orig-1","from":"\#(Self.memberGroupDid)","kind":"text","text":"lunch?"}}"#

    try await handler.handleMessage(chatMessage(from: Self.memberGroupDid, body: body))

    #expect(try savedMessage().replyTo?.id == "orig-1")
  }

  @Test("should keep a body that merely looks like JSON as the text it is")
  func bodyThatLooksLikeJson() async throws {
    givenDirect(Self.peerPairwiseDid, conversation(Self.directConversationId, .direct))
    let body = #"{"text":"not a reply"}"#

    try await handler.handleMessage(chatMessage(from: Self.peerPairwiseDid, body: body))

    let stored = try savedMessage()
    #expect(stored.content == body)
    #expect(stored.replyTo == nil)
  }

  @Test("should store the quote of a reply in a whistle thread too")
  func replyInAWhistleThread() async throws {
    givenDirect(Self.orgThreadDid, conversation(Self.whistleConversationId, .whistle))
    let body =
      #"{"text":"see below","reply_to":{"id":"q-1","from":"\#(Self.orgThreadDid)","kind":"text","text":"which day?"}}"#

    try await handler.handleMessage(chatMessage(from: Self.orgThreadDid, body: body))

    let stored = try savedMessage()
    #expect(stored.content == "see below")
    #expect(stored.replyTo?.id == "q-1")
  }
}
