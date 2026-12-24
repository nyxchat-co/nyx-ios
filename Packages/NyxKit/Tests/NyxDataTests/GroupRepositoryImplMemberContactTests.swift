import NyxDomain
import NyxPersistence
import NyxTestSupport
import Testing

@testable import NyxData

/// A group member shows the picture and the nickname of the contact an invite tied its group DID
/// to; neither leaves the phone, nor the hidden chats.
@Suite(.timeLimit(.minutes(1)))
struct GroupRepositoryImplMemberContactTests {
  private static let groupId = "group-uuid-1"
  private static let chatId = "direct-ana"
  private static let us = "did:key:zOurGroupDid000000000"
  private static let ourPairwiseDid = "did:key:zOurPairwise000000000"
  private static let pairwiseDid = "did:key:zAnaPairwise0000000000"
  private static let linked = "did:key:zAnaGroupDid000000000"
  private static let unlinked = "did:key:zBobGroupDid000000000"

  private let harness: GroupHarness

  init() throws { harness = try GroupHarness() }

  @Test("a member an invite tied to a contact shows the contact, and an unlinked one does not")
  func linkedMember() async throws {
    try await givenContact()

    #expect(
      try await members() == [
        Self.linked: GroupMember(
          name: "Name", groupDid: Self.linked, picture: .avatar(of: Self.chatId, rev: 5),
          nickname: "Mum", avatarSeed: Self.chatId),
        Self.unlinked: GroupMember(name: "Name", groupDid: Self.unlinked),
      ])
    #expect(try await harness.repository.getMemberNicknames() == [Self.linked: "Mum"])
  }

  @Test("a new picture and hiding the chat reach an open member list")
  func liveList() async throws {
    try await givenContact()
    var updates = harness.repository.getGroupMembers(groupId: Self.groupId).makeAsyncIterator()
    #expect(try await updates.next()?.contains { $0.nickname == "Mum" } == true)

    try await harness.conversations.insertConversation(contactChat(rev: 6))
    var pictures: AttachmentImageRef?
    while pictures != .avatar(of: Self.chatId, rev: 6) {
      pictures = try await updates.next()?.first { $0.groupDid == Self.linked }?.picture
    }

    try await harness.conversations.setHidden(ids: [Self.chatId], hidden: true)
    #expect(
      try await updates.next()?.first { $0.groupDid == Self.linked }
        == GroupMember(name: "Name", groupDid: Self.linked))
  }

  @Test("the contact of a hidden chat is a member like any other we have no chat with")
  func hiddenChat() async throws {
    try await givenContact(hidden: true)
    try await givenInviteFromContact()

    #expect(try await members()[Self.linked] == GroupMember(name: "Name", groupDid: Self.linked))
    #expect(try await harness.repository.getMemberNicknames().isEmpty)
    #expect(try await pendingInvite().shownInviterName == "Ana")
  }

  @Test("people search folds a contact's rows into one, and not once the chat is hidden or deleted")
  func peopleSearch() async throws {
    let people = RecentContactsRepositoryImpl(
      conversationStore: harness.conversations,
      memberLooks: { [repository = harness.repository] in
        (try? await repository.getMemberLooks(groupId: $0)) ?? [:]
      })
    let other = "did:key:zAnaOtherGroup000000"
    func givenAnaInTwoGroups() async throws {
      try await givenContact()
      try await harness.invites.insertGroupInvite(
        GroupInviteRecord(
          id: "i2", groupId: "group-uuid-2", inviteePairwiseDid: Self.pairwiseDid,
          inviterGroupDid: Self.us, nonce: "n2", contactName: "Ana", createdAt: 0,
          status: "ACCEPTED", accepterGroupDid: other))
      try await harness.members.insertMember(
        GroupMemberRecord(
          groupId: "group-uuid-2", groupDid: other, displayName: "Name", isSelf: false, addedAt: 0))
      for (group, did) in [(Self.groupId, Self.linked), ("group-uuid-2", other)] {
        var chat = directConversation(
          group, ourDid: Self.us, peerDid: did, peerName: "Name")
        chat.type = "GROUP"
        try await harness.conversations.insertConversation(chat)
      }
    }
    try await givenAnaInTwoGroups()
    let shown = try await firstValue(of: people.searchPeople(query: "name", limit: 10))
    #expect(shown.map(\.displayName) == ["Mum"])
    #expect(shown.map(\.picture) == [.avatar(of: Self.chatId, rev: 5)])

    for delete in [false, true] {
      try await givenAnaInTwoGroups()
      if delete {
        try await harness.conversations.deleteConversationById(Self.chatId)
      } else {
        try await harness.conversations.setHidden(ids: [Self.chatId], hidden: true)
      }

      let found = try await firstValue(of: people.searchPeople(query: "name", limit: 10))
      #expect(Set(found.map(\.conversationId)) == [Self.linked, other])
      #expect(found.map(\.displayName) == ["Name", "Name"])
      #expect(found.map(\.picture) == [nil, nil])
      #expect(try await firstValue(of: people.searchPeople(query: "mum", limit: 10)).isEmpty)
      #expect(try await firstValue(of: people.getRecentContacts(limit: 10)).isEmpty)
      #expect(try await harness.repository.getMemberNicknames().isEmpty)
    }
  }

  @Test("an invite shows the inviter's nickname and keeps their own name for the group")
  func inviterNickname() async throws {
    try await givenContact()
    try await givenInviteFromContact()

    let invite = try await pendingInvite()
    #expect(invite.shownInviterName == "Mum")
    #expect(invite.inviterName == "Ana")
    #expect(
      try await harness.invites.getPendingIncomingInvitesSnapshot().map(\.inviterName) == ["Ana"])
  }

  @Test("the member list we send names a contact by their own name")
  func rosterOnTheWire() async throws {
    try await givenContact()
    try await harness.members.insertMember(
      GroupMemberRecord(
        groupId: Self.groupId, groupDid: Self.us, displayName: "Me", isSelf: true, addedAt: 0))
    try await harness.rosterOutbox.enqueue([
      GroupRosterOutboxRecord(groupId: Self.groupId, recipientDid: Self.unlinked, queuedAt: 0)
    ])

    _ = await harness.repository.broadcastMemberList(groupId: Self.groupId)

    let sent = try #require(harness.navia.packs.first?.message)
    #expect(sent.contains(Self.linked) && sent.contains("Name"))
    #expect(!sent.contains("Mum"))
  }

  private func members() async throws -> [String: GroupMember] {
    let list = try await firstValue(
      of: harness.repository.getGroupMembers(groupId: Self.groupId))
    return Dictionary(uniqueKeysWithValues: list.map { ($0.groupDid, $0) })
  }

  private func pendingInvite() async throws -> IncomingGroupInvite {
    try #require(try await firstValue(of: harness.repository.getPendingIncomingInvites()).first)
  }

  private func contactChat(rev: Int64, hidden: Bool = false) -> ConversationRecord {
    var chat = directConversation(
      Self.chatId, ourDid: Self.ourPairwiseDid, peerDid: Self.pairwiseDid, peerName: "Ana")
    chat.hasAvatar = true
    chat.avatarRev = rev
    chat.isHidden = hidden
    return chat
  }

  private func givenContact(hidden: Bool = false) async throws {
    try await harness.conversations.insertConversation(contactChat(rev: 5, hidden: hidden))
    try await harness.testDatabase.contacts.insertContact(
      ContactRecord(
        id: Self.chatId, displayName: "Ana", did: Self.pairwiseDid, nickname: "Mum"))
    try await harness.invites.insertGroupInvite(
      GroupInviteRecord(
        id: "i1", groupId: Self.groupId, inviteePairwiseDid: Self.pairwiseDid,
        inviterGroupDid: Self.us, nonce: "n1", contactName: "Ana", createdAt: 0,
        status: "ACCEPTED", accepterGroupDid: Self.linked))
    for did in [Self.linked, Self.unlinked] {
      try await harness.members.insertMember(
        GroupMemberRecord(
          groupId: Self.groupId, groupDid: did, displayName: "Name", isSelf: false, addedAt: 0))
    }
  }

  private func givenInviteFromContact() async throws {
    _ = try groupSuccess(
      await harness.repository.storeIncomingInvite(
        IncomingGroupInvite(
          groupId: "group-uuid-2", inviterGroupDid: "did:key:zAnaOtherGroup00000",
          inviterPairwiseDid: Self.pairwiseDid, inviterName: "Anna", nonce: "n2", receivedAt: 1,
          groupName: "Trip")))
  }
}
