import Foundation
import NyxDomain
import NyxFoundation
import NyxPersistence
import NyxTestSupport
import Testing

@testable import NyxData

/// `ContactRepositoryImpl` over the real stores on an encrypted database of its own, ported from
/// nyx-android's `ContactRepositoryImplTest`, which mocks both DAOs: what the mocks capture is
/// read back from the contacts table here, and whether the backfill inserted, and how many rows,
/// from its log line. The selection, the search and the grouping, which Android leaves untested,
/// follow.
@Suite(.timeLimit(.minutes(1)))
struct ContactRepositoryImplTests {
  private static let conversationId = "conversation-uuid-1"
  private static let groupId = "group-uuid-1"
  private static let bobDid = "did:key:zBobPairwise000000000"
  private static let carolDid = "did:key:zCarolPairwise0000000"
  private static let daveDid = "did:key:zDavePairwise00000000"

  private let database: TestDatabase
  private let logs = RecordingLogSink()

  init() throws {
    database = try TestDatabase()
  }

  private func repository(conversations: ConversationStore? = nil) -> ContactRepositoryImpl {
    ContactRepositoryImpl(
      contactStore: database.contacts,
      conversationStore: conversations ?? database.conversations,
      log: logs.log(.contacts))
  }

  /// Every contact stored, by name.
  private func storedContacts() async throws -> [ContactRecord] {
    try await firstValue(of: database.contacts.getAllContacts())
  }

  /// The backfill's insert lines, one per insert it made.
  private var backfillLines: [String] {
    logs.messages(at: .debug).filter { $0.hasPrefix("Backfilled ") }
  }

  @Test("a picture for a contact is told to our devices when the screen that set it is gone")
  func pictureToldThoughCancelled() async throws {
    try await database.insert(
      conversationRecord(
        id: Self.conversationId,
        participants: [participant(Self.bobDid, "Bob", isCurrentUser: false)]))
    let sync = RecordingSync()
    let repository = repository()
    repository.setSyncRecorder(sync)

    try await Task {
      withUnsafeCurrentTask { $0?.cancel() }
      try await repository.setPicture(conversationId: Self.conversationId, jpeg: Data([1]))
    }.value

    #expect(sync.calls == ["picture \(Self.conversationId)"])
  }

  // MARK: Ported from ContactRepositoryImplTest

  @Test("should file a new contact under the conversation it came from")
  func filesContactUnderConversation() async throws {
    try await repository().upsertDirectContact(
      conversationId: Self.conversationId, peerDid: Self.bobDid, displayName: "Bob")

    // The contact id is the conversation id, so opening the contact opens that chat
    let stored = try #require(try await database.contacts.getContactById(Self.conversationId))
    #expect(stored.id == Self.conversationId)
    #expect(stored.did == Self.bobDid)
    #expect(stored.displayName == "Bob")
  }

  @Test("should refuse a contact with no conversation or no DID")
  func refusesContactWithoutIds() async throws {
    try await repository().upsertDirectContact(
      conversationId: "", peerDid: Self.bobDid, displayName: "Bob")
    try await repository().upsertDirectContact(
      conversationId: Self.conversationId, peerDid: "", displayName: "Bob")
    try await repository().upsertDirectContact(
      conversationId: " \t", peerDid: Self.bobDid, displayName: "Bob")

    // A contact with no DID is unreachable, and one with no conversation is unopenable
    #expect(try await storedContacts().isEmpty)
    #expect(
      logs.messages(at: .warning)
        == Array(
          repeating: "Refusing to store a contact without a conversation and a DID", count: 3))
  }

  @Test("should bound a peer-supplied name on its way into storage")
  func boundsPeerSuppliedName() async throws {
    // The name arrives from the other device and is rendered in the contact list
    let overlong = String(repeating: "B", count: 500)

    try await repository().upsertDirectContact(
      conversationId: Self.conversationId, peerDid: Self.bobDid, displayName: overlong)

    let stored = try #require(try await database.contacts.getContactById(Self.conversationId))
    #expect(stored.displayName.utf16.count < overlong.utf16.count)
    #expect(stored.displayName.utf16.count == AppConstants.Invite.maxQRNameLength)
  }

  @Test("should derive contacts from direct conversations and leave groups alone")
  func derivesContactsFromDirectConversations() async throws {
    try await database.insert(directConversation(), groupConversation())

    try await repository().syncContactsFromConversations()

    // A group has no single peer to file as a contact
    let stored = try await storedContacts()
    #expect(stored.map(\.id) == [Self.conversationId])
    #expect(stored.map(\.did) == [Self.bobDid])
    #expect(stored.map(\.displayName) == ["Bob"])
  }

  @Test("should name a word code chat's blank peer from the accept")
  func namesBlankPeerOfWordCodeChat() async throws {
    // An entered word code makes a row whose peer has no name; the owner's accept brings it
    try await database.insert(directConversation(status: .pending, peerName: ""))

    try await repository().upsertDirectContact(
      conversationId: Self.conversationId, peerDid: Self.bobDid, displayName: "Sara")

    let row = try #require(
      try await database.conversations.getConversationById(Self.conversationId))
    let peer = ConversationMapper.toDomainModel(row).participants.first { !$0.isCurrentUser }
    #expect(peer?.displayName == "Sara")
    #expect(try await database.contacts.getContactById(Self.conversationId)?.displayName == "Sara")
  }

  @Test("should not file a pending conversation as a contact")
  func skipsPendingConversation() async throws {
    // A QR scan writes a PENDING conversation the moment the INVITE goes out, before the other
    // side has accepted anything
    try await database.insert(directConversation(id: "pending-1", status: .pending))

    try await repository().syncContactsFromConversations()

    // Filing it would put someone who never accepted in the Contacts tab
    #expect(try await database.conversations.getConversationById("pending-1") != nil)
    #expect(try await storedContacts().isEmpty)
    #expect(backfillLines.isEmpty)
  }

  @Test("should not file the peer of a hidden conversation as a contact")
  func skipsHiddenConversation() async throws {
    try await database.insert(
      directConversation(id: "hidden-1", peerDid: Self.carolDid, isHidden: true),
      directConversation())

    try await repository().syncContactsFromConversations()

    #expect(try await storedContacts().map(\.id) == [Self.conversationId])
  }

  @Test("should file only the active half of a mixed conversation list")
  func filesOnlyActiveConversations() async throws {
    try await database.insert(
      directConversation(id: "pending-1", peerDid: Self.carolDid, status: .pending),
      directConversation())

    try await repository().syncContactsFromConversations()

    #expect(try await storedContacts().map(\.id) == [Self.conversationId])
    #expect(backfillLines == ["Backfilled 1 contact(s) from existing conversations"])
  }

  @Test("should store a blank name as blank rather than inventing one")
  func storesBlankNameAsBlank() async throws {
    try await repository().upsertDirectContact(
      conversationId: Self.conversationId, peerDid: Self.bobDid, displayName: "   ")

    // A placeholder would show the user a name nobody chose; the grouping buckets blanks instead
    let stored = try #require(try await database.contacts.getContactById(Self.conversationId))
    #expect(stored.displayName == "")
  }

  @Test("should keep one contact per peer when two conversations name the same DID")
  func keepsOneContactPerPeer() async throws {
    // `did` is unique-indexed, so two rows would silently collapse to whichever landed last
    try await database.insert(
      directConversation(id: "conversation-a"), directConversation(id: "conversation-b"))

    try await repository().syncContactsFromConversations()

    // One row inserted, not two collapsed by the index
    #expect(backfillLines == ["Backfilled 1 contact(s) from existing conversations"])
    #expect(try await storedContacts().count == 1)
  }

  @Test("should backfill only once however many times contacts are read")
  func backfillsOnce() async throws {
    try await database.insert(directConversation())
    let repository = self.repository()

    _ = try await repository.getAllContactsGrouped()
    // A conversation that becomes active after the backfill is filed by `upsertDirectContact`
    try await database.insert(directConversation(id: "conversation-2", peerDid: Self.daveDid))
    let groups = try await repository.getAllContactsGrouped()
    let found = try await repository.searchContacts(query: "bo")

    #expect(backfillLines.count == 1)
    #expect(groups.flatMap(\.contacts).map(\.id) == [Self.conversationId])
    #expect(found.map(\.id) == [Self.conversationId])
    #expect(try await storedContacts().map(\.did) == [Self.bobDid])
  }

  @Test("should still list contacts when the backfill cannot run")
  func listsContactsWhenBackfillFails() async throws {
    // A broken backfill must not take the whole contact list down with it: the conversations
    // are read from a database that is closed
    let brokenDatabase = try TestDatabase()
    try brokenDatabase.database.close()
    try await database.contacts.insertContact(
      ContactRecord(id: Self.conversationId, displayName: "Bob", did: Self.bobDid))
    let repository = self.repository(conversations: brokenDatabase.conversations)

    let groups = try await repository.getAllContactsGrouped()

    #expect(groups.map(\.letter) == ["B"])
    let warning = try #require(logs.messages(at: .warning).first)
    #expect(warning.hasPrefix("Could not backfill contacts from conversations: "))
    #expect(backfillLines.isEmpty)
    // Counted as done: the next read does not try again
    _ = try await repository.getAllContactsGrouped()
    #expect(logs.messages(at: .warning).count == 1)
  }

  @Test("should group a contact with no name instead of crashing on it")
  func groupsContactWithNoName() async throws {
    try await database.contacts.insertContact(
      ContactRecord(id: Self.conversationId, displayName: "", did: Self.bobDid))

    let groups = try await repository().getAllContactsGrouped()

    #expect(groups.count == 1)
    #expect(groups.first?.contacts.count == 1)
    #expect(groups.first?.letter == "#")
  }

  // MARK: The backfill's cancellation

  @Test("a backfill cancelled is thrown, not logged, and runs again on the next read")
  func cancelledBackfillRunsAgain() async throws {
    try await database.insert(directConversation())
    let repository = self.repository()

    let cancelled = Task {
      withUnsafeCurrentTask { $0?.cancel() }
      return try await repository.getAllContactsGrouped()
    }

    await #expect(throws: CancellationError.self) { try await cancelled.value }
    #expect(logs.messages.isEmpty)
    #expect(try await storedContacts().isEmpty)

    let groups = try await repository.getAllContactsGrouped()

    #expect(groups.flatMap(\.contacts).map(\.id) == [Self.conversationId])
    #expect(backfillLines.count == 1)
  }

  // MARK: Grouping

  @Test("groups by the uppercase first code unit, ordered by it, each by name")
  func groupsAndOrders() async throws {
    try await database.contacts.insertContacts([
      ContactRecord(id: "1", displayName: "bob", did: "did:1"),
      ContactRecord(id: "2", displayName: "Zed", did: "did:2"),
      ContactRecord(id: "3", displayName: "Bea", did: "did:3"),
      ContactRecord(id: "4", displayName: "\u{C9}mile", did: "did:4"),
      ContactRecord(id: "5", displayName: "\u{DF}tefan", did: "did:5"),
      ContactRecord(id: "6", displayName: "anna", did: "did:6"),
      ContactRecord(id: "7", displayName: "Anna", did: "did:7"),
    ])

    let groups = try await repository().getAllContactsGrouped()

    // ß has no one-unit uppercase, so it stays; Z (0x5A) sorts before É (0xC9) and ß (0xDF)
    #expect(groups.map(\.letter) == ["A", "B", "Z", "\u{C9}", "\u{DF}"])
    #expect(groups[0].contacts.map(\.displayName) == ["Anna", "anna"])
    #expect(groups[1].contacts.map(\.displayName) == ["Bea", "bob"])
  }

  @Test("names that start with half a surrogate pair or U+FFFD share one U+FFFD group")
  func surrogateFirstNamesShareReplacementGroup() async throws {
    try await database.contacts.insertContacts([
      ContactRecord(id: "1", displayName: "\u{1F600} Sam", did: "did:1"),
      ContactRecord(id: "2", displayName: "\u{FFFD}x", did: "did:2"),
      ContactRecord(id: "3", displayName: "\u{FB01}le", did: "did:3"),
      ContactRecord(id: "4", displayName: "\u{1F389} Party", did: "did:4"),
      ContactRecord(id: "5", displayName: "\u{1D400}lex", did: "did:5"),
    ])

    let groups = try await repository().getAllContactsGrouped()

    // 𝐀 (0xD835), 🎉 (0xD83C) and 😀 (0xD83D) lead with different high surrogates. The group
    // sorts by the smallest, 0xD835, before the ligature 0xFB01, which stays itself
    #expect(groups.map { Array($0.letter.utf16) } == [[0xFFFD], [0xFB01]])
    #expect(groups[0].contacts.map(\.id) == ["5", "4", "1", "2"])
    #expect(groups[1].contacts.map(\.id) == ["3"])
  }

  @Test("a letter and a singleton that decomposes to it share a group under the smaller unit")
  func canonicalSingletonSharesGroup() async throws {
    try await database.contacts.insertContacts([
      ContactRecord(id: "1", displayName: "\u{212A}elvin", did: "did:1"),
      ContactRecord(id: "2", displayName: "Lea", did: "did:2"),
      ContactRecord(id: "3", displayName: "kim", did: "did:3"),
    ])

    let groups = try await repository().getAllContactsGrouped()

    // The Kelvin sign (0x212A) is K (0x4B) to Swift's `==`, and "kim" uppercases to K
    #expect(groups.map { Array($0.letter.utf16) } == [[0x4B], [0x4C]])
    #expect(groups[0].contacts.map(\.id) == ["3", "1"])
  }

  @Test("no two groups have letters Swift's == takes for one")
  func groupLettersAreDistinct() async throws {
    let names = [
      "", "#1", "\u{1F600}", "\u{1F389}", "\u{1D400}", "\u{FFFD}", "K", "\u{212A}", "\u{C5}",
      "\u{212B}", "\u{3A9}", "\u{2126}", "e\u{301}", "\u{E9}", "\u{FB01}",
    ]
    try await database.contacts.insertContacts(
      names.enumerated().map { index, name in
        ContactRecord(id: "\(index)", displayName: name, did: "did:\(index)")
      })

    let groups = try await repository().getAllContactsGrouped()

    #expect(Set(groups.map(\.letter)).count == groups.count)
    #expect(groups.flatMap(\.contacts).count == names.count)
    // #, E, K, Å, É, Ω, U+FFFD, ﬁ
    #expect(groups.count == 8)
  }

  @Test("names that differ only by normalisation are told apart")
  func namesCompareByCodeUnits() async throws {
    try await database.contacts.insertContacts([
      ContactRecord(id: "1", displayName: "e\u{301}va", did: "did:1"),
      ContactRecord(id: "2", displayName: "\u{E9}va", did: "did:2"),
    ])

    let groups = try await repository().getAllContactsGrouped()

    // "e" (0x65) uppercases to "E", "é" (0xE9) to "É"
    #expect(groups.map(\.letter) == ["E", "\u{C9}"])
  }

  @Test("a contact carries the picture they set")
  func contactPicture() async throws {
    var chat = directConversation(id: "1")
    chat.hasAvatar = true
    chat.avatarRev = 4
    try await database.conversations.insertConversation(chat)

    let contacts = try await repository().getAllContactsGrouped().flatMap(\.contacts)
    #expect(contacts.map(\.picture) == [.avatar(of: "1", rev: 4)])
  }

  // MARK: Selection and search

  @Test("toggleContactSelection selects, then deselects, and the reads show it")
  func togglesSelection() async throws {
    try await database.contacts.insertContacts([
      ContactRecord(id: "1", displayName: "Bob", did: "did:1"),
      ContactRecord(id: "2", displayName: "Ana", did: "did:2"),
    ])
    let repository = self.repository()

    let selected = try await repository.toggleContactSelection(contactId: "1")
    #expect(selected == Contact(id: "1", displayName: "Bob", avatarUrl: nil, isSelected: true))
    _ = try await repository.toggleContactSelection(contactId: "2")

    #expect(try await repository.getSelectedContacts().map(\.id) == ["2", "1"])
    #expect(try await repository.getSelectedContacts().allSatisfy(\.isSelected))
    let grouped = try await repository.getAllContactsGrouped().flatMap(\.contacts)
    #expect(grouped.map(\.isSelected) == [true, true])
    #expect(try await repository.searchContacts(query: "bo").map(\.isSelected) == [true])

    let deselected = try await repository.toggleContactSelection(contactId: "1")
    #expect(!deselected.isSelected)
    #expect(try await repository.getSelectedContacts().map(\.id) == ["2"])
    #expect(try await repository.searchContacts(query: "bo").map(\.isSelected) == [false])
  }

  @Test("toggleContactSelection of an unknown contact throws and selects nothing")
  func togglingUnknownContactThrows() async throws {
    let repository = self.repository()

    let error = await #expect(throws: ContactNotFoundError.self) {
      try await repository.toggleContactSelection(contactId: "missing")
    }

    #expect(error?.description == "Contact not found: missing")
    #expect(try await repository.getSelectedContacts().isEmpty)
  }

  @Test("getSelectedContacts leaves out a selected contact that was deleted")
  func selectedContactsSkipDeleted() async throws {
    try await database.contacts.insertContact(
      ContactRecord(id: "1", displayName: "Bob", did: "did:1"))
    let repository = self.repository()
    _ = try await repository.toggleContactSelection(contactId: "1")

    try await database.contacts.deleteContactById("1")

    #expect(try await repository.getSelectedContacts().isEmpty)
  }

  @Test("clearSelections deselects every contact")
  func clearsSelections() async throws {
    try await database.contacts.insertContacts([
      ContactRecord(id: "1", displayName: "Bob", did: "did:1"),
      ContactRecord(id: "2", displayName: "Ana", did: "did:2"),
    ])
    let repository = self.repository()
    _ = try await repository.toggleContactSelection(contactId: "1")
    _ = try await repository.toggleContactSelection(contactId: "2")

    try await repository.clearSelections()

    #expect(try await repository.getSelectedContacts().isEmpty)
    #expect(
      try await repository.getAllContactsGrouped().flatMap(\.contacts).allSatisfy {
        !$0.isSelected
      })
  }

  @Test("searchContacts backfills first, then matches by name")
  func searchBackfillsFirst() async throws {
    try await database.insert(directConversation())

    let found = try await repository().searchContacts(query: "OB")

    #expect(found.map(\.id) == [Self.conversationId])
    #expect(backfillLines.count == 1)
  }

  @Test("selection ids compare code unit by code unit")
  func selectionIdsCompareByCodeUnits() async throws {
    try await database.contacts.insertContacts([
      ContactRecord(id: "\u{E9}", displayName: "Composed", did: "did:1"),
      ContactRecord(id: "e\u{301}", displayName: "Decomposed", did: "did:2"),
    ])
    let repository = self.repository()

    _ = try await repository.toggleContactSelection(contactId: "\u{E9}")
    let second = try await repository.toggleContactSelection(contactId: "e\u{301}")

    #expect(second.isSelected)
    #expect(try await repository.getSelectedContacts().count == 2)
  }

  @Test("sanitizeName trims Kotlin's whitespace and cuts at 64 code units")
  func sanitizesNames() {
    #expect(ContactRepositoryImpl.sanitizeName("\u{2003} Ana \n") == "Ana")
    let emojis = String(repeating: "\u{1F600}", count: 40)
    // 32 whole pairs fit in 64 units
    #expect(ContactRepositoryImpl.sanitizeName(emojis).utf16.count == 64)
    #expect(ContactRepositoryImpl.sanitizeName("A" + emojis).utf16.count == 63)
  }

  // MARK: Nicknames

  /// The conversation as the lists read it, with the nickname of its contact resolved.
  private func listed() async throws -> Conversation {
    for try await rows in database.conversations.getActiveConversationsWithNicknames() {
      let row = try #require(rows.first)
      return ConversationMapper.toDomainModel(row.record, local: row.local)
    }
    throw CancellationError()
  }

  @Test("a nickname is the name the chat shows, and the chat row and the contact keep their own")
  func nicknameShowsInTheChat() async throws {
    try await database.insert(directConversation())
    let repository = repository()
    try await repository.syncContactsFromConversations()

    try await repository.setNickname(conversationId: Self.conversationId, nickname: "  Brale ")

    let stored = try #require(try await database.contacts.getContactById(Self.conversationId))
    #expect(stored.displayName == "Bob")
    #expect(stored.nickname == "Brale")
    let chat = try await listed()
    #expect(chat.peerName == "Brale")
    #expect(chat.displayName == "Brale")
    #expect(chat.getOtherParticipant()?.displayName == "Bob")
    #expect(
      try await repository.getAllContactsGrouped().flatMap(\.contacts).map(\.displayName) == [
        "Brale"
      ])
  }

  @Test("a nickname is cut to 50 characters")
  func nicknameIsCut() async throws {
    try await database.insert(directConversation())
    let repository = repository()
    try await repository.syncContactsFromConversations()

    try await repository.setNickname(
      conversationId: Self.conversationId, nickname: String(repeating: "x", count: 60))

    let stored = try #require(try await database.contacts.getContactById(Self.conversationId))
    #expect(stored.nickname == String(repeating: "x", count: 50))
  }

  @Test("a blank or removed nickname brings their own name back")
  func clearedNicknameFallsBack() async throws {
    try await database.insert(directConversation())
    let repository = repository()
    try await repository.syncContactsFromConversations()
    try await repository.setNickname(conversationId: Self.conversationId, nickname: "Brale")

    try await repository.setNickname(conversationId: Self.conversationId, nickname: " ")

    #expect(try await database.contacts.getContactById(Self.conversationId)?.nickname == nil)
    #expect(try await listed().peerName == "Bob")
  }

  @Test("a picture put on a contact is the one the chat and the contacts show, until removed")
  func ownPictureOfAContact() async throws {
    try await database.insert(directConversation())
    let repository = repository()
    try await repository.syncContactsFromConversations()
    let jpeg = Data([0xFF, 0xD8, 0xFF, 1])

    try await repository.setPicture(conversationId: Self.conversationId, jpeg: jpeg)

    let chat = try await listed()
    #expect(chat.pictureRef?.part == .localAvatar)
    #expect(
      try await repository.getAllContactsGrouped().flatMap(\.contacts).map(\.picture) == [
        chat.pictureRef
      ])

    try await repository.setPicture(conversationId: Self.conversationId, jpeg: nil)

    #expect(try await listed().pictureRef == nil)
  }

  @Test("the contact search finds a nickname by either name")
  func searchMatchesBothNames() async throws {
    try await database.insert(directConversation())
    let repository = repository()
    try await repository.syncContactsFromConversations()
    try await repository.setNickname(conversationId: Self.conversationId, nickname: "Brale")

    #expect(try await repository.searchContacts(query: "bob").map(\.displayName) == ["Brale"])
    #expect(try await repository.searchContacts(query: "brale").map(\.displayName) == ["Brale"])
    #expect(try await repository.searchContacts(query: "carol").isEmpty)
  }

  @Test("filing the contact again, by accepting or by the backfill, keeps the nickname")
  func nicknameSurvivesFilingAgain() async throws {
    try await database.insert(directConversation())
    let repository = repository()
    try await repository.syncContactsFromConversations()
    try await repository.setNickname(conversationId: Self.conversationId, nickname: "Brale")

    try await repository.syncContactsFromConversations()
    try await repository.upsertDirectContact(
      conversationId: Self.conversationId, peerDid: Self.bobDid, displayName: "Bob")

    let stored = try #require(try await database.contacts.getContactById(Self.conversationId))
    #expect(stored.nickname == "Brale")
    #expect(stored.displayName == "Bob")
  }

  // MARK: Helpers

  private func directConversation(
    id: String = conversationId,
    peerDid: String = bobDid,
    status: ConversationStatus = .active,
    isHidden: Bool = false,
    peerName: String = "Bob"
  ) -> ConversationRecord {
    conversationRecord(
      id: id,
      status: status,
      participants: [
        participant(Self.carolDid, "Alice", isCurrentUser: true),
        participant(peerDid, peerName, isCurrentUser: false),
      ],
      isHidden: isHidden)
  }

  private func groupConversation() -> ConversationRecord {
    conversationRecord(
      id: Self.groupId,
      type: .group,
      name: "Projekat",
      participants: [
        participant(Self.carolDid, "Alice", isCurrentUser: true),
        participant(Self.bobDid, "Bob", isCurrentUser: false),
      ])
  }
}
