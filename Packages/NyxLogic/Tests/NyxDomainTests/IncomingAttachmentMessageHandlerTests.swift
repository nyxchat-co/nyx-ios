import Foundation
import NyxFoundation
import NyxLogicTestSupport
import NyxProtocol
import Testing

@testable import NyxDomain

/// `IncomingAttachmentMessageHandler` in the order of `docs/protocols/attachments.md`, "On the
/// device": the type, the id, the proven sender, the duplicate check, the conversation's validation
/// on the body size the pipeline measured, the one transaction (behind
/// `IncomingAttachmentRepository`), the `delivered` receipt after the rows, and only then the
/// hand-over to the downloads, which only enqueues. A descriptor is identified by its sender and
/// its wire id, and a replay of one already stored sends its receipt and its download record again
/// and writes nothing. Nothing here touches the network for a blob. nyx-android's
/// `IncomingAttachmentMessageHandlerTest`.
///
/// Android's "should enqueue only, so a failing download cannot touch the receipt" has no port:
/// `AttachmentTransferRepository.onDescriptorStored(messageId:)` cannot throw here, and the order
/// test holds the receipt before the hand-over.
@Suite(.timeLimit(.minutes(1)))
struct IncomingAttachmentMessageHandlerTests {
  private static let type = "https://didcomm.org/navia-media/1.0/attachment"
  private static let now: Int64 = 1_700_000_000_000
  private static let messageId = "828bf428-6dd5-4a16-9028-812b700303b2"
  private static let directId = "direct-1"
  private static let groupId = "group-1"
  private static let whistleId = "whistle-1"
  private static let ourDid = "did:peer:2.EzOurPairwiseDid"
  private static let peerDid = "did:peer:2.EzPeerPairwiseDid"
  private static let ourGroupDid = "did:peer:2.EzOurGroupDid"
  private static let memberDid = "did:peer:2.EzMemberGroupDid"
  private static let threadDid = "did:peer:2.EzOrganisationThreadDid"
  private static let body = #"{"v":1,"items":[{"kind":"file","media_type":"application/pdf"}]}"#
  private static let bodyBytes: Int64 = 63

  private let messageRepository = FakeMessageRepository()
  private let groupRepository = FakeGroupRepository()
  private let incomingAttachments = FakeIncomingAttachmentRepository()
  private let transfers = FakeAttachmentTransferRepository()
  private let incomingNotifier = RecordingIncomingNotifier()
  private let receiptQueue = RecordingDeliveredReceiptQueue()
  private let pendingFrames = RecordingPendingGroupFrames()
  private let conversationsByDid = StubTable<Conversation?>()
  private let logSink = RecordingLogSink()
  private let handler: IncomingAttachmentMessageHandler

  init() {
    let conversationsByDid = conversationsByDid
    messageRepository.stub { stubs in
      stubs.findConversationByParticipantDid = { conversationsByDid.answer($0) ?? nil }
    }
    handler = IncomingAttachmentMessageHandler(
      messageRepository: messageRepository,
      groupRepository: groupRepository,
      incomingAttachments: incomingAttachments,
      transfers: transfers,
      incomingNotifier: incomingNotifier,
      receipts: receiptQueue,
      pendingFrames: pendingFrames,
      clock: ManualClock(wall: Date(timeIntervalSince1970: TimeInterval(Self.now) / 1_000)),
      log: logSink.log(.attachments))
  }

  @Test("should ignore any other type")
  func otherType() async throws {
    // When
    try await handler.handleMessage(
      descriptor(type: "https://example.org/protocols/basic/1.0/message"))
    try await handler.handleMessage(
      descriptor(type: "https://didcomm.org/navia-media/1.0/fetch-status"))

    // Then
    expectNoInteractions()
  }

  @Test("should drop an id outside whistles-protocol section 2 before any lookup")
  func malformedId() async throws {
    // When
    try await handler.handleMessage(descriptor(id: "has space"))
    try await handler.handleMessage(descriptor(id: ""))

    // Then
    expectNoInteractions()
  }

  @Test(
    "should write nothing and notify nobody for a descriptor already stored, replay or redelivery")
  func duplicate() async throws {
    // Given - a redelivery of a message already stored under its sender and wire id
    givenPairwise(Self.peerDid, direct())
    let stored = stored()
    messageRepository.stub {
      $0.findMessage = { $0 == Self.peerDid && $1 == Self.messageId ? stored : nil }
    }

    // When
    try await handler.handleMessage(descriptor())

    // Then - no second row and no notification
    #expect(incomingAttachments.calls.isEmpty)
    #expect(incomingNotifier.kinds.isEmpty)
  }

  @Test("should queue the receipt of a descriptor of a linked device for that device")
  func receiptGoesToTheSendingDevice() async throws {
    givenPairwise(Self.peerDid, direct())
    let stored = stored()
    messageRepository.stub { $0.findMessage = { _, _ in stored } }

    try await handler.handleMessage(descriptor(via: "did:peer:2.EzPeerPhone"))

    #expect(
      receipts == [
        .init(
          conversationId: Self.directId, senderDid: "did:peer:2.EzPeerPhone", id: Self.messageId)
      ])
  }

  @Test(
    "should queue the receipt and send the download record again for a descriptor already stored")
  func replayedSendsReceiptAndEnqueues() async throws {
    // Given - the first run died after the rows, before its receipt
    givenPairwise(Self.peerDid, direct())
    let stored = stored()
    messageRepository.stub { $0.findMessage = { _, _ in stored } }

    // When
    try await handler.handleMessage(descriptor())

    // Then - the wire id goes back to the sender, the local id to the downloads
    #expect(
      receipts == [
        .init(conversationId: Self.directId, senderDid: Self.peerDid, id: Self.messageId)
      ])
    #expect(transfers.calls == [.onDescriptorStored(messageId: stored.id)])
  }

  @Test("should find a descriptor by its sender: another sender's id is a new message")
  func sameIdFromAnotherSender() async throws {
    // Given - the id is stored for the peer only
    givenPairwise(Self.peerDid, direct())
    givenPairwise("did:peer:2.EzOtherPeer", direct())
    let stored = stored()
    messageRepository.stub {
      $0.findMessage = { $0 == Self.peerDid && $1 == Self.messageId ? stored : nil }
    }

    // When
    try await handler.handleMessage(descriptor(from: "did:peer:2.EzOtherPeer"))

    // Then - a row of its own, under a local id that is not the wire id
    let call = try #require(storedDescriptorCalls.first)
    #expect(call.wireId == Self.messageId)
    #expect(call.messageId != Self.messageId)
    #expect(call.senderDid == "did:peer:2.EzOtherPeer")
  }

  @Test("should store nothing from a DID no conversation knows")
  func unknownDid() async throws {
    // When
    try await handler.handleMessage(descriptor(from: "did:peer:2.EzStranger"))

    // Then
    #expect(incomingAttachments.calls.isEmpty)
    #expect(transfers.calls.isEmpty)
    #expect(incomingNotifier.kinds.isEmpty)
    #expect(receipts.isEmpty)
    #expect(pendingFrames.held.map(\.from) == ["did:peer:2.EzStranger"])
  }

  @Test("should drop a frame that claims to come from our own DID")
  func ourOwnDid() async throws {
    // Given
    givenPairwise(Self.ourDid, direct())

    // When
    try await handler.handleMessage(descriptor(from: Self.ourDid))

    // Then
    #expect(incomingAttachments.calls.isEmpty)
    #expect(transfers.calls.isEmpty)
    #expect(incomingNotifier.kinds.isEmpty)
  }

  @Test("should stamp a descriptor with the time the mediator took it, held to now")
  func stampsMediatorTime() async throws {
    // Given
    givenPairwise(Self.peerDid, direct())
    incomingAttachments.stub { $0.storeDescriptor = { _, _, _, _, _, _, _ in .stored } }

    // When
    try await handler.handleMessage(descriptor(receivedAt: Self.now - 5_000))
    try await handler.handleMessage(descriptor(id: "m-2", receivedAt: Self.now + 5_000))

    // Then
    let stamps = storedDescriptorCalls
    #expect(stamps.map(\.wireId) == [Self.messageId, "m-2"])
    #expect(stamps.map(\.receivedAt) == [Self.now - 5_000, Self.now])
  }

  @Test("should store, notify, send the receipt and then enqueue, in that order")
  func order() async throws {
    // Given
    givenPairwise(Self.peerDid, direct())
    let timeline = Timeline()
    let incomingNotifier = incomingNotifier
    incomingAttachments.stub { stubs in
      stubs.storeDescriptor = { _, _, _, _, _, _, _ in
        timeline.record("store, notified \(incomingNotifier.kinds.count)")
        return .stored
      }
    }
    receiptQueue.onEnqueue { _ in
      timeline.record("receipt, notified \(incomingNotifier.kinds.count)")
    }
    transfers.stub { $0.onDescriptorStored = { _ in timeline.record("enqueue") } }

    // When
    try await handler.handleMessage(descriptor())

    // Then
    #expect(timeline.events == ["store, notified 0", "receipt, notified 1", "enqueue"])
    let stored = try #require(storedDescriptorCalls.first)
    #expect(storedDescriptorCalls.count == 1)
    #expect(stored.conversation == direct())
    #expect(stored.wireId == Self.messageId)
    #expect(stored.senderDid == Self.peerDid)
    #expect(stored.body.serialized() == (try JSONObject(parsing: Self.body)).serialized())
    #expect(stored.bodyBytes == Int(Self.bodyBytes))
    #expect(stored.receivedAt == Self.now)
    #expect(incomingNotifier.kinds == [.chat])
    // The receipt names the wire id; the downloads name the row's own local id
    #expect(
      receipts == [
        .init(conversationId: Self.directId, senderDid: Self.peerDid, id: Self.messageId)
      ])
    #expect(transfers.calls == [.onDescriptorStored(messageId: stored.messageId)])
  }

  @Test("should hand the repository the body as it arrived and the size the pipeline measured")
  func bodyAsItArrived() async throws {
    // Given
    givenPairwise(Self.peerDid, direct())

    // When
    try await handler.handleMessage(descriptor(bodyBytes: 60_001))

    // Then
    let call = try #require(storedDescriptorCalls.first)
    #expect(call.bodyBytes == 60_001)
    #expect(call.body.serialized() == (try JSONObject(parsing: Self.body)).serialized())
  }

  @Test("should drop a descriptor with no measured size, which only a raw frame lacks")
  func noMeasuredSize() async throws {
    // Given
    givenPairwise(Self.peerDid, direct())

    // When
    try await handler.handleMessage(descriptor(bodyBytes: nil))

    // Then
    #expect(incomingAttachments.calls.isEmpty)
    #expect(transfers.calls.isEmpty)
    #expect(incomingNotifier.kinds.isEmpty)
    #expect(receipts.isEmpty)
    #expect(handler.invalidDescriptorsDropped == 1)
  }

  @Test("should drop a descriptor whose body is not an object")
  func bodyNotAnObject() async throws {
    // Given
    givenPairwise(Self.peerDid, direct())

    // When
    try await handler.handleMessage(descriptor(body: "not an object"))
    try await handler.handleMessage(descriptor(id: "second", body: [1]))

    // Then
    #expect(incomingAttachments.calls.isEmpty)
    #expect(transfers.calls.isEmpty)
    #expect(incomingNotifier.kinds.isEmpty)
    #expect(handler.invalidDescriptorsDropped == 2)
  }

  @Test(
    "should queue no receipt, notify nobody and enqueue nothing for a descriptor that fails validation"
  )
  func failsValidation() async throws {
    // Given
    givenPairwise(Self.peerDid, direct())
    incomingAttachments.stub { $0.storeDescriptor = { _, _, _, _, _, _, _ in .invalid } }

    // When
    try await handler.handleMessage(descriptor())

    // Then - dropped, counted, and logged with a fixed line
    #expect(receipts.isEmpty)
    #expect(transfers.calls.isEmpty)
    #expect(incomingNotifier.kinds.isEmpty)
    #expect(handler.invalidDescriptorsDropped == 1)
    let lines = logSink.messages
    #expect(lines.contains("Invalid attachment descriptor dropped"), "\(lines)")
    #expect(
      !lines.contains { $0.contains(Self.messageId) || $0.contains(Self.peerDid) },
      "no identifier in the line")
  }

  @Test("should queue no second receipt when the repository finds the id already stored")
  func duplicateInTheTransaction() async throws {
    // Given - a duplicate the lookup missed, caught inside the transaction
    givenPairwise(Self.peerDid, direct())
    incomingAttachments.stub { $0.storeDescriptor = { _, _, _, _, _, _, _ in .duplicate } }

    // When
    try await handler.handleMessage(descriptor())

    // Then
    #expect(receipts.isEmpty)
    #expect(transfers.calls.isEmpty)
    #expect(incomingNotifier.kinds.isEmpty)
  }

  @Test(
    "should queue no receipt, notify nothing and start no download for a descriptor with a tombstone"
  )
  func tombstoned() async throws {
    // Given - this device let the message expire, and its tombstone still gates
    givenPairwise(Self.peerDid, direct())
    incomingAttachments.stub { $0.storeDescriptor = { _, _, _, _, _, _, _ in .tombstoned } }

    // When
    try await handler.handleMessage(descriptor())

    // Then
    #expect(receipts.isEmpty)
    #expect(transfers.calls.isEmpty)
    #expect(incomingNotifier.kinds.isEmpty)
    #expect(logSink.messages(at: .debug).contains("Descriptor with a tombstone dropped"))
  }

  @Test(
    "should store an organisation's descriptor in a whistle thread, notify it as a whistle and enqueue it"
  )
  func whistleThread() async throws {
    // Given - the thread DID resolves once the accept has bound it
    givenPairwise(Self.threadDid, whistle())

    // When
    try await handler.handleMessage(descriptor(from: Self.threadDid))

    // Then - the policy, not the handler, keeps a whistle download to a tap
    #expect(storedDescriptors.map(\.conversation) == [whistle()])
    #expect(storedDescriptors.map(\.senderDid) == [Self.threadDid])
    #expect(incomingNotifier.kinds == [.whistle])
    #expect(
      receipts == [
        .init(conversationId: Self.whistleId, senderDid: Self.threadDid, id: Self.messageId)
      ])
    #expect(
      transfers.calls == [
        .onDescriptorStored(messageId: try #require(storedDescriptorCalls.first).messageId)
      ])
  }

  @Test("should notify a descriptor in a hidden whistle thread as a chat, never as a whistle")
  func hiddenWhistleThread() async throws {
    // Given
    var hidden = whistle()
    hidden.isHidden = true
    givenPairwise(Self.threadDid, hidden)

    // When
    try await handler.handleMessage(descriptor(from: Self.threadDid))

    // Then
    #expect(incomingNotifier.kinds == [.chat])
  }

  @Test("should file a group member's descriptor in the group its member DID belongs to")
  func groupMember() async throws {
    // Given
    let group = group()
    groupRepository.stub { stubs in
      stubs.findGroupIdByMemberDid = { $0 == Self.memberDid ? Self.groupId : nil }
      stubs.getOurGroupDid = { $0 == Self.groupId ? Self.ourGroupDid : nil }
    }
    messageRepository.stub { stubs in
      stubs.getConversationById = { $0 == Self.groupId ? group : nil }
    }

    // When
    try await handler.handleMessage(descriptor(from: Self.memberDid))

    // Then
    #expect(storedDescriptors.map(\.conversation) == [group])
    #expect(storedDescriptors.map(\.senderDid) == [Self.memberDid])
    #expect(
      receipts == [
        .init(conversationId: Self.groupId, senderDid: Self.memberDid, id: Self.messageId)
      ])
  }

  @Test("should notify nobody for a muted conversation and still send the receipt")
  func muted() async throws {
    // Given
    var muted = direct()
    muted.mutedUntil = .max
    givenPairwise(Self.peerDid, muted)

    // When
    try await handler.handleMessage(descriptor())

    // Then
    #expect(incomingNotifier.kinds.isEmpty)
    #expect(
      receipts == [
        .init(conversationId: Self.directId, senderDid: Self.peerDid, id: Self.messageId)
      ])
    #expect(
      transfers.calls == [
        .onDescriptorStored(messageId: try #require(storedDescriptorCalls.first).messageId)
      ])
  }

  @Test("should store a descriptor handed over late and notify nobody of it")
  func lateNotifiesNobody() async throws {
    givenPairwise(Self.peerDid, direct())
    var late = try JSONObject(parsing: descriptor())
    late.put(InboundMessageJson.fieldLate, true)

    try await handler.handleMessage(try #require(late.serialized()))

    #expect(incomingNotifier.kinds.isEmpty)
    #expect(storedDescriptorCalls.count == 1)
  }

  @Test("should queue no receipt and rethrow when storing fails, so the journal keeps the frame")
  func storingFailsKeepsTheFrame() async throws {
    // Given
    givenPairwise(Self.peerDid, direct())
    incomingAttachments.stub {
      $0.storeDescriptor = { _, _, _, _, _, _, _ in throw TestFailure("disk") }
    }

    // When / Then
    await #expect(throws: TestFailure.self) { try await handler.handleMessage(descriptor()) }
    #expect(receipts.isEmpty)
    #expect(transfers.calls.isEmpty)
    #expect(logSink.messages(at: .error) == ["Exception while handling a descriptor: TestFailure"])
  }

  @Test("should settle a frame that is not JSON, which no retry can read")
  func unreadableIsSettled() async throws {
    // When
    try await handler.handleMessage("{not json")

    // Then
    expectNoInteractions()
    #expect(logSink.messages(at: .error).isEmpty)
  }

  @Test("should let a cancellation through")
  func cancellationThrough() async {
    // Given
    givenPairwise(Self.peerDid, direct())
    incomingAttachments.stub {
      $0.storeDescriptor = { _, _, _, _, _, _, _ in throw CancellationError() }
    }

    // When / Then
    await #expect(throws: CancellationError.self) {
      try await handler.handleMessage(descriptor())
    }
  }

  // MARK: Fixtures

  private struct StoredDescriptor {
    let conversation: Conversation
    let messageId: String
    let wireId: String
    let senderDid: String
    let body: JSONObject
    let bodyBytes: Int
    let receivedAt: Int64
  }

  /// Every `storeDescriptor` call, with the local id the handler minted for the row.
  private var storedDescriptorCalls: [StoredDescriptor] {
    incomingAttachments.calls.compactMap { call in
      guard
        case .storeDescriptor(
          let conversation, let messageId, let wireId, let senderDid, let body, let bodyBytes,
          let receivedAt) = call
      else { return nil }
      return StoredDescriptor(
        conversation: conversation, messageId: messageId, wireId: wireId, senderDid: senderDid,
        body: body, bodyBytes: bodyBytes, receivedAt: receivedAt)
    }
  }

  private var storedDescriptors: [StoredDescriptor] { storedDescriptorCalls }

  private var receipts: [RecordingDeliveredReceiptQueue.Receipt] { receiptQueue.receipts }

  private func expectNoInteractions(sourceLocation: SourceLocation = #_sourceLocation) {
    #expect(messageRepository.calls.isEmpty, sourceLocation: sourceLocation)
    #expect(groupRepository.calls.isEmpty, sourceLocation: sourceLocation)
    #expect(incomingAttachments.calls.isEmpty, sourceLocation: sourceLocation)
    #expect(transfers.calls.isEmpty, sourceLocation: sourceLocation)
    #expect(incomingNotifier.kinds.isEmpty, sourceLocation: sourceLocation)
  }

  private func givenPairwise(_ did: String, _ conversation: Conversation) {
    conversationsByDid.set(did, conversation)
  }

  private func stored() -> Message {
    Message(
      id: Self.messageId, conversationId: Self.directId, senderId: Self.peerDid, content: "",
      timestamp: 1, status: .delivered, type: .image)
  }

  private func descriptor(
    type: String = Self.type,
    id: String = Self.messageId,
    from: String = Self.peerDid,
    body: JSONValue? = nil,
    bodyBytes: Int64? = Self.bodyBytes,
    receivedAt: Int64? = nil,
    via: String? = nil
  ) -> String {
    var json = JSONObject()
    json.put("id", id)
    json.put("type", type)
    json.put("from", from)
    if let via { json.put("via", via) }
    json.put("to", JSONArray([Self.ourDid]))
    json["body"] = body ?? (try? JSONObject(parsing: Self.body)).map(JSONValue.object)
    if let bodyBytes { json.put(InboundBodySize.fieldBodyBytes, bodyBytes) }
    if let receivedAt { json.put(InboundReceivedAt.fieldReceivedAt, receivedAt) }
    return json.serialized() ?? ""
  }

  private func direct() -> Conversation {
    conversation(Self.directId, .direct, Self.ourDid, Self.peerDid)
  }

  private func whistle() -> Conversation {
    conversation(Self.whistleId, .whistle, "did:peer:2.EzOurWhistleDid", Self.threadDid)
  }

  private func group() -> Conversation {
    conversation(Self.groupId, .group, Self.ourGroupDid, Self.memberDid)
  }

  private func conversation(
    _ id: String, _ type: ConversationType, _ ourDid: String, _ peerDid: String
  ) -> Conversation {
    Conversation(
      id: id, name: nil,
      participants: [
        Participant(
          userId: ourDid, displayName: "Me", avatarUrl: nil, role: .member, joinedAt: 0,
          isCurrentUser: true),
        Participant(
          userId: peerDid, displayName: "Peer", avatarUrl: nil, role: .member, joinedAt: 0,
          isCurrentUser: false),
      ],
      lastMessage: nil, unreadCount: 0, isPinned: false, createdAt: 0,
      updatedAt: 0, type: type, status: .active, avatarUrl: nil)
  }
}
