import NyxFoundation
import NyxLogicTestSupport
import NyxProtocol
import Testing

@testable import NyxDomain

/// `IncomingFetchStatusHandler` against `docs/protocols/attachments.md`, "`delivered` and
/// `fetch-status`": a `fetch-status` is applied only in a whistle thread, from that thread's DID,
/// naming a message this device sent there, under the rules of a receipt. Anything else, a direct
/// or group conversation's included, is dropped; unknown ids and indices are ignored, repeats
/// change nothing, and it gets no receipt. nyx-android's `IncomingFetchStatusHandlerTest`; the body
/// rules are `FetchStatusBody`'s (`FetchStatusBodyTests`), applied here through the handler.
@Suite(.timeLimit(.minutes(1)))
struct IncomingFetchStatusHandlerTests {
  private static let type = "https://didcomm.org/navia-media/1.0/fetch-status"
  /// The wire id of the message this device sent, which the gateway names.
  private static let sentId = "828bf428-6dd5-4a16-9028-812b700303b2"
  /// The same message's local row id, which the repository moves items by.
  private static let sentRowId = "local-row-1"
  private static let whistleId = "whistle-1"
  private static let directId = "direct-1"
  private static let ourWhistleDid = "did:peer:2.EzOurWhistleDid"
  private static let threadDid = "did:peer:2.EzOrganisationThreadDid"
  private static let ourDid = "did:peer:2.EzOurPairwiseDid"
  private static let peerDid = "did:peer:2.EzPeerPairwiseDid"
  private static let memberDid = "did:peer:2.EzMemberGroupDid"

  private let messageRepository = FakeMessageRepository()
  private let incomingAttachments = FakeIncomingAttachmentRepository()
  private let conversationsByDid = StubTable<Conversation?>()
  private let messages = StubTable<Message?>()
  private let logSink = RecordingLogSink()
  private let handler: IncomingFetchStatusHandler

  init() {
    let conversationsByDid = conversationsByDid
    let messages = messages
    messageRepository.stub { stubs in
      stubs.findConversationByParticipantDid = { conversationsByDid.answer($0) ?? nil }
      stubs.findMessage = { sender, wireId in
        guard let message = messages.answer(wireId) ?? nil, message.wireSenderId == sender else {
          return nil
        }
        return message
      }
    }
    handler = IncomingFetchStatusHandler(
      messageRepository: messageRepository,
      incomingAttachments: incomingAttachments,
      log: logSink.log(.attachments))
  }

  @Test("should apply each item's status to a message this device sent in the thread")
  func appliesEachStatus() async throws {
    // Given
    givenThread()
    givenOurs(Self.sentId, Self.whistleId, Self.ourWhistleDid)

    // When
    try await handler.handleMessage(
      fetchStatus(items: [(0, "fetched"), (1, "refused"), (2, "expired"), (3, "corrupt")]))

    // Then
    #expect(
      incomingAttachments.calls == [
        .applyFetchStatus(
          messageId: Self.sentRowId, items: [0: .fetched, 1: .refused, 2: .expired, 3: .corrupt])
      ])
    // and no receipt, ever
    #expect(receipts.isEmpty)
  }

  @Test("should ignore any other type")
  func otherType() async throws {
    // When
    try await handler.handleMessage(
      fetchStatus(type: "https://didcomm.org/navia-media/1.0/attachment"))

    // Then
    #expect(messageRepository.calls.isEmpty)
    #expect(incomingAttachments.calls.isEmpty)
  }

  @Test("should drop a fetch-status in a direct conversation")
  func directConversation() async throws {
    // Given - a contact's pairwise DID
    conversationsByDid.set(
      Self.peerDid, conversation(Self.directId, .direct, Self.ourDid, Self.peerDid))
    givenOurs(Self.sentId, Self.directId, Self.ourDid)

    // When
    try await handler.handleMessage(fetchStatus(from: Self.peerDid))

    // Then
    #expect(incomingAttachments.calls.isEmpty)
  }

  @Test("should drop a fetch-status from a DID no whistle thread has, a group member's included")
  func unknownDid() async throws {
    // Given - the pairwise lookup finds nothing, and the member table is never asked
    conversationsByDid.set(Self.memberDid, nil)

    // When
    try await handler.handleMessage(fetchStatus(from: Self.memberDid))

    // Then
    #expect(incomingAttachments.calls.isEmpty)
  }

  @Test("should drop a fetch-status that claims to come from our own whistle DID")
  func ourOwnDid() async throws {
    // Given
    conversationsByDid.set(Self.ourWhistleDid, thread())
    givenOurs(Self.sentId, Self.whistleId, Self.ourWhistleDid)

    // When
    try await handler.handleMessage(fetchStatus(from: Self.ourWhistleDid))

    // Then
    #expect(incomingAttachments.calls.isEmpty)
  }

  @Test("should ignore an unknown message id")
  func unknownMessageId() async throws {
    // Given
    givenThread()
    messages.set(Self.sentId, nil)

    // When
    try await handler.handleMessage(fetchStatus())

    // Then
    #expect(incomingAttachments.calls.isEmpty)
  }

  @Test("should ignore a message of another conversation")
  func otherConversation() async throws {
    // Given - the id names our message in a direct chat
    givenThread()
    givenOurs(Self.sentId, Self.directId, Self.ourWhistleDid)

    // When
    try await handler.handleMessage(fetchStatus())

    // Then
    #expect(incomingAttachments.calls.isEmpty)
  }

  @Test("should ignore a message this device did not send")
  func notOurs() async throws {
    // Given - the organisation's own message in the thread
    givenThread()
    givenOurs(Self.sentId, Self.whistleId, Self.threadDid)

    // When
    try await handler.handleMessage(fetchStatus())

    // Then
    #expect(incomingAttachments.calls.isEmpty)
  }

  @Test("should ignore malformed and unknown entries and keep the rest")
  func malformedEntries() async throws {
    // Given
    givenThread()
    givenOurs(Self.sentId, Self.whistleId, Self.ourWhistleDid)
    let items: JSONValue = [
      ["index": 0, "status": "fetched"],
      ["index": -1, "status": "fetched"],
      ["index": 1, "status": "lost"],
      ["index": "2", "status": "fetched"],
      ["index": .double(3.5), "status": "fetched"],
      ["index": 9, "status": "refused"],
      ["index": 10, "status": "refused"],
      "not an object",
      ["index": 0, "status": "corrupt"],
    ]

    // When
    try await handler.handleMessage(
      fetchStatus(body: ["message": .string(Self.sentId), "items": items]))

    // Then - no descriptor has an item past index 9; an index within that the message has no item
    // at is the repository's to ignore; the first entry for an index wins
    #expect(
      incomingAttachments.calls == [
        .applyFetchStatus(messageId: Self.sentRowId, items: [0: .fetched, 9: .refused])
      ])
  }

  @Test("should drop a body with no usable message id or items")
  func unusableBody() async throws {
    // Given
    givenThread()

    // When
    try await handler.handleMessage(fetchStatus(body: ["message": "has space", "items": []]))
    try await handler.handleMessage(fetchStatus(body: ["items": []]))
    try await handler.handleMessage(fetchStatus(body: ["message": .string(Self.sentId)]))
    try await handler.handleMessage(fetchStatus(body: "text"))

    // Then
    #expect(incomingAttachments.calls.isEmpty)
  }

  @Test("should apply a repeat the same way, which the repository leaves unchanged")
  func repeatedReport() async throws {
    // Given
    givenThread()
    givenOurs(Self.sentId, Self.whistleId, Self.ourWhistleDid)
    let moved = Replies(1, 0)
    incomingAttachments.stub { $0.applyFetchStatus = { _, _ in moved.next() } }

    // When - the same report twice, under two ids
    try await handler.handleMessage(fetchStatus(id: "status-1"))
    try await handler.handleMessage(fetchStatus(id: "status-2"))

    // Then - asked twice, and no receipt either time
    let applied = FakeIncomingAttachmentRepository.Call.applyFetchStatus(
      messageId: Self.sentRowId, items: [0: .fetched])
    #expect(incomingAttachments.calls == [applied, applied])
    #expect(receipts.isEmpty)
  }

  // MARK: iOS additions

  @Test("should log a failure by its type only and rethrow it, so the journal keeps the frame")
  func failureLoggedByType() async throws {
    givenThread()
    givenOurs(Self.sentId, Self.whistleId, Self.ourWhistleDid)
    incomingAttachments.stub {
      $0.applyFetchStatus = { _, _ in throw TestFailure("message \(Self.sentId) is locked") }
    }

    await #expect(throws: TestFailure.self) { try await handler.handleMessage(fetchStatus()) }

    #expect(
      logSink.messages(at: .error) == ["Exception while handling a fetch status: TestFailure"])
  }

  @Test("should name the message by its wire id and our DID, never by an inbound row with that id")
  func inboundRowWithTheSameIdIsNotOurs() async throws {
    // Given - the id is held by a message the organisation sent, not by one of ours
    givenThread()
    messages.set(
      Self.sentId,
      Message(
        id: "inbound-row", conversationId: Self.whistleId, senderId: Self.threadDid, content: "",
        timestamp: 1, status: .delivered, type: .image, wireId: Self.sentId))

    // When
    try await handler.handleMessage(fetchStatus())

    // Then
    #expect(incomingAttachments.calls.isEmpty)
  }

  // MARK: Fixtures

  private var receipts: [FakeMessageRepository.Call] {
    messageRepository.calls.filter { call in
      if case .sendDeliveredReceipt = call { true } else { false }
    }
  }

  private func givenThread() {
    conversationsByDid.set(Self.threadDid, thread())
  }

  private func givenOurs(_ messageId: String, _ conversationId: String, _ senderId: String) {
    messages.set(
      messageId,
      Message(
        id: Self.sentRowId, conversationId: conversationId, senderId: senderId, content: "",
        timestamp: 1, status: .delivered, type: .image, wireId: messageId))
  }

  private func fetchStatus(
    type: String = Self.type,
    id: String = "c931c079-0ffd-4efd-888f-e26a25d06957",
    from: String = Self.threadDid,
    items: [(Int64, String)] = [(0, "fetched")],
    body: JSONValue? = nil
  ) -> String {
    let entries = JSONArray(
      items.map { index, status in ["index": .integer(index), "status": .string(status)] })
    var json = JSONObject()
    json.put("id", id)
    json.put("type", type)
    json.put("from", from)
    json.put("to", JSONArray([Self.ourWhistleDid]))
    json["body"] = body ?? ["message": .string(Self.sentId), "items": .array(entries)]
    return json.serialized() ?? ""
  }

  private func thread() -> Conversation {
    conversation(Self.whistleId, .whistle, Self.ourWhistleDid, Self.threadDid)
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
          userId: peerDid, displayName: "Organisation", avatarUrl: nil, role: .member, joinedAt: 0,
          isCurrentUser: false),
      ],
      lastMessage: nil, unreadCount: 0, isPinned: false, createdAt: 0,
      updatedAt: 0, type: type, status: .active, avatarUrl: nil)
  }
}
