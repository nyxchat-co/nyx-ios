import GRDB
import NyxFoundation
import NyxTestSupport
import Testing

@testable import NyxPersistence

/// nyx-android's `ConversationDaoTest`, one test for each of its tests under its name, on a real
/// SQLCipher database, then the methods and behaviours it leaves out.
@Suite(.timeLimit(.minutes(1)))
struct ConversationStoreTests {
  let storage: StoreDatabase
  let conversationDao: ConversationStore

  init() throws {
    storage = try StoreDatabase()
    conversationDao = storage.conversations
  }

  /// Participants JSON with the current user plus one peer on `peerDid`.
  func participantsWith(_ peerDid: String) -> String {
    #"[{"userId":"user1","displayName":"User 1","role":"OWNER","isCurrentUser":true,"joinedAt":1000},"#
      + #"{"userId":"\#(peerDid)","displayName":"Peer","role":"MEMBER","isCurrentUser":false,"joinedAt":1000}]"#
  }

  func createTestConversation(
    id: String = "conv_test",
    displayName: String = "Test Conversation",
    participants: String =
      #"[{"userId":"user1","displayName":"User 1","role":"OWNER","isCurrentUser":true,"joinedAt":1000}]"#,
    unreadCount: Int = 0,
    isPinned: Bool = false,
    mutedUntil: Int64? = nil,
    timestamp: Int64 = SystemClock().currentTimeMillis,
    type: String = "DIRECT",
    status: String = "ACTIVE",
    orgId: String? = nil,
    logoUrl: String? = nil,
    isHidden: Bool = false,
    markedUnread: Bool = false,
    isArchived: Bool = false
  ) -> ConversationRecord {
    ConversationRecord(
      id: id, displayName: displayName, participants: participants, unreadCount: unreadCount,
      isPinned: isPinned, mutedUntil: mutedUntil, timestamp: timestamp, type: type, status: status,
      orgId: orgId, logoUrl: logoUrl, isHidden: isHidden, markedUnread: markedUnread,
      isArchived: isArchived)
  }

  @Test("insertConversation_insertsConversationSuccessfully")
  func insertConversationInsertsConversationSuccessfully() async throws {
    let conversation = createTestConversation()

    try await conversationDao.insertConversation(conversation)

    let retrievedConversation = try await conversationDao.getConversationById(conversation.id)
    #expect(retrievedConversation != nil)
    #expect(retrievedConversation?.id == conversation.id)
    #expect(retrievedConversation?.displayName == conversation.displayName)
    #expect(retrievedConversation?.type == conversation.type)
  }

  @Test("getVisibleConversations_returnsConversationsInCorrectOrder")
  func getVisibleConversationsReturnsConversationsInCorrectOrder() async throws {
    let pinnedConversation = createTestConversation(
      id: "pinned", displayName: "Pinned Chat", isPinned: true, timestamp: 2000)
    let recentConversation = createTestConversation(
      id: "recent", displayName: "Recent Chat", isPinned: false, timestamp: 3000)
    let oldConversation = createTestConversation(
      id: "old", displayName: "Old Chat", isPinned: false, timestamp: 1000)
    try await conversationDao.insertConversations([
      pinnedConversation, recentConversation, oldConversation,
    ])

    let conversations = try #require(try await first(conversationDao.getVisibleConversations()))

    #expect(conversations.count == 3)
    #expect(conversations.map(\.id) == ["pinned", "recent", "old"])
  }

  @Test("searchConversations_findsConversationsByName")
  func searchConversationsFindsConversationsByName() async throws {
    let conversation1 = createTestConversation(id: "conv1", displayName: "Team Meeting")
    let conversation2 = createTestConversation(id: "conv2", displayName: "Family Chat")
    let conversation3 = createTestConversation(id: "conv3", displayName: "Project Team")
    try await conversationDao.insertConversations([conversation1, conversation2, conversation3])

    let results = try await conversationDao.searchConversations("Team")

    #expect(results.count == 2)
    #expect(results.contains { $0.id == "conv1" })
    #expect(results.contains { $0.id == "conv3" })
    #expect(!results.contains { $0.id == "conv2" })
  }

  @Test("updateUnreadCount_updatesCountCorrectly")
  func updateUnreadCountUpdatesCountCorrectly() async throws {
    let conversation = createTestConversation(unreadCount: 0)
    try await conversationDao.insertConversation(conversation)

    try await conversationDao.updateUnreadCount(conversationId: conversation.id, unreadCount: 5)

    #expect(try await conversationDao.getConversationById(conversation.id)?.unreadCount == 5)
  }

  @Test("updateTimestamp_updatesTimestampCorrectly")
  func updateTimestampUpdatesTimestampCorrectly() async throws {
    let conversation = createTestConversation(timestamp: 1000)
    try await conversationDao.insertConversation(conversation)
    let newTimestamp: Int64 = 2000

    try await conversationDao.updateTimestamp(
      conversationId: conversation.id, timestamp: newTimestamp, now: 10_000)

    #expect(
      try await conversationDao.getConversationById(conversation.id)?.timestamp == newTimestamp)
  }

  @Test("updateTimestamp_neverMovesActivityBack")
  func updateTimestampNeverMovesActivityBack() async throws {
    // Given a conversation whose newest message is at 5000
    let conversation = createTestConversation(timestamp: 5000)
    try await conversationDao.insertConversation(conversation)

    // When a message that waited in the mediator's queue arrives, stamped with an older time
    try await conversationDao.updateTimestamp(
      conversationId: conversation.id, timestamp: 3000, now: 10_000)

    // Then the chat keeps its place in the list
    #expect(try await conversationDao.getConversationById(conversation.id)?.timestamp == 5000)
  }

  @Test("updateTimestamp_pullsATimeAheadOfNowBackBeforeComparing")
  func updateTimestampPullsATimeAheadOfNowBack() async throws {
    // Given a conversation stamped far ahead of now, by a clock that was ahead once
    let conversation = createTestConversation(timestamp: 90_000)
    try await conversationDao.insertConversation(conversation)

    // When a message from now arrives
    try await conversationDao.updateTimestamp(
      conversationId: conversation.id, timestamp: 5_000, now: 6_000)

    // Then the stale future time is gone: the chat is back at now, not held at 90_000
    #expect(try await conversationDao.getConversationById(conversation.id)?.timestamp == 6_000)
  }

  @Test("updatePinStatus_togglesPinStatusCorrectly")
  func updatePinStatusTogglesPinStatusCorrectly() async throws {
    let conversation = createTestConversation(isPinned: false)
    try await conversationDao.insertConversation(conversation)

    try await conversationDao.updatePinStatus(conversationId: conversation.id, isPinned: true)

    #expect(try await conversationDao.getConversationById(conversation.id)?.isPinned == true)
  }

  @Test("updateMuteStatus_togglesMuteStatusCorrectly")
  func updateMuteStatusTogglesMuteStatusCorrectly() async throws {
    let conversation = createTestConversation()
    try await conversationDao.insertConversation(conversation)

    try await conversationDao.updateMuteStatus(conversationId: conversation.id, mutedUntil: 5_000)

    #expect(try await conversationDao.getConversationById(conversation.id)?.mutedUntil == 5_000)
  }

  @Test("getConversationsByType_filtersConversationsByType")
  func getConversationsByTypeFiltersConversationsByType() async throws {
    let directConversation = createTestConversation(id: "direct", type: "DIRECT")
    let groupConversation = createTestConversation(id: "group", type: "GROUP")
    try await conversationDao.insertConversations([directConversation, groupConversation])

    let directConversations = try await conversationDao.getConversationsByType("DIRECT")

    #expect(directConversations.count == 1)
    #expect(directConversations.first?.id == "direct")
    #expect(directConversations.first?.type == "DIRECT")
  }

  @Test("findDirectConversationCandidates_findsCorrectConversation")
  func findDirectConversationCandidatesFindsCorrectConversation() async throws {
    let participants =
      #"[{"userId":"user1","displayName":"User 1","role":"OWNER","isCurrentUser":true,"joinedAt":1000},"#
      + #"{"userId":"target_user","displayName":"Target User","role":"MEMBER","isCurrentUser":false,"joinedAt":1000}]"#
    let directConversation = createTestConversation(
      id: "direct", participants: participants, type: "DIRECT")
    let groupConversation = createTestConversation(id: "group", type: "GROUP")
    try await conversationDao.insertConversations([directConversation, groupConversation])

    let candidates = try await conversationDao.findDirectConversationCandidates("target_user")
    let found = ConversationMapper.firstWithParticipant(candidates, "target_user")

    #expect(found != nil)
    #expect(found?.id == "direct")
    #expect(found?.type == "DIRECT")
  }

  @Test("findDirectConversationCandidates_doesNotMatchOnPeerChosenDisplayName")
  func findDirectConversationCandidatesDoesNotMatchOnPeerChosenDisplayName() async throws {
    // A peer who names themselves after somebody's DID makes the LIKE pattern match the
    // serialized participants, so this row comes back as a candidate.
    let spoofed =
      #"[{"userId":"user1","displayName":"User 1","role":"OWNER","isCurrentUser":true,"joinedAt":1000},"#
      + #"{"userId":"mallory","displayName":"target_user","role":"MEMBER","isCurrentUser":false,"joinedAt":1000}]"#
    try await conversationDao.insertConversation(
      createTestConversation(id: "spoofed", participants: spoofed, type: "DIRECT"))

    let candidates = try await conversationDao.findDirectConversationCandidates("target_user")
    let found = ConversationMapper.firstWithParticipant(candidates, "target_user")

    #expect(candidates.count == 1)
    #expect(found == nil)
  }

  @Test("deleteConversation_removesConversation")
  func deleteConversationRemovesConversation() async throws {
    let conversation = createTestConversation()
    try await conversationDao.insertConversation(conversation)
    #expect(try await conversationDao.getConversationById(conversation.id) != nil)

    try await conversationDao.deleteConversation(conversation)

    #expect(try await conversationDao.getConversationById(conversation.id) == nil)
  }

  @Test("observeUnreadCount_sumsOnlyActiveUnmutedConversations")
  func observeUnreadCountSumsOnlyActiveUnmutedConversations() async throws {
    try await conversationDao.insertConversations([
      createTestConversation(id: "active_a", unreadCount: 3),
      createTestConversation(id: "active_b", unreadCount: 4),
      createTestConversation(id: "muted", unreadCount: 100, mutedUntil: .max),
      createTestConversation(id: "pending", unreadCount: 50, status: "PENDING"),
      createTestConversation(
        id: "muted_pending", unreadCount: 7, mutedUntil: .max, status: "PENDING"),
    ])

    #expect(try await first(conversationDao.observeUnreadCount()) == 7)
  }

  @Test("observeUnreadCount_returnsZeroWhenThereAreNoConversations")
  func observeUnreadCountReturnsZeroWhenThereAreNoConversations() async throws {
    #expect(try await first(conversationDao.observeUnreadCount()) == 0)
  }

  @Test("observeUnreadCount_returnsZeroWhenEveryUnreadConversationIsMuted")
  func observeUnreadCountReturnsZeroWhenEveryUnreadConversationIsMuted() async throws {
    try await conversationDao.insertConversation(
      createTestConversation(id: "muted", unreadCount: 12, mutedUntil: .max))

    #expect(try await first(conversationDao.observeUnreadCount()) == 0)
  }

  @Test("observeUnreadCount_reemitsWhenMuteStateChanges")
  func observeUnreadCountReemitsWhenMuteStateChanges() async throws {
    try await conversationDao.insertConversation(
      createTestConversation(id: "chatty", unreadCount: 5))
    #expect(try await first(conversationDao.observeUnreadCount()) == 5)

    try await conversationDao.updateMuteStatus(conversationId: "chatty", mutedUntil: .max)

    #expect(try await first(conversationDao.observeUnreadCount()) == 0)
  }

  @Test("deleteConversationById_removesConversation")
  func deleteConversationByIdRemovesConversation() async throws {
    let conversation = createTestConversation()
    try await conversationDao.insertConversation(conversation)

    try await conversationDao.deleteConversationById(conversation.id)

    #expect(try await conversationDao.getConversationById(conversation.id) == nil)
  }

  @Test("deleteConversationById_isANoOpForAnUnknownId")
  func deleteConversationByIdIsANoOpForAnUnknownId() async throws {
    let conversation = createTestConversation()
    try await conversationDao.insertConversation(conversation)

    try await conversationDao.deleteConversationById("not_a_real_id")

    #expect(try await conversationDao.getConversationById(conversation.id) != nil)
  }

  // MARK: - Whistle routing

  @Test("findPeerConversationCandidates_matchesAnAcceptedWhistle")
  func findPeerConversationCandidatesMatchesAnAcceptedWhistle() async throws {
    try await conversationDao.insertConversation(
      createTestConversation(
        id: "whistle", participants: participantsWith("thread_did"), type: "WHISTLE",
        status: "ACTIVE", orgId: "org_demo_news"))

    let candidates = try await conversationDao.findPeerConversationCandidates("thread_did")
    let found = ConversationMapper.firstWithParticipant(candidates, "thread_did")

    #expect(found?.id == "whistle")
  }

  @Test("findPeerConversationCandidates_ignoresAPendingWhistle")
  func findPeerConversationCandidatesIgnoresAPendingWhistle() async throws {
    // Two whistles to the same organisation, neither accepted yet, and therefore both carrying
    // the organisation's shared public opener DID
    try await conversationDao.insertConversations([
      createTestConversation(
        id: "whistle_1", participants: participantsWith("opener_did"), type: "WHISTLE",
        status: "PENDING"),
      createTestConversation(
        id: "whistle_2", participants: participantsWith("opener_did"), type: "WHISTLE",
        status: "PENDING"),
    ])

    let candidates = try await conversationDao.findPeerConversationCandidates("opener_did")

    // A message from the opener DID must not land in whichever whistle matched first; a message
    // from a thread DID before its rebind matches nothing here either - both are dropped, which
    // is correct: the handshake has not established that thread yet.
    #expect(candidates.isEmpty)
  }

  @Test("findPeerConversationCandidates_stillMatchesADirectConversationThatIsPending")
  func findPeerConversationCandidatesStillMatchesADirectConversationThatIsPending() async throws {
    try await conversationDao.insertConversation(
      createTestConversation(
        id: "direct", participants: participantsWith("peer_did"), type: "DIRECT",
        status: "PENDING"))

    let candidates = try await conversationDao.findPeerConversationCandidates("peer_did")

    #expect(candidates.count == 1)
  }

  @Test("findWhistleConversationCandidates_reachesAPendingWhistleTheHandshakeHasToRebind")
  func findWhistleConversationCandidatesReachesAPendingWhistleTheHandshakeHasToRebind()
    async throws
  {
    try await conversationDao.insertConversations([
      createTestConversation(
        id: "whistle", participants: participantsWith("opener_did"), type: "WHISTLE",
        status: "PENDING"),
      createTestConversation(
        id: "direct", participants: participantsWith("opener_did"), type: "DIRECT"),
    ])

    let candidates = try await conversationDao.findWhistleConversationCandidates("opener_did")

    #expect(candidates.map(\.id) == ["whistle"])
  }

  @Test("updateParticipants_rebindsTheOrganisationWithoutTouchingTheRestOfTheRow")
  func updateParticipantsRebindsTheOrganisationWithoutTouchingTheRestOfTheRow() async throws {
    try await conversationDao.insertConversation(
      createTestConversation(
        id: "whistle", participants: participantsWith("opener_did"), unreadCount: 2,
        type: "WHISTLE", status: "PENDING", orgId: "org_demo_news",
        logoUrl: "https://mediator.example.org/orgs/org_demo_news/logo.png"))

    try await conversationDao.updateParticipants(
      conversationId: "whistle", participants: participantsWith("thread_did"))

    let row = try #require(try await conversationDao.getConversationById("whistle"))
    #expect(row.participants.contains("thread_did"))
    #expect(!row.participants.contains("opener_did"))
    #expect(row.unreadCount == 2)
    #expect(row.orgId == "org_demo_news")
    #expect(row.logoUrl == "https://mediator.example.org/orgs/org_demo_news/logo.png")
    #expect(row.status == "PENDING")
  }

  @Test("insertConversation_roundTripsTheWhistleColumns")
  func insertConversationRoundTripsTheWhistleColumns() async throws {
    try await conversationDao.insertConversation(
      createTestConversation(
        id: "whistle", type: "WHISTLE", status: "PENDING", orgId: "org_demo_news",
        logoUrl: "https://mediator.example.org/orgs/org_demo_news/logo.png"))

    let row = try await conversationDao.getConversationById("whistle")

    #expect(row?.orgId == "org_demo_news")
    #expect(row?.logoUrl == "https://mediator.example.org/orgs/org_demo_news/logo.png")
  }

  @Test("insertConversation_leavesTheWhistleColumnsNullForADirectConversation")
  func insertConversationLeavesTheWhistleColumnsNullForADirectConversation() async throws {
    try await conversationDao.insertConversation(createTestConversation(id: "direct"))

    let row = try await conversationDao.getConversationById("direct")

    #expect(row?.orgId == nil)
    #expect(row?.logoUrl == nil)
  }

  @Test("findAnyConversationCandidates_matchesEveryTypeAndStatus")
  func findAnyConversationCandidatesMatchesEveryTypeAndStatus() async throws {
    // A direct chat, a group and a pending whistle all share one DID: before a whistle accept
    // rebinds onto a DID, it must not already be spoken for anywhere.
    try await conversationDao.insertConversations([
      createTestConversation(
        id: "direct", participants: participantsWith("shared_did"), type: "DIRECT"),
      createTestConversation(
        id: "group", participants: participantsWith("shared_did"), type: "GROUP"),
      createTestConversation(
        id: "whistle", participants: participantsWith("shared_did"), type: "WHISTLE",
        status: "PENDING"),
    ])

    let candidates = try await conversationDao.findAnyConversationCandidates("shared_did")

    #expect(Set(candidates.map(\.id)) == ["direct", "group", "whistle"])
  }

  @Test("findAnyConversationCandidates_returnsNothingForAnUnusedDid")
  func findAnyConversationCandidatesReturnsNothingForAnUnusedDid() async throws {
    try await conversationDao.insertConversation(
      createTestConversation(id: "direct", participants: participantsWith("peer_did")))

    let candidates = try await conversationDao.findAnyConversationCandidates("fresh_thread_did")

    #expect(candidates.isEmpty)
  }

  @Test("findAnyConversationCandidates_readsPercentAndUnderscoreAsPlainCharacters")
  func findAnyConversationCandidatesReadsPercentAndUnderscoreAsPlainCharacters() async throws {
    try await conversationDao.insertConversations([
      createTestConversation(
        id: "underscore", participants: participantsWith("did:peer:2.Ez6_abc")),
      createTestConversation(id: "letter", participants: participantsWith("did:peer:2.Ez6Xabc")),
    ])

    let underscore = try await conversationDao.findAnyConversationCandidates("did:peer:2.Ez6_abc")
    let percent = try await conversationDao.findAnyConversationCandidates("did:peer:2.Ez6%")
    let bareUnderscore = try await conversationDao.findAnyConversationCandidates("_")

    // A LIKE would have matched "letter" for the first and both rows for the other two: `_` is
    // not "any one character" and `%` is not "anything"
    #expect(underscore.map(\.id) == ["underscore"])
    #expect(percent.isEmpty)
    #expect(bareUnderscore.map(\.id) == ["underscore"])
  }

  @Test("getParticipantsOfOtherConversations_returnsEveryOtherRowOfAnyTypeAndStatus")
  func getParticipantsOfOtherConversationsReturnsEveryOtherRowOfAnyTypeAndStatus() async throws {
    try await conversationDao.insertConversations([
      createTestConversation(
        id: "group", participants: participantsWith("group_member_did"), type: "GROUP"),
      createTestConversation(
        id: "direct", participants: participantsWith("peer_did"), type: "DIRECT"),
      createTestConversation(
        id: "whistle", participants: participantsWith("opener_did"), type: "WHISTLE",
        status: "PENDING"),
    ])

    let others = try await conversationDao.getParticipantsOfOtherConversations("group")

    #expect(Set(others) == [participantsWith("peer_did"), participantsWith("opener_did")])
  }

  // MARK: - What the conversation list shows

  @Test("getActiveConversations_includesWhistlesInEveryStatus")
  func getActiveConversationsIncludesWhistlesInEveryStatus() async throws {
    try await conversationDao.insertConversations([
      createTestConversation(id: "whistle_pending", type: "WHISTLE", status: "PENDING"),
      createTestConversation(id: "whistle_active", type: "WHISTLE", status: "ACTIVE"),
      createTestConversation(id: "whistle_closed", type: "WHISTLE", status: "CLOSED"),
      createTestConversation(id: "direct_active", type: "DIRECT", status: "ACTIVE"),
      createTestConversation(id: "direct_pending", type: "DIRECT", status: "PENDING"),
    ])

    let listed = try #require(try await first(conversationDao.getActiveConversations()))

    // A PENDING whistle may never be picked up by the organisation, and the person who hits
    // send has to see their report - and a CLOSED one must stay readable, which is what the
    // close flow promises. A PENDING *direct* conversation is the scanner's side of an
    // invitation the other person has not accepted: it is listed, so the user sees it waiting
    // or expired, and its chat takes no message.
    #expect(
      Set(listed.map(\.id)) == [
        "whistle_pending", "whistle_active", "whistle_closed", "direct_active", "direct_pending",
      ])
  }

  @Test("getActiveConversations_aGroupWeLeftStaysInTheList")
  func getActiveConversationsAGroupWeLeftStaysInTheList() async throws {
    // A group we left is CLOSED, the same status a closed whistle has, which the leave flow
    // writes but which the query must not pick up by status alone
    try await conversationDao.insertConversations([
      createTestConversation(id: "group_active", type: "GROUP", status: "ACTIVE"),
      createTestConversation(id: "group_left", type: "GROUP", status: "CLOSED"),
      createTestConversation(id: "group_pending", type: "GROUP", status: "PENDING"),
      createTestConversation(id: "direct_closed", type: "DIRECT", status: "CLOSED"),
    ])

    let listed = try #require(try await first(conversationDao.getActiveConversations()))

    #expect(Set(listed.map(\.id)) == ["group_active", "group_left"])
  }

  @Test("observeUnreadCount_ignoresWhistlesOfEveryStatus")
  func observeUnreadCountIgnoresWhistlesOfEveryStatus() async throws {
    try await conversationDao.insertConversations([
      createTestConversation(
        id: "whistle_pending", unreadCount: 2, type: "WHISTLE", status: "PENDING"),
      createTestConversation(
        id: "whistle_active", unreadCount: 3, type: "WHISTLE", status: "ACTIVE"),
      createTestConversation(
        id: "whistle_closed", unreadCount: 4, type: "WHISTLE", status: "CLOSED"),
      createTestConversation(id: "direct_active", unreadCount: 5, type: "DIRECT", status: "ACTIVE"),
    ])

    // Whistles are reachable from the Whistles tab only, so the Chats badge counting them would
    // point the user at a tab where the unread message is not
    #expect(try await first(conversationDao.observeUnreadCount()) == 5)
  }

  @Test("addMovedMessageActivity_addsTheUnreadCountAndMovesTheTimestampForward")
  func addMovedMessageActivityAddsTheUnreadCountAndMovesTheTimestampForward() async throws {
    try await conversationDao.insertConversation(
      createTestConversation(id: "live", unreadCount: 1, timestamp: 1_000))

    try await conversationDao.addMovedMessageActivity(
      conversationId: "live", unreadCount: 2, timestamp: 5_000)

    let row = try await conversationDao.getConversationById("live")
    #expect(row?.unreadCount == 3)
    #expect(row?.timestamp == 5_000)
  }

  @Test("addMovedMessageActivity_neverMovesTheTimestampBack")
  func addMovedMessageActivityNeverMovesTheTimestampBack() async throws {
    try await conversationDao.insertConversation(
      createTestConversation(id: "live", unreadCount: 0, timestamp: 9_000))

    try await conversationDao.addMovedMessageActivity(
      conversationId: "live", unreadCount: 1, timestamp: 5_000)

    let row = try await conversationDao.getConversationById("live")
    #expect(row?.unreadCount == 1)
    #expect(row?.timestamp == 9_000)
  }
}
