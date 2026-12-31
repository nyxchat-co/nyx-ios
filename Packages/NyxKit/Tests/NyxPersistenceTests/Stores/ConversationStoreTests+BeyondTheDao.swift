import Foundation
import GRDB
import NyxDomain
import NyxTestSupport
import Testing

@testable import NyxPersistence

/// The tests of `ConversationStoreTests` on beyond ConversationDaoTest; hidden chats and the bulk flags.
extension ConversationStoreTests {
  // MARK: - Beyond ConversationDaoTest

  @Test("insertConversation replaces the row, and the replace deletes its messages")
  func insertConversationReplaceDeletesMessages() async throws {
    try await conversationDao.insertConversation(createTestConversation(id: "conv1"))
    try await storage.database.write { db in
      try insertMessage(db, id: "message-1", conversationId: "conv1")
    }

    try await conversationDao.insertConversation(
      createTestConversation(id: "conv1", displayName: "Renamed"))

    #expect(try await conversationDao.getConversationById("conv1")?.displayName == "Renamed")
    #expect(try await storage.database.read { db in try count(db, "messages") } == 0)
  }

  @Test("updateConversation writes every column; a missing row changes nothing")
  func updateConversationWritesEveryColumn() async throws {
    try await conversationDao.insertConversation(createTestConversation(id: "conv1"))
    try await storage.database.write { db in
      try insertMessage(db, id: "message-1", conversationId: "conv1")
    }
    let updated = createTestConversation(
      id: "conv1", displayName: "Renamed", participants: participantsWith("peer_did"),
      unreadCount: 4, isPinned: true, mutedUntil: .max, timestamp: 42, type: "WHISTLE",
      status: "CLOSED", orgId: "org", logoUrl: "https://example.org/logo.png")

    try await conversationDao.updateConversation(updated)
    try await conversationDao.updateConversation(createTestConversation(id: "missing"))

    #expect(try await conversationDao.getConversationById("conv1") == updated)
    #expect(try await conversationDao.getConversationById("missing") == nil)
    #expect(try await storage.database.read { db in try count(db, "messages") } == 1)
  }

  @Test("deleteConversation and deleteConversationById delete the conversation's messages")
  func deletesCascadeToMessages() async throws {
    try await conversationDao.insertConversations([
      createTestConversation(id: "conv1"), createTestConversation(id: "conv2"),
    ])
    try await storage.database.write { db in
      try insertMessage(db, id: "message-1", conversationId: "conv1")
      try insertMessage(db, id: "message-2", conversationId: "conv2")
    }

    try await conversationDao.deleteConversation(createTestConversation(id: "conv1"))
    #expect(try await storage.database.read { db in try count(db, "messages") } == 1)
    try await conversationDao.deleteConversationById("conv2")
    #expect(try await storage.database.read { db in try count(db, "messages") } == 0)
  }

  @Test("incrementUnreadCount adds one per call, and concurrent calls all count")
  func incrementUnreadCountAddsOne() async throws {
    try await conversationDao.insertConversation(createTestConversation(id: "conv1"))

    try await withThrowingTaskGroup(of: Void.self) { group in
      for _ in 0..<10 {
        group.addTask { try await conversationDao.incrementUnreadCount("conv1") }
      }
      try await group.waitForAll()
    }
    try await conversationDao.incrementUnreadCount("missing")

    #expect(try await conversationDao.getConversationById("conv1")?.unreadCount == 10)
  }

  @Test("updateStatus sets the status; updateStatusIfMatches only from the expected one")
  func updateStatusAndCompareAndSet() async throws {
    try await conversationDao.insertConversation(
      createTestConversation(id: "conv1", status: "PENDING"))

    #expect(
      try await conversationDao.updateStatusIfMatches(
        conversationId: "conv1", expectedStatus: "ACTIVE", newStatus: "CLOSED") == 0)
    #expect(try await conversationDao.getConversationById("conv1")?.status == "PENDING")
    #expect(
      try await conversationDao.updateStatusIfMatches(
        conversationId: "conv1", expectedStatus: "PENDING", newStatus: "ACTIVE") == 1)
    #expect(try await conversationDao.getConversationById("conv1")?.status == "ACTIVE")
    #expect(
      try await conversationDao.updateStatusIfMatches(
        conversationId: "missing", expectedStatus: "ACTIVE", newStatus: "CLOSED") == 0)

    try await conversationDao.updateStatus(conversationId: "conv1", status: "CLOSED")
    #expect(try await conversationDao.getConversationById("conv1")?.status == "CLOSED")
  }

  @Test("the LIKE candidates are case-blind for ASCII letters; hasParticipant is exact")
  func likeCandidatesAreCaseBlind() async throws {
    try await conversationDao.insertConversation(
      createTestConversation(id: "direct", participants: participantsWith("did:key:zAbc")))

    let candidates = try await conversationDao.findDirectConversationCandidates("did:key:zABC")

    #expect(candidates.map(\.id) == ["direct"])
    #expect(ConversationMapper.firstWithParticipant(candidates, "did:key:zABC") == nil)
    #expect(try await conversationDao.findAnyConversationCandidates("did:key:zABC").isEmpty)
  }

  @Test("searchConversations reads % and _ as characters and folds the case of any letter")
  func searchConversationsLiteralAndUnicode() async throws {
    try await conversationDao.insertConversations([
      createTestConversation(id: "percent", displayName: "100% Team"),
      createTestConversation(id: "digit", displayName: "1005 Team"),
      createTestConversation(id: "underscore", displayName: "dev_ops"),
      createTestConversation(id: "letter", displayName: "devXops"),
      createTestConversation(id: "unicode", displayName: "Škola"),
    ])

    #expect(try await conversationDao.searchConversations("100%").map(\.id) == ["percent"])
    #expect(try await conversationDao.searchConversations("dev_").map(\.id) == ["underscore"])
    #expect(try await conversationDao.searchConversations("škola").map(\.id) == ["unicode"])
  }

  @Test(
    "searchConversations orders the most recent first, skips a nil display name and finds nothing for a blank query"
  )
  func searchConversationsOrder() async throws {
    try await conversationDao.insertConversations([
      createTestConversation(id: "old", displayName: "Team A", timestamp: 1),
      createTestConversation(id: "new", displayName: "Team B", timestamp: 2),
      ConversationRecord(
        id: "unnamed", displayName: nil, participants: "[]", timestamp: 3, type: "GROUP"),
    ])

    #expect(try await conversationDao.searchConversations("Team").map(\.id) == ["new", "old"])
    #expect(try await conversationDao.searchConversations("").isEmpty)
  }

  @Test("getActiveConversations orders pinned first, then the most recent, and follows changes")
  func getActiveConversationsFollowsChanges() async throws {
    try await conversationDao.insertConversations([
      createTestConversation(id: "old", timestamp: 1),
      createTestConversation(id: "new", timestamp: 2),
    ])
    var iterator = conversationDao.getActiveConversations().makeAsyncIterator()
    #expect(try await iterator.next()?.map(\.id) == ["new", "old"])

    try await conversationDao.updatePinStatus(conversationId: "old", isPinned: true)
    let pinned = try await next(&iterator) { $0.first?.id == "old" }
    #expect(pinned?.map(\.id) == ["old", "new"])

    try await conversationDao.updateStatus(conversationId: "new", status: "CLOSED")
    let hidden = try await next(&iterator) { $0.count == 1 }
    #expect(hidden?.map(\.id) == ["old"])
  }

  @Test("observeUnreadCount follows the unread counts as they change")
  func observeUnreadCountFollowsChanges() async throws {
    try await conversationDao.insertConversation(createTestConversation(id: "conv1"))
    var iterator = conversationDao.observeUnreadCount().makeAsyncIterator()
    #expect(try await iterator.next() == 0)

    try await conversationDao.incrementUnreadCount("conv1")
    #expect(try await next(&iterator) { $0 == 1 } == 1)

    try await conversationDao.updateUnreadCount(conversationId: "conv1", unreadCount: 0)
    #expect(try await next(&iterator) { $0 == 0 } == 0)
  }

  // MARK: Hidden chats and the bulk flags

  func ids(_ stream: AsyncThrowingStream<[ConversationRecord], any Error>) async throws
    -> [String]
  {
    try #require(try await first(stream)).map(\.id)
  }

  @Test("hidden conversations leave the visible list, the active list and the unread count")
  func hiddenConversationsLeaveTheLists() async throws {
    try await conversationDao.insertConversations([
      createTestConversation(id: "shown", unreadCount: 2, timestamp: 2),
      createTestConversation(id: "hidden", unreadCount: 5, timestamp: 3, isHidden: true),
    ])

    #expect(try await ids(conversationDao.getVisibleConversations()) == ["shown"])
    #expect(try await ids(conversationDao.getActiveConversations()) == ["shown"])
    #expect(try await first(conversationDao.observeUnreadCount()) == 2)
  }

  @Test("a hidden whistle leaves the active list too, and the including-hidden list keeps it")
  func hiddenWhistleLeavesTheActiveList() async throws {
    try await conversationDao.insertConversations([
      createTestConversation(id: "whistle", type: "WHISTLE", status: "PENDING", isHidden: true),
      createTestConversation(id: "chat"),
    ])

    #expect(try await ids(conversationDao.getActiveConversations()) == ["chat"])
    #expect(
      Set(try await ids(conversationDao.getActiveConversationsIncludingHidden()))
        == ["chat", "whistle"])
  }

  @Test("observeHiddenConversations lists the hidden ones of any type and status, pinned first")
  func observeHiddenConversationsListsTheHiddenOnes() async throws {
    try await conversationDao.insertConversations([
      createTestConversation(id: "plain", timestamp: 9),
      createTestConversation(id: "old", timestamp: 1, isHidden: true),
      createTestConversation(id: "new", timestamp: 5, isHidden: true),
      createTestConversation(id: "pinned", isPinned: true, timestamp: 2, isHidden: true),
      createTestConversation(
        id: "closed", timestamp: 3, type: "GROUP", status: "CLOSED", isHidden: true),
    ])

    #expect(
      try await ids(conversationDao.observeHiddenConversations())
        == ["pinned", "new", "closed", "old"])
  }

  @Test("setHidden hides and reveals the given conversations only")
  func setHiddenTouchesOnlyTheGivenRows() async throws {
    try await conversationDao.insertConversations([
      createTestConversation(id: "a"), createTestConversation(id: "b"),
      createTestConversation(id: "c"),
    ])

    try await conversationDao.setHidden(ids: ["a", "c"], hidden: true)
    #expect(try await ids(conversationDao.getVisibleConversations()) == ["b"])

    try await conversationDao.setHidden(ids: ["c"], hidden: false)
    #expect(Set(try await ids(conversationDao.getVisibleConversations())) == ["b", "c"])
  }

  @Test(
    "the bulk flags pin, mute and mark unread the given rows only, and an empty list is a no-op")
  func bulkFlagsTouchOnlyTheGivenRows() async throws {
    try await conversationDao.insertConversations([
      createTestConversation(id: "a"), createTestConversation(id: "b"),
    ])

    try await conversationDao.setPinned(ids: ["a"], pinned: true)
    try await conversationDao.setMuted(ids: ["a"], mutedUntil: .max)
    try await conversationDao.setMarkedUnread(ids: ["a"], marked: true)
    try await conversationDao.setPinned(ids: [], pinned: true)

    let a = try #require(try await conversationDao.getConversationById("a"))
    let b = try #require(try await conversationDao.getConversationById("b"))
    #expect(a.isPinned && a.mutedUntil == .max && a.markedUnread)
    #expect(!b.isPinned && b.mutedUntil == nil && !b.markedUnread)

    try await conversationDao.setPinned(ids: ["a"], pinned: false)
    #expect(try #require(try await conversationDao.getConversationById("a")).isPinned == false)
  }

  @Test("a bulk write over more ids than SQLite takes as variables still reaches every row")
  func bulkFlagsTakeManyIds() async throws {
    let ids = (0..<1200).map { "conv-\($0)" }
    try await conversationDao.insertConversations(ids.map { createTestConversation(id: $0) })

    try await conversationDao.setMuted(ids: ids, mutedUntil: .max)

    let muted = try #require(try await first(conversationDao.getVisibleConversations()))
      .filter { $0.mutedUntil != nil }
    #expect(muted.count == 1200)
  }

  @Test("observeUnreadCount counts a row marked unread by hand as one, and only without a count")
  func markedUnreadCountsAsOne() async throws {
    try await conversationDao.insertConversations([
      createTestConversation(id: "marked", markedUnread: true),
      createTestConversation(id: "counted", unreadCount: 3, markedUnread: true),
      createTestConversation(id: "mutedMarked", mutedUntil: .max, markedUnread: true),
    ])

    #expect(try await first(conversationDao.observeUnreadCount()) == 4)
  }

  @Test(
    "observeUnreadCount leaves out archived rows and a mute still running, not one that ran out")
  func unreadCountSkipsArchivedAndMuted() async throws {
    try await conversationDao.insertConversations([
      createTestConversation(id: "plain", unreadCount: 2),
      createTestConversation(id: "archived", unreadCount: 5, isArchived: true),
      createTestConversation(id: "muted", unreadCount: 7, mutedUntil: .max),
      createTestConversation(id: "ranOut", unreadCount: 3, mutedUntil: 1),
    ])

    #expect(try await first(conversationDao.observeUnreadCount()) == 5)
  }

  @Test("a message that arrives leaves an archived chat archived")
  func archivedStaysArchivedOnArrival() async throws {
    try await conversationDao.insertConversations([
      createTestConversation(id: "a", isArchived: true)
    ])

    try await conversationDao.incrementUnreadCount("a")
    try await conversationDao.addMovedMessageActivity(
      conversationId: "a", unreadCount: 1, timestamp: 5)

    let row = try #require(try await conversationDao.getConversationById("a"))
    #expect(row.isArchived && row.unreadCount == 2)
  }

  @Test("archiving unpins and unarchiving leaves the pin off, for the given ids only")
  func archiveUnpins() async throws {
    try await conversationDao.insertConversations([
      createTestConversation(id: "a", isPinned: true),
      createTestConversation(id: "b", isPinned: true),
    ])

    try await conversationDao.setArchived(ids: ["a"], archived: true)
    let archived = try #require(try await conversationDao.getConversationById("a"))
    let other = try #require(try await conversationDao.getConversationById("b"))
    try await conversationDao.setArchived(ids: ["a"], archived: false)
    let restored = try #require(try await conversationDao.getConversationById("a"))

    #expect(archived.isArchived && !archived.isPinned)
    #expect(!other.isArchived && other.isPinned)
    #expect(!restored.isArchived && !restored.isPinned)
  }

  @Test("a new row is neither hidden nor marked unread unless it says so")
  func newRowsAreNotHidden() async throws {
    try await conversationDao.insertConversation(createTestConversation(id: "plain"))

    let row = try #require(try await conversationDao.getConversationById("plain"))
    #expect(!row.isHidden && !row.markedUnread)
  }

  @Test("a contact's picture is kept for a direct chat only, with a revision that only grows")
  func contactPicture() async throws {
    try await conversationDao.insertConversations([
      createTestConversation(id: "direct"), createTestConversation(id: "group", type: "GROUP"),
    ])
    let first = Data([0xFF, 0xD8, 0xFF, 1])
    let second = Data([0xFF, 0xD8, 0xFF, 2])
    func rev() async throws -> Int64? {
      try await storage.database.read { db in
        try Int64.fetchOne(db, sql: "SELECT rev FROM contact_pictures")
      }
    }

    try await conversationDao.setContactPicture(conversationId: "direct", jpeg: first, now: 100)
    try await conversationDao.setContactPicture(conversationId: "group", jpeg: first, now: 100)
    try await conversationDao.setContactPicture(conversationId: "gone", jpeg: first, now: 100)
    #expect(try await storage.database.read { db in try count(db, "contact_pictures") } == 1)

    // A clock that went back still gives the new picture a new identity
    try await conversationDao.setContactPicture(conversationId: "direct", jpeg: second, now: 40)
    #expect(try await rev() == 101)
    #expect(try await conversationDao.contactPictureJpeg(conversationId: "direct") == second)

    try await conversationDao.setContactPicture(conversationId: "direct", jpeg: nil, now: 200)
    #expect(try await conversationDao.contactPictureJpeg(conversationId: "direct") == nil)
  }

  @Test("every read of a chat gives our picture of the contact, over one of theirs that arrives")
  func contactPictureIsShown() async throws {
    try await conversationDao.insertConversation(
      createTestConversation(id: "direct", participants: participantsWith("peer_did")))
    try await conversationDao.setContactPicture(
      conversationId: "direct", jpeg: Data([0xFF, 0xD8, 0xFF, 1]), now: 100)
    // A profile frame of theirs lands after it
    try await conversationDao.setAvatar(
      conversationId: "direct", jpeg: Data([0xFF, 0xD8, 0xFF, 2]), rev: 500)

    let rows = try await first(conversationDao.getVisibleConversationsWithNicknames())
    let listed = try #require(rows?.first)
    #expect(listed.local == ContactLocal(pictureRev: 100))
    #expect(try await conversationDao.contactLocal(of: "direct") == listed.local)
    #expect(try await conversationDao.getKnownContacts()["peer_did"]?.picture?.part == .localAvatar)

    try await conversationDao.setContactPicture(conversationId: "direct", jpeg: nil, now: 600)
    #expect(
      try await conversationDao.getKnownContacts()["peer_did"]?.picture
        == .avatar(of: "direct", rev: 500))
  }
}
