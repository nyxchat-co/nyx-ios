import Foundation
import GRDB
import NyxDomain
import NyxPersistence
import NyxTestSupport
import Testing

@testable import NyxData

/// Conversation-level operations of `MessageRepositoryImpl`: ported from nyx-android's
/// `MessageRepositoryImplConversationTest`. Deleting a conversation, muting it, the unread stream
/// that feeds the bottom-bar badge, the `pending` rows an INVITE-ACCEPT can bind to, folding the
/// leftover ones into the row that went live, and which row a sender's message is routed to.
///
/// The delete is the interesting one: a group conversation's id doubles as the protocol
/// `group_id`, so its rows live in four more tables that the cascade does not reach: members,
/// outgoing and incoming invites, and the roster outbox.
///
/// The Android test mocks the DAOs and checks that a write ran inside the transaction by the
/// transaction depth at the write. Here the stores are real, so a write is shown to be inside the
/// transaction by a later write of the same delete failing (`TestDatabase.failWrites`) and the
/// whole delete rolling back with it; a call that must not happen is shown by the rows it would
/// have changed, or by the SQL write log.
@Suite(.timeLimit(.minutes(1)))
struct MessageRepositoryImplConversationTests {
  static let conversationId = "conversation-1"
  static let peerDid = "did:peer:2.Ez6LSpeerFromTheQrCode"
  static let selfDid = "did:peer:2.Ez6LSourFirstPairwiseDid"
  static let otherSelfDid = "did:peer:2.Ez6LSourSecondPairwiseDid"
  static let siblingId = "conversation-first-scan"
  static let liveId = "conversation-second-scan"
  static let threadDid = "did:peer:2.Ez6LSorganisationThreadDid"
  static let memberDid = "did:peer:2.Ez6LSmemberGroupDid"
  static let otherMemberDid = "did:peer:2.Ez6LSotherMemberGroupDid"
  static let ourGroupDid = "did:peer:2.Ez6LSourGroupDid"

  let harness: MessageHarness

  init() throws {
    harness = try MessageHarness()
  }

  private var repository: MessageRepositoryImpl { harness.repository }
  private var db: TestDatabase { harness.db }

  @Test("should delete messages and the conversation row for a direct chat")
  func deleteMessagesAndTheRowForADirectChat() async throws {
    // Given
    try await db.insert(conversationEntity(.direct))
    try await db.store(message("message-1", in: Self.conversationId, from: Self.peerDid))

    // When
    try await repository.deleteConversation(Self.conversationId)

    // Then
    #expect(try await db.messages.getMessageById("message-1") == nil)
    #expect(try await db.conversations.getConversationById(Self.conversationId) == nil)
  }

  @Test("should leave the group tables alone when deleting a direct chat")
  func leaveTheGroupTablesAloneForADirectChat() async throws {
    // Given group rows filed under the same id, which only a group's delete may touch
    try await db.insert(conversationEntity(.direct))
    try await givenGroupTables()

    // When
    try await repository.deleteConversation(Self.conversationId)

    // Then
    #expect(try await groupTables() == GroupTables(members: 2, invites: 1, incoming: 1, roster: 2))
  }

  @Test("should also clear members and invites when deleting a group")
  func clearMembersAndInvitesForAGroup() async throws {
    // Given a group conversation, whose id is the protocol group_id
    try await db.insert(conversationEntity(.group))
    try await givenGroupTables()

    // When
    try await repository.deleteConversation(Self.conversationId)

    // Then
    let left = try await groupTables()
    #expect(left.members == 0 && left.invites == 0 && left.incoming == 0)
    #expect(try await db.conversations.getConversationById(Self.conversationId) == nil)
  }

  @Test("should drop the group's queued rosters inside the delete transaction")
  func dropQueuedRostersInsideTheTransaction() async throws {
    // Given a group whose roster is still owed to some members
    try await db.insert(conversationEntity(.group))
    try await givenGroupTables()

    // When the delete's last write fails, the cleared queue comes back with the rest
    try await db.failWrites("delete", on: "conversations", event: "DELETE", message: "disk full")
    await #expect(throws: DatabaseError.self) {
      try await repository.deleteConversation(Self.conversationId)
    }
    #expect(try await groupTables().roster == 2)

    // When the delete goes through
    try await db.stopFailing("delete")
    try await repository.deleteConversation(Self.conversationId)

    // Then no member group DID of a deleted group stays at rest, and the queue goes with the member
    // rows or not at all
    #expect(try await groupTables().roster == 0)
  }

  @Test("should send nothing to the network when deleting a group")
  func sendNothingWhenDeletingAGroup() async throws {
    // Given leaving a group is a separate feature with its own protocol frame
    try await db.insert(conversationEntity(.group))

    // When
    try await repository.deleteConversation(Self.conversationId)

    // Then the peers keep their copy; this is a local delete
    #expect(harness.socket.calls.isEmpty)
    #expect(harness.navia.packs.isEmpty && harness.navia.inserts.isEmpty)
  }

  @Test("should do nothing when the conversation is already gone")
  func doNothingWhenAlreadyGone() async throws {
    // Given
    try await db.logWrites()

    // When
    try await repository.deleteConversation(Self.conversationId)

    // Then
    #expect(try await db.writes().isEmpty)
    #expect(harness.advertiser.advertisedLater.isEmpty)
  }

  @Test("should write the mute end through to the conversation row")
  func writeTheMuteEndThrough() async throws {
    // Given
    try await db.insert(conversationEntity(.direct))

    // When / Then
    try await repository.setConversationMuted(
      conversationId: Self.conversationId, mutedUntil: 9_000)
    #expect(
      try await db.conversations.getConversationById(Self.conversationId)?.mutedUntil == 9_000)
    try await repository.setConversationMuted(conversationId: Self.conversationId, mutedUntil: nil)
    #expect(try await db.conversations.getConversationById(Self.conversationId)?.mutedUntil == nil)
  }

  @Test("should forward the unread count stream")
  func forwardTheUnreadCountStream() async throws {
    // Given
    try await db.insert(
      directRow("chat-1", .active, self: Self.selfDid, peer: Self.peerDid, unreadCount: 2),
      directRow("chat-2", .active, self: Self.otherSelfDid, peer: Self.peerDid, unreadCount: 3))

    // When
    let count = try await first(repository.observeUnreadCount())

    // Then
    #expect(count == 5)
  }

  @Test("should perform the delete inside a transaction")
  func performTheDeleteInsideATransaction() async throws {
    // Given a group with rows in every table its delete writes
    try await db.insert(conversationEntity(.group))
    try await givenGroupTables()
    try await db.store(message("message-1", in: Self.conversationId, from: Self.memberDid))
    try await db.contacts.insertContact(
      ContactRecord(id: Self.conversationId, displayName: "Test", did: Self.memberDid))

    // When its final write fails
    try await db.failWrites("delete", on: "conversations", event: "DELETE", message: "disk full")
    await #expect(throws: DatabaseError.self) {
      try await repository.deleteConversation(Self.conversationId)
    }

    // Then the writes across the tables did not land, as they have to land or not together
    #expect(try await groupTables() == GroupTables(members: 2, invites: 1, incoming: 1, roster: 2))
    #expect(try await db.messages.getMessageById("message-1") != nil)
    #expect(try await db.contacts.getContactById(Self.conversationId) != nil)
    #expect(harness.transaction.depth == 0, "Transaction should be closed afterwards")

    // When it goes through, in one transaction
    try await db.stopFailing("delete")
    try await repository.deleteConversation(Self.conversationId)

    // Then
    #expect(harness.transaction.opened == 2)
    #expect(harness.transaction.depth == 0, "Transaction should be closed afterwards")
    #expect(try await groupTables() == GroupTables(members: 0, invites: 0, incoming: 0, roster: 0))
  }

  @Test("should propagate a mid-delete failure and leave the conversation row alone")
  func propagateAMidDeleteFailure() async throws {
    // Given a group whose member cleanup blows up partway through
    try await db.insert(conversationEntity(.group))
    try await givenGroupTables()
    try await db.failWrites(
      "members", on: "group_members", event: "DELETE", message: "database is locked")

    // When / Then the throw is what makes the transaction roll back, so it must escape
    let thrown = await #expect(throws: DatabaseError.self) {
      try await repository.deleteConversation(Self.conversationId)
    }
    #expect(thrown?.message == "database is locked")

    // The conversation row is never reached, so nothing is orphaned behind a deleted parent
    #expect(try await db.conversations.getConversationById(Self.conversationId) != nil)
    #expect(harness.transaction.depth == 0, "Transaction should be closed afterwards")
  }

  // MARK: - PENDING rows an INVITE-ACCEPT can bind to

  @Test("should list every PENDING direct row whose peer is the DID")
  func listEveryPendingRowOfThePeer() async throws {
    // Given the same QR code scanned twice, one row per pairwise DID of ours
    try await db.insert(
      directRow("first-scan", .pending, self: Self.selfDid, peer: Self.peerDid),
      directRow("second-scan", .pending, self: Self.otherSelfDid, peer: Self.peerDid))

    // When
    let found = try await repository.findPendingDirectConversations(peerDid: Self.peerDid)

    // Then
    #expect(found.map(\.id) == ["first-scan", "second-scan"])
  }

  @Test("should leave an ACTIVE row out of the PENDING rows")
  func leaveAnActiveRowOut() async throws {
    // Given
    try await db.insert(
      directRow("live", .active, self: Self.selfDid, peer: Self.peerDid),
      directRow("waiting", .pending, self: Self.otherSelfDid, peer: Self.peerDid))

    // When
    let found = try await repository.findPendingDirectConversations(peerDid: Self.peerDid)

    // Then
    #expect(found.map(\.id) == ["waiting"])
  }

  @Test("should not match a DID that only appears in a display name")
  func notMatchADidInADisplayName() async throws {
    // Given a peer that named itself after the DID; the SQL LIKE still lists the row
    try await db.insert(
      directRow(
        "impostor", .pending, self: Self.selfDid, peer: "did:peer:2.Ez6LSsomeoneElse",
        peerName: Self.peerDid))

    // When
    let found = try await repository.findPendingDirectConversations(peerDid: Self.peerDid)

    // Then
    #expect(found.isEmpty)
  }

  @Test("should not match a row where the DID is our own")
  func notMatchOurOwnDid() async throws {
    // Given a row where the DID is the current user's, not the peer's
    try await db.insert(
      directRow("ours", .pending, self: Self.peerDid, peer: "did:peer:2.Ez6LSsomeoneElse"))

    // When
    let found = try await repository.findPendingDirectConversations(peerDid: Self.peerDid)

    // Then
    #expect(found.isEmpty)
  }

  @Test("should list nothing for a blank DID without querying")
  func listNothingForABlankDid() async throws {
    // Given a PENDING row whose peer has a blank DID, which a blank LIKE pattern would match, as
    // it matches every direct row
    try await db.insert(directRow("blank", .pending, self: Self.selfDid, peer: ""))

    // When
    let found = try await repository.findPendingDirectConversations(peerDid: "")

    // Then
    #expect(found.isEmpty)
  }

  // MARK: - Routing a message by its sender

  @Test("should route to the row that is not PENDING when a PENDING row for the peer comes first")
  func routeToTheRowThatIsNotPending() async throws {
    // Given a leftover PENDING row from a second scan that could not be removed, listed ahead of
    // the ACTIVE row for the same peer (the SQL has no ORDER BY, so rowid order)
    try await db.insert(
      directRow("leftover", .pending, self: Self.selfDid, peer: Self.peerDid),
      directRow("live", .active, self: Self.otherSelfDid, peer: Self.peerDid))

    // When
    let found = try await repository.findConversationByParticipantDid(Self.peerDid)

    // Then the peer's message lands in the chat the user can see, not in the hidden row
    #expect(found?.id == "live")
  }

  @Test("should still route to a PENDING row when it is the only one for the peer")
  func routeToTheOnlyPendingRow() async throws {
    // Given
    try await db.insert(directRow("waiting", .pending, self: Self.selfDid, peer: Self.peerDid))

    // When
    let found = try await repository.findConversationByParticipantDid(Self.peerDid)

    // Then
    #expect(found?.id == "waiting")
  }

  @Test("should not route to a row that only names the DID when a PENDING row really has it")
  func notRouteToARowThatOnlyNamesTheDid() async throws {
    // Given an ACTIVE row whose peer only calls itself by the DID, ahead of the real one
    try await db.insert(
      directRow(
        "impostor", .active, self: Self.selfDid, peer: "did:peer:2.Ez6LSsomeoneElse",
        peerName: Self.peerDid),
      directRow("waiting", .pending, self: Self.otherSelfDid, peer: Self.peerDid))

    // When
    let found = try await repository.findConversationByParticipantDid(Self.peerDid)

    // Then the preference for a live row never outranks the exact participant match
    #expect(found?.id == "waiting")
  }

  // MARK: - Folding a leftover PENDING row into the live one

  @Test("should move a leftover row's messages to the live row and then delete it")
  func moveALeftoverRowsMessagesThenDeleteIt() async throws {
    // Given a leftover PENDING row that caught two of the peer's messages before the accept
    try await db.insert(
      directRow(
        Self.siblingId, .pending, self: Self.selfDid, peer: Self.peerDid, unreadCount: 2,
        timestamp: 5_000),
      directRow(Self.liveId, .active, self: Self.otherSelfDid, peer: Self.peerDid))
    try await db.store(message("caught-1", in: Self.siblingId, from: Self.peerDid, at: 4_000))
    try await db.store(message("caught-2", in: Self.siblingId, from: Self.peerDid, at: 5_000))
    // ...one with a picture, which the Media tab of whichever chat holds the message lists
    try await db.attachments.insertAttachments([
      AttachmentRecord(
        id: "caught-1-item", messageId: "caught-1", conversationId: Self.siblingId,
        messageTimestamp: 4_000, itemIndex: 0, kind: "IMAGE", mediaType: "image/jpeg", size: 1_000,
        paddedSize: 1_024, transferState: "REMOTE")
    ])
    try await db.contacts.insertContact(
      ContactRecord(id: Self.siblingId, displayName: "Bojana", did: Self.peerDid))

    // When
    let removed = try await repository.removePendingDirectConversation(
      Self.siblingId, moveMessagesTo: Self.liveId)

    // Then the messages survive in the live chat, unread and ordered by their time
    #expect(removed)
    // and so does the picture, filed under the live chat and listed in its Media tab
    let item = try #require(try await db.attachments.getAttachment("caught-1-item"))
    #expect(item.conversationId == Self.liveId)
    #expect(item.messageTimestamp == 4_000)
    let media = try await firstValue(
      of: db.attachments.observeMediaItems(conversationId: Self.liveId, now: 0, limit: 10))
    #expect(media.map(\.id) == ["caught-1-item"])
    #expect(
      try await firstValue(
        of: db.attachments.observeMediaItems(conversationId: Self.siblingId, now: 0, limit: 10)
      ).isEmpty)
    #expect(try await db.messages.getMessageById("caught-1")?.conversationId == Self.liveId)
    #expect(try await db.messages.getMessageById("caught-2")?.conversationId == Self.liveId)
    let live = try #require(try await db.conversations.getConversationById(Self.liveId))
    #expect(live.unreadCount == 2 && live.timestamp == 5_000)
    #expect(try await db.contacts.getContactById(Self.siblingId) == nil)
    #expect(try await db.conversations.getConversationById(Self.siblingId) == nil)
    // and the status check, the move and the delete are one transaction
    #expect(harness.transaction.opened == 1)
    #expect(harness.transaction.depth == 0, "Transaction should be closed afterwards")
  }

  @Test("should leave the live row's activity alone when the leftover row holds no messages")
  func leaveTheLiveRowsActivityAlone() async throws {
    // Given
    try await db.insert(
      directRow(Self.siblingId, .pending, self: Self.selfDid, peer: Self.peerDid, unreadCount: 1),
      directRow(Self.liveId, .active, self: Self.otherSelfDid, peer: Self.peerDid))
    try await db.logWrites()

    // When
    let removed = try await repository.removePendingDirectConversation(
      Self.siblingId, moveMessagesTo: Self.liveId)

    // Then
    #expect(removed)
    #expect(try await db.writes() == ["delete conversation \(Self.siblingId)"])
  }

  @Test("should keep a row that went ACTIVE after the caller listed it")
  func keepARowThatWentActive() async throws {
    // Given two accepts for the same peer handled at once: by the time this delete runs, the other
    // accept has activated the row the caller read as PENDING
    try await db.insert(
      directRow(Self.siblingId, .active, self: Self.selfDid, peer: Self.peerDid),
      directRow(Self.liveId, .active, self: Self.otherSelfDid, peer: Self.peerDid))
    try await db.store(message("caught-1", in: Self.siblingId, from: Self.peerDid))
    try await db.contacts.insertContact(
      ContactRecord(id: Self.siblingId, displayName: "Bojana", did: Self.peerDid))

    // When
    let removed = try await repository.removePendingDirectConversation(
      Self.siblingId, moveMessagesTo: Self.liveId)

    // Then an accept never removes an ACTIVE row, and nothing of it moves
    #expect(!removed)
    #expect(try await db.messages.getMessageById("caught-1")?.conversationId == Self.siblingId)
    #expect(try await db.contacts.getContactById(Self.siblingId) != nil)
    #expect(try await db.conversations.getConversationById(Self.siblingId) != nil)
  }

  @Test(
    "a fold keeps our picture and nickname of the chat that goes, unless the kept one has its own",
    arguments: [false, true])
  func foldKeepsOurOwn(keptHasItsOwn: Bool) async throws {
    // A second pairing: two live chats with one person, each on its own DIDs
    try await db.insert(
      directRow(Self.siblingId, .active, self: Self.selfDid, peer: Self.peerDid),
      directRow(Self.liveId, .active, self: Self.otherSelfDid, peer: Self.memberDid))
    try await db.contacts.insertContact(
      ContactRecord(
        id: Self.siblingId, displayName: "Bojana", did: Self.peerDid, nickname: "Boki"))
    try await db.contacts.insertContact(
      ContactRecord(
        id: Self.liveId, displayName: "Bojana", did: Self.memberDid,
        nickname: keptHasItsOwn ? "Bo" : nil))
    let going = Data([0xFF, 0xD8, 0xFF, 1])
    let staying = Data([0xFF, 0xD8, 0xFF, 2])
    try await db.conversations.setContactPicture(
      conversationId: Self.siblingId, jpeg: going, now: 1)
    if keptHasItsOwn {
      try await db.conversations.setContactPicture(
        conversationId: Self.liveId, jpeg: staying, now: 2)
    }

    #expect(
      try await repository.foldDirectConversation(Self.siblingId, into: Self.liveId))

    #expect(
      try await db.conversations.contactPictureJpeg(conversationId: Self.liveId)
        == (keptHasItsOwn ? staying : going))
    #expect(
      try await db.contacts.getContactById(Self.liveId)?.nickname
        == (keptHasItsOwn ? "Bo" : "Boki"))
    #expect(
      try await db.conversations.contactPictureJpeg(conversationId: Self.siblingId) == nil)
  }

  @Test("should not fold a row into a conversation with another peer")
  func notFoldIntoAnotherPeersConversation() async throws {
    // Given
    try await db.insert(
      directRow(Self.siblingId, .pending, self: Self.selfDid, peer: Self.peerDid),
      directRow(
        Self.liveId, .active, self: Self.otherSelfDid, peer: "did:peer:2.Ez6LSsomeoneElse"))
    try await db.store(message("caught-1", in: Self.siblingId, from: Self.peerDid))

    // When
    let removed = try await repository.removePendingDirectConversation(
      Self.siblingId, moveMessagesTo: Self.liveId)

    // Then the peer's messages never end up in somebody else's chat
    #expect(!removed)
    #expect(try await db.messages.getMessageById("caught-1")?.conversationId == Self.siblingId)
    #expect(try await db.conversations.getConversationById(Self.siblingId) != nil)
  }

  @Test("should not fold a row whose target is gone")
  func notFoldWhenTheTargetIsGone() async throws {
    // Given
    try await db.insert(directRow(Self.siblingId, .pending, self: Self.selfDid, peer: Self.peerDid))
    try await db.store(message("caught-1", in: Self.siblingId, from: Self.peerDid))

    // When
    let removed = try await repository.removePendingDirectConversation(
      Self.siblingId, moveMessagesTo: Self.liveId)

    // Then the move would break the foreign key, so the row stays
    #expect(!removed)
    #expect(try await db.messages.getMessageById("caught-1")?.conversationId == Self.siblingId)
    #expect(try await db.conversations.getConversationById(Self.siblingId) != nil)
  }

  @Test("should report nothing removed for a row that is already gone")
  func nothingRemovedForARowAlreadyGone() async throws {
    // Given
    try await db.logWrites()

    // When
    let removed = try await repository.removePendingDirectConversation(
      Self.siblingId, moveMessagesTo: Self.liveId)

    // Then
    #expect(!removed)
    #expect(try await db.writes().isEmpty)
  }

  @Test("should leave the row in place when moving its messages fails")
  func leaveTheRowWhenTheMoveFails() async throws {
    // Given
    try await db.insert(
      directRow(Self.siblingId, .pending, self: Self.selfDid, peer: Self.peerDid),
      directRow(Self.liveId, .active, self: Self.otherSelfDid, peer: Self.peerDid))
    try await db.store(message("caught-1", in: Self.siblingId, from: Self.peerDid))
    try await db.failWrites(
      "move", on: "messages", event: "UPDATE OF conversation_id", message: "database is locked")

    // When / Then the throw is what rolls the transaction back, so it must escape
    await #expect(throws: DatabaseError.self) {
      try await repository.removePendingDirectConversation(
        Self.siblingId, moveMessagesTo: Self.liveId)
    }
    #expect(try await db.conversations.getConversationById(Self.siblingId) != nil)
    #expect(harness.transaction.depth == 0, "Transaction should be closed afterwards")
  }

  @Test("should refuse to fold a row into itself without opening a transaction")
  func refuseToFoldARowIntoItself() async throws {
    // Given a PENDING row that exists, so only the guard stands between this call and a fold that
    // moves the row's messages onto itself and then deletes the row with them
    try await db.insert(
      directRow(Self.siblingId, .pending, self: Self.selfDid, peer: Self.peerDid, unreadCount: 1))
    try await db.store(message("caught-1", in: Self.siblingId, from: Self.peerDid))
    try await db.logWrites()

    // When
    let removed = try await repository.removePendingDirectConversation(
      Self.siblingId, moveMessagesTo: Self.siblingId)

    // Then nothing is written, and no transaction is opened
    #expect(!removed)
    #expect(harness.transaction.opened == 0)
    #expect(try await db.writes().isEmpty)
    #expect(try await db.messages.getMessageById("caught-1") != nil)
  }

  // MARK: - Fixtures

  /// How many rows the group tables hold for `conversationId`.
  private struct GroupTables: Equatable {
    var members: Int
    var invites: Int
    var incoming: Int
    var roster: Int
  }

  private func groupTables() async throws -> GroupTables {
    GroupTables(
      members: try await db.groupMembers.getAllRowsForGroup(groupId: Self.conversationId).count,
      invites: try await db.groupInvites.getAllInvitesForGroup(groupId: Self.conversationId).count,
      incoming: try await db.groupInvites.getIncomingInviteById("incoming-1") == nil ? 0 : 1,
      roster: try await db.groupRosterOutbox.getQueuedRecipients(groupId: Self.conversationId)
        .count)
  }

  /// Two members, an outgoing and an incoming invite and two queued rosters under
  /// `conversationId`.
  private func givenGroupTables() async throws {
    try await givenMembers(Self.memberDid)
    try await db.groupInvites.insertGroupInvite(
      GroupInviteRecord(
        id: "invite-1", groupId: Self.conversationId, inviteePairwiseDid: Self.peerDid,
        inviterGroupDid: Self.ourGroupDid, nonce: "nonce-1", contactName: "Bojana", createdAt: 0,
        status: "PENDING"))
    try await db.groupInvites.insertIncomingInvite(
      IncomingGroupInviteRecord(
        id: "incoming-1", groupId: Self.conversationId, inviterGroupDid: Self.memberDid,
        inviterPairwiseDid: Self.peerDid, inviterName: "Bojana", nonce: "nonce-2", receivedAt: 0,
        status: "PENDING"))
    try await db.groupRosterOutbox.enqueue([
      GroupRosterOutboxRecord(
        groupId: Self.conversationId, recipientDid: Self.memberDid, queuedAt: 0),
      GroupRosterOutboxRecord(
        groupId: Self.conversationId, recipientDid: Self.otherMemberDid, queuedAt: 0),
    ])
  }

  /// Our own member row and one for each of `memberDids` in the group `conversationId`.
  private func givenMembers(_ memberDids: String...) async throws {
    _ = try await db.groupMembers.insertMember(
      GroupMemberRecord(
        groupId: Self.conversationId, groupDid: Self.ourGroupDid, displayName: "Sara",
        isSelf: true, addedAt: 0))
    for memberDid in memberDids {
      _ = try await db.groupMembers.insertMember(
        GroupMemberRecord(
          groupId: Self.conversationId, groupDid: memberDid, displayName: "Member", addedAt: 0))
    }
  }

  private func directRow(
    _ id: String, _ status: ConversationStatus, self selfDid: String, peer: String,
    peerName: String = "Bojana", unreadCount: Int = 0, timestamp: Int64 = 0
  ) -> ConversationRecord {
    conversationRecord(
      id: id, status: status, name: nil,
      participants: [
        participant(peer, peerName, isCurrentUser: false),
        participant(selfDid, "Sara", isCurrentUser: true),
      ], unreadCount: unreadCount, timestamp: timestamp)
  }

  private func conversationEntity(_ type: ConversationType) -> ConversationRecord {
    conversationRecord(
      id: Self.conversationId, type: type, name: "Test", participants: [], timestamp: 1_000)
  }
}
