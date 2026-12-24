import NyxFoundation
import NyxLogicTestSupport
import Testing

@testable import NyxDomain

/// How `SearchMessagesUseCase` tells our own messages apart: nyx-android's
/// `SearchMessagesUseCaseTest`.
///
/// A message we sent carries, as its senderId, the DID we use in that conversation, and our own
/// `Participant` carries the same DID with `isCurrentUser` set. That participant is the only
/// reliable marker: the app has no stable user id to compare against.
///
/// A group message from a member who left is named by the member's row: they are no longer one of
/// the conversation's participants.
///
/// Also pins that the search emits once, so a reader that stops at its first list has read all of
/// it. Android pins this as exception transparency: a collector's exception comes back unchanged
/// after one emission. A Swift stream cannot see its reader's errors, so the port pins the single
/// emission the same test reads.
@Suite(.timeLimit(.minutes(1)))
struct SearchMessagesUseCaseTests {
  private static let query = "hello"
  private static let conversationId = "conversation-1"
  private static let myDid = "did:peer:me"
  private static let theirDid = "did:peer:them"
  private static let groupId = "group-1"
  private static let carolDid = "did:key:zCarol"
  private static let collectorFailure = "collector failed"

  private let messageRepository = FakeMessageRepository()
  private let groupRepository = FakeGroupRepository()
  private let useCase: SearchMessagesUseCase

  init() {
    useCase = SearchMessagesUseCase(
      messageRepository: messageRepository, groupRepository: groupRepository)
  }

  /// The one list the search emits: Kotlin's `Flow.single()`.
  private func single(_ params: SearchMessagesUseCase.Params) async throws
    -> [MessageSearchResult]
  {
    var emissions: [[MessageSearchResult]] = []
    for try await results in useCase(params) { emissions.append(results) }
    try #require(emissions.count == 1)
    return emissions[0]
  }

  private func stubSearch(_ messages: Message...) {
    stubSearch(messages, conversations: [directConversation()])
  }

  private func stubSearch(_ messages: [Message], conversations: [Conversation]) {
    messageRepository.stub { stubs in
      stubs.searchMessages = { $0 == Self.query ? messages : [] }
      stubs.getConversationById = { id in conversations.first { $0.id == id } }
    }
  }

  private func givenLeftMemberNames(_ names: [String: [String: String]]) {
    groupRepository.stub { stubs in stubs.getLeftMemberNames = { TestStreams.of(names) } }
  }

  private var leftMemberNamesRead: Bool {
    groupRepository.calls.contains(.getLeftMemberNames)
  }

  @Test("own message is flagged through the current-user participant")
  func ownMessage() async throws {
    stubSearch(message(id: "m1", senderId: Self.myDid))

    let results = try await single(.init(query: Self.query))

    try #require(results.count == 1)
    #expect(results[0].isFromCurrentUser)
    #expect(results[0].senderName == "Me")
  }

  @Test("message from the other participant is not flagged")
  func theirMessage() async throws {
    stubSearch(message(id: "m1", senderId: Self.theirDid))

    let results = try await single(.init(query: Self.query))

    try #require(results.count == 1)
    #expect(!results[0].isFromCurrentUser)
    #expect(results[0].senderName == "Them")
  }

  @Test("sender missing from the participants is not flagged")
  func strangerMessage() async throws {
    stubSearch(message(id: "m1", senderId: "did:peer:stranger"))

    let results = try await single(.init(query: Self.query))

    try #require(results.count == 1)
    #expect(!results[0].isFromCurrentUser)
    #expect(results[0].senderName == "Unknown")
    #expect(!leftMemberNamesRead)
  }

  @Test("a message of a hidden conversation is never a result, whatever the query or the filter")
  func hiddenConversation() async throws {
    // Given - the match is found by id, which finds hidden rows too
    var hidden = directConversation()
    hidden.isHidden = true
    stubSearch([message(id: "m1", senderId: Self.theirDid)], conversations: [hidden])

    // When
    let all = try await single(.init(query: Self.query))
    let direct = try await single(.init(query: Self.query, conversationType: .direct))

    // Then
    #expect(all.isEmpty)
    #expect(direct.isEmpty)
  }

  @Test("the note to self is found by an unscoped and by a direct search, not by a group one")
  func noteToSelfScopes() async throws {
    var note = directConversation()
    note.type = .noteToSelf
    stubSearch([message(id: "m1", senderId: Self.myDid)], conversations: [note])

    #expect(try await single(.init(query: Self.query)).count == 1)
    #expect(try await single(.init(query: Self.query, conversationType: .direct)).count == 1)
    #expect(try await single(.init(query: Self.query, conversationType: .group)).isEmpty)
  }

  @Test("group message from a member who left keeps the member's name")
  func leftMember() async throws {
    // Carol's message in a group she has since left, so she is no participant any more.
    stubSearch(
      [message(id: "m1", senderId: Self.carolDid, conversationId: Self.groupId)],
      conversations: [groupConversation()])
    givenLeftMemberNames([Self.groupId: [Self.carolDid: "Carol"]])

    let results = try await single(.init(query: Self.query))

    try #require(results.count == 1)
    #expect(results[0].senderName == "Carol")
    #expect(!results[0].isFromCurrentUser)
  }

  @Test("a group sender with a nickname is shown by it")
  func nicknamedSender() async throws {
    stubSearch(
      [message(id: "m1", senderId: Self.carolDid, conversationId: Self.groupId)],
      conversations: [groupConversation()])
    givenLeftMemberNames([Self.groupId: [Self.carolDid: "Carol"]])
    groupRepository.stub { stubs in stubs.getMemberNicknames = { [Self.carolDid: "Sis"] } }

    #expect(try await single(.init(query: Self.query)).map(\.senderName) == ["Sis"])
  }

  @Test("group sender nobody knows is still unknown")
  func unknownGroupSender() async throws {
    // A sender who is neither a participant nor a member who left this group.
    stubSearch(
      [message(id: "m1", senderId: Self.carolDid, conversationId: Self.groupId)],
      conversations: [groupConversation()])
    givenLeftMemberNames(["another-group": [Self.carolDid: "Carol"]])

    let results = try await single(.init(query: Self.query))

    try #require(results.count == 1)
    #expect(results[0].senderName == "Unknown")
  }

  @Test("a search that fails fails the stream instead of answering with no results")
  func searchFailure() async {
    messageRepository.stub { stubs in
      stubs.searchMessages = { _ in throw TestFailure("store unreadable") }
    }

    await #expect(throws: TestFailure("store unreadable")) {
      _ = try await single(.init(query: Self.query))
    }
  }

  @Test("an exception thrown by the collector propagates instead of being swallowed")
  func collectorFailure() async {
    stubSearch(message(id: "m1", senderId: Self.myDid))
    var emissions: [[MessageSearchResult]] = []

    // The reader fails on the first result.
    let thrown: (any Error)?
    do {
      for try await results in useCase(.init(query: Self.query)) {
        emissions.append(results)
        throw TestFailure(Self.collectorFailure)
      }
      thrown = nil
    } catch {
      thrown = error
    }

    // The reader's own error comes back, after a single emission.
    #expect(thrown as? TestFailure == TestFailure(Self.collectorFailure))
    #expect(emissions.count == 1)
  }

  private func message(
    id: String, senderId: String, conversationId: String = Self.conversationId
  ) -> Message {
    Message(
      id: id, conversationId: conversationId, senderId: senderId, content: "hello there",
      timestamp: 1_000, status: .sent, type: .text)
  }

  private func directConversation() -> Conversation {
    Conversation(
      id: Self.conversationId, name: nil,
      participants: [
        participant(userId: Self.myDid, displayName: "Me", isCurrentUser: true),
        participant(userId: Self.theirDid, displayName: "Them", isCurrentUser: false),
      ],
      lastMessage: nil, unreadCount: 0, isPinned: false, createdAt: 0, updatedAt: 0,
      type: .direct, status: .active, avatarUrl: nil)
  }

  private func groupConversation() -> Conversation {
    var group = directConversation()
    group.id = Self.groupId
    group.name = "Projekat"
    group.type = .group
    return group
  }

  private func participant(userId: String, displayName: String, isCurrentUser: Bool)
    -> Participant
  {
    Participant(
      userId: userId, displayName: displayName, avatarUrl: nil, role: .member, joinedAt: 0,
      isCurrentUser: isCurrentUser)
  }
}
