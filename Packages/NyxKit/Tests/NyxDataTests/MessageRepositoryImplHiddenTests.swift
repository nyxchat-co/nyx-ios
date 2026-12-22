import NyxDomain
import NyxPersistence
import NyxTestSupport
import Testing

@testable import NyxData

/// The hidden chats and the bulk flags over the real tables: nyx-android's
/// `MessageRepositoryImplHiddenTest`. A hidden conversation is in no list but its own, and the bulk
/// writes reach exactly the ids they are given.
@Suite(.timeLimit(.minutes(1)))
struct MessageRepositoryImplHiddenTests {
  private static let me = Participant(
    userId: "did:key:zMe", displayName: "Me", avatarUrl: nil, role: .member, joinedAt: 0,
    isCurrentUser: true)
  private static let ana = Participant(
    userId: "did:key:zAna", displayName: "Ana", avatarUrl: nil, role: .member, joinedAt: 0,
    isCurrentUser: false)

  private let harness: MessageHarness

  init() throws {
    harness = try MessageHarness()
  }

  private var repository: MessageRepositoryImpl { harness.repository }

  private func given(_ rows: ConversationRecord...) async throws {
    try await harness.db.conversations.insertConversations(rows)
  }

  private func row(
    _ id: String, type: ConversationType = .direct, status: ConversationStatus = .active,
    unread: Int = 0, timestamp: Int64 = 1, isMuted: Bool = false, isHidden: Bool = false,
    markedUnread: Bool = false
  ) -> ConversationRecord {
    conversationRecord(
      id: id, type: type, status: status, name: id, participants: [Self.me, Self.ana],
      unreadCount: unread, timestamp: timestamp, isMuted: isMuted, orgId: nil,
      isHidden: isHidden, markedUnread: markedUnread)
  }

  private func ids(_ stream: AsyncThrowingStream<[Conversation], any Error>) async throws
    -> [String]
  {
    try #require(try await first(stream)).map(\.id)
  }

  // MARK: Reads

  @Test("the chat list, the including-hidden list and the hidden list read the rows they should")
  func listsSplitByHidden() async throws {
    try await given(
      row("shown", timestamp: 3), row("hidden", timestamp: 2, isHidden: true),
      row("whistle", type: .whistle, status: .pending, timestamp: 1, isHidden: true))

    let listed = try await ids(repository.getConversations())
    let including = try await ids(repository.getConversationsIncludingHidden())
    let hidden = try await ids(repository.getHiddenConversations())
    #expect(listed == ["shown"])
    #expect(Set(including) == ["shown", "hidden", "whistle"])
    #expect(hidden == ["hidden", "whistle"])
  }

  @Test("a conversation carries its hidden and marked unread flags into the domain model")
  func flagsReachTheModel() async throws {
    try await given(row("c1", isHidden: true, markedUnread: true))

    let conversation = try #require(try await first(repository.getHiddenConversations())?.first)

    #expect(conversation.isHidden)
    #expect(conversation.markedUnread)
  }

  // MARK: Bulk writes

  @Test("pin, mute, mark unread and hide reach the given ids only")
  func bulkFlags() async throws {
    try await given(row("a"), row("b"), row("c"))

    try await repository.setConversationsPinned(conversationIds: ["a", "b"], pinned: true)
    try await repository.setConversationsMuted(conversationIds: ["b"], mutedUntil: .max)
    try await repository.setConversationsMarkedUnread(conversationIds: ["c"], unread: true)
    try await repository.setConversationsHidden(conversationIds: ["a"], hidden: true)

    let all = try #require(try await first(repository.getConversationsIncludingHidden()))
    let byId = Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0) })
    #expect(byId["a"]?.isPinned == true && byId["a"]?.isHidden == true)
    #expect(byId["b"]?.isPinned == true && byId["b"]?.isMuted == true)
    #expect(byId["c"]?.markedUnread == true && byId["c"]?.isPinned == false)
    #expect(byId["a"]?.isMuted == false)
  }

  @Test("an empty list of ids writes nothing")
  func emptyIdsWriteNothing() async throws {
    try await given(row("a"))
    let before = harness.transaction.opened

    try await repository.setConversationsPinned(conversationIds: [], pinned: true)
    try await repository.setConversationsMuted(conversationIds: [], mutedUntil: .max)
    try await repository.setConversationsMarkedUnread(conversationIds: [], unread: true)
    try await repository.setConversationsHidden(conversationIds: [], hidden: true)
    try await repository.markConversationsRead(conversationIds: [])

    #expect(harness.transaction.opened == before)
  }

  @Test("a bulk write of more ids than a chunk is one transaction and reaches every row")
  func manyIdsOneTransaction() async throws {
    let ids = (0..<1200).map { "c\($0)" }
    try await harness.db.conversations.insertConversations(ids.map { row($0) })
    let before = harness.transaction.opened

    try await repository.setConversationsPinned(conversationIds: ids, pinned: true)

    #expect(harness.transaction.opened == before + 1)
    let all = try #require(try await first(repository.getConversations()))
    #expect(all.count == 1200)
    #expect(all.filter(\.isPinned).count == 1200)
  }

  // MARK: Reading and the unread mark

  @Test("opening a chat clears the unread mark set by hand, and the count")
  func readingClearsTheMark() async throws {
    try await given(row("a", unread: 2, markedUnread: true))

    try await repository.markConversationAsRead(conversationId: "a")

    let conversation = try #require(try await first(repository.getConversations())?.first)
    #expect(!conversation.markedUnread)
    #expect(conversation.unreadCount == 0)
  }

  @Test("mark read on several rows clears each one's mark and count, and no other row's")
  func markReadInBulk() async throws {
    try await given(
      row("a", markedUnread: true), row("b", unread: 3), row("c", unread: 4, markedUnread: true))

    try await repository.markConversationsRead(conversationIds: ["a", "b"])

    let all = try #require(try await first(repository.getConversations()))
    let byId = Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0) })
    #expect(byId["a"]?.markedUnread == false)
    #expect(byId["b"]?.unreadCount == 0)
    #expect(byId["c"]?.unreadCount == 4 && byId["c"]?.markedUnread == true)
  }

  // MARK: The unread badge

  @Test("a hidden conversation's unread count is not in the app-wide count, and a revealed one is")
  func badgeLeavesOutHidden() async throws {
    try await given(row("shown", unread: 2), row("hidden", unread: 5, isHidden: true))

    let before = try await first(repository.observeUnreadCount())
    try await repository.setConversationsHidden(conversationIds: ["hidden"], hidden: false)
    let after = try await first(repository.observeUnreadCount())

    #expect(before == 2)
    #expect(after == 7)
  }
}
