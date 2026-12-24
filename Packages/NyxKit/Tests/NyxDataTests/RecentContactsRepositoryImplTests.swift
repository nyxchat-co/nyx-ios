import NyxDomain
import NyxPersistence
import NyxTestSupport
import Testing

@testable import NyxData

/// `RecentContactsRepositoryImpl` over the real conversation store on an encrypted database of its
/// own, which nyx-android does not test: the recent contacts and the people search derived from
/// the conversations' participants, both following the conversations, and the timestamp a contact
/// interaction sets.
@Suite(.timeLimit(.minutes(1)))
struct RecentContactsRepositoryImplTests {
  private static let me = participant("did:key:zMe", "Me", isCurrentUser: true)
  private static let bob = participant("did:key:zBob", "Bob", isCurrentUser: false)
  private static let ana = participant("did:key:zAna", "Ana", isCurrentUser: false)
  private static let carol = participant("did:key:zCarol", "Carol", isCurrentUser: false)

  private let database: TestDatabase
  private let repository: RecentContactsRepositoryImpl

  init() throws {
    database = try TestDatabase()
    repository = RecentContactsRepositoryImpl(conversationStore: database.conversations)
  }

  private func direct(
    _ id: String, _ peer: Participant, timestamp: Int64, status: ConversationStatus = .active,
    isPinned: Bool = false
  ) -> ConversationRecord {
    conversationRecord(
      id: id, status: status, participants: [Self.me, peer], timestamp: timestamp,
      isPinned: isPinned)
  }

  // MARK: Hidden conversations

  @Test("a hidden conversation's person is in neither the recent contacts nor the people search")
  func hiddenConversationIsLeftOut() async throws {
    try await database.insert(
      direct("c-bob", Self.bob, timestamp: 100),
      conversationRecord(
        id: "c-ana", participants: [Self.me, Self.ana], timestamp: 300, isHidden: true))

    let recent = try #require(try await first(repository.getRecentContacts(limit: 10)))
    let found = try #require(try await first(repository.searchPeople(query: "Ana", limit: 10)))

    #expect(recent.map(\.userId) == ["did:key:zBob"])
    #expect(found.isEmpty)
  }

  @Test("a person found in a group looks as in the member list, the chat's picture and colour once")
  func peopleSearchLooks() async throws {
    let picture = AttachmentImageRef.avatar(of: "chat-ana", rev: 5)
    let seeded = RecentContactsRepositoryImpl(
      conversationStore: database.conversations,
      memberLooks: {
        $0 == "g-1"
          ? ["did:key:zAnaGroup": MemberLook(seed: "chat-ana", picture: picture, nickname: "Annie")]
          : [:]
      })
    var directAna = direct("chat-ana", Self.ana, timestamp: 100)
    directAna.hasAvatar = true
    directAna.avatarRev = 5
    try await database.insert(
      directAna,
      conversationRecord(
        id: "g-1", type: .group,
        participants: [
          Self.me, participant("did:key:zAnaGroup", "Ana", isCurrentUser: false), Self.carol,
        ], timestamp: 500))

    let found = try #require(try await first(seeded.searchPeople(query: "a", limit: 10)))

    #expect(found.map(\.displayName) == ["Annie", "Carol"])  // once, as the group first has her
    #expect(found.map(\.conversationId) == ["chat-ana", "did:key:zCarol"])
    #expect(found[0].picture == picture)
    #expect(found[1].picture == nil)
  }

  // MARK: getRecentContacts

  @Test("the other participant of each direct conversation, the most recent first")
  func recentContactsFromDirectConversations() async throws {
    try await database.insert(
      direct("c-bob", Self.bob, timestamp: 100),
      direct("c-ana", Self.ana, timestamp: 300, status: .pending),
      conversationRecord(
        id: "g-1", type: .group, name: "Group", participants: [Self.me, Self.carol],
        timestamp: 500))

    let contacts = try #require(try await first(repository.getRecentContacts(limit: 10)))

    #expect(
      contacts == [
        RecentContact(
          userId: "did:key:zAna", conversationId: "c-ana",
          displayName: "Ana", avatarUrl: nil, lastContactedAt: 300),
        RecentContact(
          userId: "did:key:zBob", conversationId: "c-bob",
          displayName: "Bob", avatarUrl: nil, lastContactedAt: 100),
      ])
  }

  @Test("each user once, where they first stand in the conversations' order, pinned first")
  func recentContactsDistinctByFirstStanding() async throws {
    try await database.insert(
      direct("c-old-pinned", Self.bob, timestamp: 100, isPinned: true),
      direct("c-new", Self.bob, timestamp: 500),
      direct("c-ana", Self.ana, timestamp: 300))

    let contacts = try #require(try await first(repository.getRecentContacts(limit: 10)))

    #expect(contacts.map(\.userId) == ["did:key:zAna", "did:key:zBob"])
    #expect(contacts.map(\.lastContactedAt) == [300, 100])
  }

  @Test("at most limit contacts; none for 0; a negative limit ends the stream with an error")
  func recentContactsLimit() async throws {
    try await database.insert(
      direct("c-bob", Self.bob, timestamp: 100), direct("c-ana", Self.ana, timestamp: 300))

    #expect(try await first(repository.getRecentContacts(limit: 1))?.map(\.displayName) == ["Ana"])
    #expect(try await first(repository.getRecentContacts(limit: 0)) == [])
    let error = await #expect(throws: NegativeLimitError.self) {
      _ = try await first(repository.getRecentContacts(limit: -1))
    }
    #expect(error?.description == "Requested element count -1 is less than zero.")
  }

  @Test("a direct conversation with nobody but the current user adds nobody")
  func recentContactsSkipsSelfOnly() async throws {
    try await database.insert(
      conversationRecord(id: "c-self", participants: [Self.me], timestamp: 100))

    #expect(try await first(repository.getRecentContacts(limit: 10)) == [])
  }

  @Test("the recent contacts follow the conversations")
  func recentContactsFollowChanges() async throws {
    try await database.insert(direct("c-bob", Self.bob, timestamp: 100))
    var iterator = repository.getRecentContacts(limit: 10).makeAsyncIterator()

    #expect(try await iterator.next()?.map(\.displayName) == ["Bob"])

    try await database.insert(direct("c-ana", Self.ana, timestamp: 300))
    var latest = try await iterator.next()
    while latest?.count == 1 { latest = try await iterator.next() }

    #expect(latest?.map(\.displayName) == ["Ana", "Bob"])
  }

  // MARK: recordContactInteraction

  @Test("recordContactInteraction sets the timestamp of the direct conversation with the user")
  func recordsInteraction() async throws {
    try await database.insert(
      direct("c-bob", Self.bob, timestamp: 100), direct("c-ana", Self.ana, timestamp: 300))

    try await repository.recordContactInteraction(userId: "did:key:zBob", contactedAt: 900)

    #expect(try await database.conversations.getConversationById("c-bob")?.timestamp == 900)
    #expect(try await database.conversations.getConversationById("c-ana")?.timestamp == 300)
    let contacts = try #require(try await first(repository.getRecentContacts(limit: 10)))
    #expect(contacts.map(\.displayName) == ["Bob", "Ana"])
  }

  @Test("recordContactInteraction leaves a chat whose names only mention the user")
  func recordsInteractionOnParticipantOnly() async throws {
    // A peer who named themselves after Bob's DID is not Bob
    let impostor = participant("did:key:zMallory", "did:key:zBob", isCurrentUser: false)
    try await database.insert(
      direct("c-mallory", impostor, timestamp: 100),
      conversationRecord(
        id: "g-bob", type: .group, participants: [Self.me, Self.bob], timestamp: 200))

    try await repository.recordContactInteraction(userId: "did:key:zBob", contactedAt: 900)

    #expect(try await database.conversations.getConversationById("c-mallory")?.timestamp == 100)
    #expect(try await database.conversations.getConversationById("g-bob")?.timestamp == 200)
  }

  @Test("recordContactInteraction does nothing when there is no conversation with the user")
  func recordsNothingWithoutConversation() async throws {
    try await database.insert(direct("c-ana", Self.ana, timestamp: 300))

    try await repository.recordContactInteraction(userId: "did:key:zBob", contactedAt: 900)

    #expect(try await database.conversations.getConversationById("c-ana")?.timestamp == 300)
  }

  // MARK: searchPeople

  @Test("searchPeople matches every other participant, of any conversation, ignoring case")
  func searchMatchesParticipants() async throws {
    try await database.insert(
      direct("c-bob", Self.bob, timestamp: 100),
      conversationRecord(
        id: "g-1", type: .group, participants: [Self.me, Self.ana, Self.carol], timestamp: 500),
      direct("c-ana", Self.ana, timestamp: 300))

    let found = try #require(try await first(repository.searchPeople(query: "A", limit: 10)))

    // Ana where she first stands, in the group, at its timestamp; "Me" is never matched
    #expect(found.map(\.displayName) == ["Ana", "Carol"])  // once, as the group first has her
    #expect(found.map(\.lastContactedAt) == [500, 500])
    #expect(try await first(repository.searchPeople(query: "me", limit: 10)) == [])
  }

  @Test("searchPeople orders by the lowercased name, code unit by code unit, at most limit")
  func searchOrdersByLowercasedName() async throws {
    let names = ["zed", "\u{C9}mile", "bob", "Ana", "ABE"]
    try await database.insert(
      conversationRecord(
        id: "g-1", type: .group,
        participants: [Self.me]
          + names.enumerated().map {
            participant("did:\($0.offset)", $0.element, isCurrentUser: false)
          },
        timestamp: 100))

    let found = try #require(try await first(repository.searchPeople(query: "e", limit: 10)))
    // "abe" < "zed" < "émile": é (0xE9) sorts after every ASCII letter
    #expect(found.map(\.displayName) == ["ABE", "zed", "\u{C9}mile"])

    let limited = try #require(try await first(repository.searchPeople(query: "e", limit: 2)))
    #expect(limited.map(\.displayName) == ["ABE", "zed"])
    await #expect(throws: NegativeLimitError(limit: -3)) {
      _ = try await first(repository.searchPeople(query: "e", limit: -3))
    }
  }

  @Test("searchPeople ignores case as Kotlin does, one code unit at a time")
  func searchIgnoresCaseLikeKotlin() async throws {
    let names = ["\u{3A3}\u{39F}\u{3A6}\u{399}\u{391}", "\u{130}stanbul", "Stra\u{DF}e"]
    try await database.insert(
      conversationRecord(
        id: "g-1", type: .group,
        participants: [Self.me]
          + names.enumerated().map {
            participant("did:\($0.offset)", $0.element, isCurrentUser: false)
          },
        timestamp: 100))

    // Greek in either case, İ against i through its lowercase, but never ß against "SS"
    #expect(
      try await first(repository.searchPeople(query: "\u{3C3}\u{3BF}\u{3C6}", limit: 10))?.count
        == 1)
    #expect(try await first(repository.searchPeople(query: "ist", limit: 10))?.count == 1)
    #expect(try await first(repository.searchPeople(query: "STRASSE", limit: 10)) == [])
    #expect(try await first(repository.searchPeople(query: "STRA\u{DF}E", limit: 10))?.count == 1)
  }

  @Test("searchPeople with a blank query gives one empty list and ends, without a read")
  func blankSearchReadsNothing() async throws {
    // The store's database is closed, so any read would fail
    let closed = try TestDatabase()
    try closed.database.close()
    let repository = RecentContactsRepositoryImpl(conversationStore: closed.conversations)

    #expect(try await collect(repository.searchPeople(query: " \t\n", limit: 10)) == [[]])
    #expect(try await collect(repository.searchPeople(query: "", limit: -1)) == [[]])
    // A query that is not blank goes to the closed database, whose observation ends with no value
    #expect(try await collect(repository.searchPeople(query: "a", limit: 10)).isEmpty)
    #expect(try await collect(repository.getRecentContacts(limit: 10)).isEmpty)
  }

  @Test("the people search follows the conversations")
  func searchFollowsChanges() async throws {
    try await database.insert(direct("c-bob", Self.bob, timestamp: 100))
    var iterator = repository.searchPeople(query: "o", limit: 10).makeAsyncIterator()

    #expect(try await iterator.next()?.map(\.displayName) == ["Bob"])

    try await database.insert(direct("c-carol", Self.carol, timestamp: 300))
    var latest = try await iterator.next()
    while latest?.count == 1 { latest = try await iterator.next() }

    #expect(latest?.map(\.displayName) == ["Bob", "Carol"])
  }
}
