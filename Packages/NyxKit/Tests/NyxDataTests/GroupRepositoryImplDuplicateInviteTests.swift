import Foundation
import NyxDomain
import NyxFoundation
import NyxPersistence
import NyxProtocol
import NyxTestSupport
import Testing
import os

@testable import NyxData

/// The invitee's side of a second invite to a group it is already in (`docs/protocols/groups.md`,
/// "Creating and joining"), replayed through the real inbound group handler against a real
/// database. Ported from nyx-android's `GroupRepositoryImplDuplicateInviteTest`.
///
/// Bob and Carol both invite David. David joined through Bob, so when Carol's invite arrives he
/// already holds his own member row for the group. Instead of a modal, his device answers Carol
/// with `group-invite-accept` from the group DID it already has there, carrying Carol's nonce:
/// exactly the frame a normal accept sends, from the DID a normal accept would have minted. No new
/// group DID, no second write of the conversation (an insert is a REPLACE, and messages cascade on
/// delete), no change to the members.
///
/// The answer is queued with the invite and goes out right after the commit, through the invite
/// answer outbox the reconnect sweep replays, until it is sent or no longer owed. It goes only to
/// a group DID the group lists as a current member other than us, and only for an invite addressed
/// to us: its `invitee` has to be our DID in the chat it came over.
@Suite(.timeLimit(.minutes(1)))
struct GroupRepositoryImplDuplicateInviteTests {
  static let g1 = "group-uuid-1"
  static let g2 = "group-uuid-2"

  // Our DID in each pairwise chat, and the peer's
  static let ourDidWithBob = "did:key:zOurDidWithBob00000000"
  static let ourDidWithCarol = "did:key:zOurDidWithCarol000000"
  static let ourDidWithMallory = "did:key:zOurDidWithMallory0000"
  static let bobPairwiseDid = "did:key:zBobPairwise000000000"
  static let carolPairwiseDid = "did:key:zCarolPairwise00000000"
  static let malloryPairwiseDid = "did:key:zMalloryPairwise000000"
  static let danPairwiseDid = "did:key:zDanPairwise000000000"

  // Mallory's DID in her own chat with Carol: the invitee of Carol's invite to her
  static let malloryDidAtCarol = "did:key:zMalloryAtCarol0000000"
  static let ourG1Did = "did:key:zOurGroupDidG10000000"
  static let ourG2Did = "did:key:zOurGroupDidG20000000"
  static let bobG1Did = "did:key:zBobGroupDidG10000000"
  static let bobG2Did = "did:key:zBobGroupDidG20000000"
  static let carolG1Did = "did:key:zCarolGroupDidG1000000"
  static let strangerG1Did = "did:key:zStrangerGroupDidG100"
  static let carolNonce = "nonce-carol-1"
  static let carolToMalloryNonce = "nonce-carol-to-mallory"

  let harness: GroupHarness

  /// Set once anything is packed while a transaction is open.
  let packedInsideTransaction = OSAllocatedUnfairLock(initialState: false)

  init() async throws {
    harness = try GroupHarness()
    // Each group we join mints the next of our group DIDs
    harness.navia.mint(Self.ourG1Did, Self.ourG2Did)
    let transactions = harness.transactions
    let packedInsideTransaction = packedInsideTransaction
    harness.naviaRepository.stub {
      $0.packRouted = { _, _, _ in
        if transactions.isOpen { packedInsideTransaction.withLock { $0 = true } }
        return .success(RoutedFrame(frame: "packed", ackId: "ack-of:packed"))
      }
    }
    // The answer to an invite to a group we are in goes through the outbox, packed by NaviaManager
    harness.navia.answerPacks { _ in
      if transactions.isOpen { packedInsideTransaction.withLock { $0 = true } }
      return "packed-answer"
    }

    // Bob, Carol and Mallory are contacts: the pairwise chats their invites travel over
    try await harness.conversations.insertConversation(
      directConversation(
        "direct-bob", ourDid: Self.ourDidWithBob, peerDid: Self.bobPairwiseDid, peerName: "Bob"))
    try await harness.conversations.insertConversation(
      directConversation(
        "direct-carol", ourDid: Self.ourDidWithCarol, peerDid: Self.carolPairwiseDid,
        peerName: "Carol"))
    try await harness.conversations.insertConversation(
      directConversation(
        "direct-mallory", ourDid: Self.ourDidWithMallory, peerDid: Self.malloryPairwiseDid,
        peerName: "Mallory"))
  }

  // MARK: - The answer

  @Test(
    "should answer an invite to a group we are in with one accept from our group DID carrying the invite's nonce"
  )
  func answersWithOneAccept() async throws {
    // Given we joined G1 through Bob, his roster told us about Carol, and the group has history
    try await joinG1ThroughBob()
    try await rosterFromBob(("Carol", Self.carolG1Did))
    try await harness.messages.insertMessage(groupMessage("message-1"))
    let conversationBefore = try await harness.conversations.getConversationById(Self.g1)
    let membersBefore = try await harness.members.getMembersForGroupSnapshot(groupId: Self.g1)
    harness.clearCalls()

    // When Carol invites us to G1 too
    #expect(
      try await harness.handle(
        inviteFrame(
          Self.g1, from: Self.carolPairwiseDid, inviterGroupDid: Self.carolG1Did,
          nonce: Self.carolNonce)))

    // Then exactly one frame goes back, packed from our existing group DID to Carol's, and the
    // queue it went through is empty again
    let packs = harness.navia.packs
    try #require(packs.count == 1)
    #expect(packs[0].from == Self.ourG1Did)
    #expect(packs[0].to == Self.carolG1Did)
    #expect(harness.repositoryPacks.isEmpty)
    #expect(harness.sentMessages == ["packed-answer"])
    #expect(
      !packedInsideTransaction.withLock { $0 },
      "The answer was packed inside the transaction that stored the invite")
    #expect(try await harness.repository.getGroupsWithPendingInviteAnswer().isEmpty)

    // And it is the accept a normal accept sends, carrying Carol's nonce, our name in the group
    // and our DID in our chat with Carol, the one her invite was addressed to
    let accept = try packedJSON(packs[0].message)
    #expect(accept.optString("type") == DIDCommType.groupInviteAccept.rawValue)
    #expect(accept.optString("from") == Self.ourG1Did)
    #expect(texts(accept.optJSONArray("to")) == [Self.carolG1Did])
    #expect(!AndroidText.isBlank(accept.optString("id")))
    let body = try #require(accept.optJSONObject("body"))
    #expect(Set(body.keys) == ["group_id", "nonce", "name", "invitee"])
    #expect(body.optString("group_id") == Self.g1)
    #expect(body.optString("nonce") == Self.carolNonce)
    #expect(body.optString("name") == "David")
    #expect(body.optString("invitee") == Self.ourDidWithCarol)

    // And no group DID is minted or advertised for it
    #expect(harness.navia.generated.isEmpty)
    #expect(harness.advertises.isEmpty)

    // And the invite never reaches the modal: it is stored as accepted, and Carol, a current
    // member, counts as in the group for the picker
    #expect(try await harness.invites.getPendingIncomingInvitesSnapshot().isEmpty)
    #expect(
      try await harness.invites.findIncomingInvite(nonce: Self.carolNonce, groupId: Self.g1)?.status
        == "ACCEPTED")
    #expect(
      try await harness.repository.getInviteStanding(groupId: Self.g1).memberPairwiseDids
        == [Self.bobPairwiseDid, Self.carolPairwiseDid])

    // And the group is not written again: the same conversation row, the same members, and the
    // history is still there
    #expect(try await harness.conversations.getConversationById(Self.g1) == conversationBefore)
    #expect(
      try await harness.members.getMembersForGroupSnapshot(groupId: Self.g1) == membersBefore)
    #expect(try await harness.messages.getMessageById("message-1") != nil)
  }

  @Test("should keep the answer queued while offline and send it on the reconnect sweep")
  func keepsTheAnswerQueuedWhileOffline() async throws {
    // Given we are in G1 with Carol, and the socket has just gone down
    try await joinG1ThroughBob()
    try await rosterFromBob(("Carol", Self.carolG1Did))
    harness.clearCalls()
    harness.webSocket.connected = false

    // When Carol's invite is handled
    #expect(
      try await harness.handle(
        inviteFrame(
          Self.g1, from: Self.carolPairwiseDid, inviterGroupDid: Self.carolG1Did,
          nonce: Self.carolNonce)))

    // Then nothing reaches the socket, nothing is minted, and the answer waits in the outbox
    #expect(harness.sentMessages.isEmpty)
    #expect(harness.navia.generated.isEmpty)
    #expect(try await harness.repository.getGroupsWithPendingInviteAnswer() == [Self.g1])

    // And the invite stays accepted locally, out of the modal
    #expect(
      try await harness.invites.findIncomingInvite(nonce: Self.carolNonce, groupId: Self.g1)?.status
        == "ACCEPTED")
    #expect(try await harness.invites.getPendingIncomingInvitesSnapshot().isEmpty)
    #expect(
      try await harness.memberDids(Self.g1) == [Self.ourG1Did, Self.bobG1Did, Self.carolG1Did])

    // And the wait is logged as fixed text, with no DID or nonce in it
    let warnings = harness.warnings
    #expect(
      warnings.contains { $0.hasPrefix("Could not answer an invite to a group we are already in") },
      "Expected the unanswered invite in \(warnings)")
    #expect(
      !warnings.contains { $0.contains("did:") || $0.contains(Self.carolNonce) },
      "Expected no identifier in \(warnings)")

    // When the socket is back and the reconnect sweep runs
    harness.webSocket.connected = true
    try await harness.sweep()

    // Then the one answer goes out, carrying Carol's nonce, and the queue is empty
    let answers = harness.navia.packs.filter {
      $0.from == Self.ourG1Did && $0.to == Self.carolG1Did
    }
    try #require(answers.count == 1)
    let accept = try packedJSON(answers[0].message)
    #expect(accept.optString("type") == DIDCommType.groupInviteAccept.rawValue)
    #expect(accept.optJSONObject("body")?.optString("nonce") == Self.carolNonce)
    #expect(accept.optJSONObject("body")?.optString("invitee") == Self.ourDidWithCarol)
    #expect(harness.sentMessages.filter { $0 == "packed-answer" }.count == 1)
    #expect(try await harness.repository.getGroupsWithPendingInviteAnswer().isEmpty)

    // And a second sweep sends nothing more
    try await harness.sweep()
    #expect(harness.sentMessages.filter { $0 == "packed-answer" }.count == 1)
  }

  @Test("should keep an answer queued that could not be packed, and send it on a retry")
  func keepsAnUnpackedAnswerQueued() async throws {
    // Given we are in G1 with Carol, and packing fails once
    try await joinG1ThroughBob()
    try await rosterFromBob(("Carol", Self.carolG1Did))
    harness.clearCalls()
    let failures = OSAllocatedUnfairLock(initialState: 1)
    harness.navia.answerPacks { _ in
      if failures.withLock({ remaining in
        defer { remaining -= 1 }
        return remaining > 0
      }) {
        throw TestFailure("navia")
      }
      return "packed-answer"
    }

    // When Carol's invite is handled
    #expect(
      try await harness.handle(
        inviteFrame(
          Self.g1, from: Self.carolPairwiseDid, inviterGroupDid: Self.carolG1Did,
          nonce: Self.carolNonce)))

    // Then nothing went out, and the answer is still owed
    #expect(harness.sentMessages.isEmpty)
    #expect(try await harness.repository.getGroupsWithPendingInviteAnswer() == [Self.g1])

    // When the queue is replayed
    let replay = try groupSuccess(
      await harness.repository.resendPendingInviteAnswer(groupId: Self.g1))

    // Then it goes out once
    #expect(replay.isComplete)
    #expect(harness.sentMessages == ["packed-answer"])
    #expect(try await harness.repository.getGroupsWithPendingInviteAnswer().isEmpty)
  }

  @Test("should drop the queued answer once we leave the group")
  func dropsTheAnswerOnceWeLeave() async throws {
    // Given Carol's invite was answered while offline, so the answer is queued
    try await joinG1ThroughBob()
    try await rosterFromBob(("Carol", Self.carolG1Did))
    harness.webSocket.connected = false
    #expect(
      try await harness.handle(
        inviteFrame(
          Self.g1, from: Self.carolPairwiseDid, inviterGroupDid: Self.carolG1Did,
          nonce: Self.carolNonce)))
    #expect(try await harness.repository.getGroupsWithPendingInviteAnswer() == [Self.g1])

    // When we leave G1, and the socket comes back
    _ = try groupSuccess(await harness.repository.leaveGroup(groupId: Self.g1))
    harness.clearCalls()
    harness.webSocket.connected = true
    try await harness.sweep()

    // Then the answer is gone, and no accept goes out: the group is not ACTIVE for us any more
    #expect(try await harness.repository.getGroupsWithPendingInviteAnswer().isEmpty)
    #expect(try packedAccepts().isEmpty)
  }

  @Test("should drop the queued answer of a group that is no longer active for us")
  func dropsTheAnswerOfAGroupNoLongerActive() async throws {
    // Given an answer is queued, and the group's conversation is no longer ACTIVE
    try await joinG1ThroughBob()
    try await rosterFromBob(("Carol", Self.carolG1Did))
    harness.webSocket.connected = false
    #expect(
      try await harness.handle(
        inviteFrame(
          Self.g1, from: Self.carolPairwiseDid, inviterGroupDid: Self.carolG1Did,
          nonce: Self.carolNonce)))
    var group = try #require(try await harness.conversations.getConversationById(Self.g1))
    group.status = "CLOSED"
    try await harness.conversations.insertConversation(group)
    harness.clearCalls()

    // When the queue is replayed online
    harness.webSocket.connected = true
    let replay = try groupSuccess(
      await harness.repository.resendPendingInviteAnswer(groupId: Self.g1))

    // Then nothing goes out, and nothing is owed any more
    #expect(replay.sent == 0)
    #expect(replay.queued == 0)
    #expect(harness.navia.packs.isEmpty)
    #expect(try await harness.repository.getGroupsWithPendingInviteAnswer().isEmpty)
  }

  @Test("should drop a queued answer to an inviter who has left the group since")
  func dropsTheAnswerToAnInviterWhoLeft() async throws {
    // Given Carol's invite was answered while offline, and Carol has left since
    try await joinG1ThroughBob()
    try await rosterFromBob(("Carol", Self.carolG1Did))
    harness.webSocket.connected = false
    #expect(
      try await harness.handle(
        inviteFrame(
          Self.g1, from: Self.carolPairwiseDid, inviterGroupDid: Self.carolG1Did,
          nonce: Self.carolNonce)))
    #expect(try await harness.handle(leaveFrame(Self.g1, from: Self.carolG1Did)))
    harness.clearCalls()

    // When the socket comes back
    harness.webSocket.connected = true
    try await harness.sweep()

    // Then our group DID does not go to a DID that is no longer a member
    #expect(!harness.navia.packs.contains { $0.from == Self.ourG1Did && $0.to == Self.carolG1Did })
    #expect(try await harness.repository.getGroupsWithPendingInviteAnswer().isEmpty)
  }

  @Test("should answer the same invite once when its frame is handled twice")
  func answersOnceWhenHandledTwice() async throws {
    // Given we are in G1 with Carol
    try await joinG1ThroughBob()
    try await rosterFromBob(("Carol", Self.carolG1Did))
    harness.clearCalls()

    // When the same invite frame is handled twice, as a mediator redelivers it after a missed
    // ACK or Carol's client sends it again
    let frame = inviteFrame(
      Self.g1, from: Self.carolPairwiseDid, inviterGroupDid: Self.carolG1Did,
      nonce: Self.carolNonce)
    #expect(try await harness.handle(frame))
    #expect(try await harness.handle(frame))

    // Then one accept goes back, and one row holds the invite
    #expect(harness.navia.packs.count == 1)
    #expect(harness.sentMessages.filter { $0 == "packed-answer" }.count == 1)
    #expect(
      try await harness.invites.getAcceptedIncomingInvites(groupId: Self.g1)
        .filter { $0.inviterPairwiseDid == Self.carolPairwiseDid }.count == 1)
  }

  @Test(
    "should answer once when the same invite is stored between the first check and the transaction")
  func answersOnceWhenStoredBeforeTheTransaction() async throws {
    // Given we are in G1 with Carol, and a second delivery of Carol's invite is stored, and
    // answered, after this one found no such invite and before its transaction opens
    try await joinG1ThroughBob()
    try await rosterFromBob(("Carol", Self.carolG1Did))
    harness.clearCalls()
    let frame = inviteFrame(
      Self.g1, from: Self.carolPairwiseDid, inviterGroupDid: Self.carolG1Did,
      nonce: Self.carolNonce)
    let harness = harness
    harness.transactions.beforeNext {
      let handled = try await harness.handle(frame)
      #expect(handled)
    }

    // When
    #expect(try await harness.handle(frame))

    // Then the transaction finds the invite the other delivery stored, and answers nothing more
    #expect(harness.navia.packs.count == 1)
    #expect(harness.sentMessages.filter { $0 == "packed-answer" }.count == 1)
    #expect(
      try await harness.invites.getAcceptedIncomingInvites(groupId: Self.g1)
        .filter { $0.inviterPairwiseDid == Self.carolPairwiseDid }.count == 1)
  }

  // MARK: - Who gets an answer

  @Test("should not answer an invite a contact relays to us that a member addressed to her")
  func answersNoRelayedInvite() async throws {
    // Given we are in G1 with Carol, and Mallory, a contact of ours outside the group, holds the
    // invite Carol sent her
    try await joinG1ThroughBob()
    try await rosterFromBob(("Carol", Self.carolG1Did))
    harness.clearCalls()

    // When Mallory sends us that invite unchanged over her chat with us: Carol's group DID, the
    // nonce Carol gave her, and her own DID in her chat with Carol as the invitee
    let relayed = inviteFrame(
      Self.g1, from: Self.malloryPairwiseDid, inviterGroupDid: Self.carolG1Did,
      nonce: Self.carolToMalloryNonce, invitee: Self.malloryDidAtCarol)
    #expect(try await harness.handle(relayed))

    // Then nothing is packed, queued or sent: Carol never hears an accept for her invite to Mallory
    #expect(harness.navia.packs.isEmpty)
    #expect(try await harness.repository.getGroupsWithPendingInviteAnswer().isEmpty)
    #expect(harness.sentMessages.isEmpty)
    #expect(harness.navia.generated.isEmpty)

    // And the invite is still stored as accepted, as E5a stores it, out of the modal
    #expect(
      try await harness.invites.findIncomingInvite(
        nonce: Self.carolToMalloryNonce, groupId: Self.g1)?.status == "ACCEPTED")
    #expect(try await harness.invites.getPendingIncomingInvitesSnapshot().isEmpty)
  }

  @Test(
    "should not answer an invite to a group we are in that names another of our DIDs or nobody as its invitee"
  )
  func answersNoInviteNamingAnotherInvitee() async throws {
    // Given we are in G1 with Carol
    try await joinG1ThroughBob()
    try await rosterFromBob(("Carol", Self.carolG1Did))
    harness.clearCalls()

    // When Carol's invite names our DID in another chat, and an invite from an older client names
    // no invitee at all
    #expect(
      try await harness.handle(
        inviteFrame(
          Self.g1, from: Self.carolPairwiseDid, inviterGroupDid: Self.carolG1Did,
          nonce: "nonce-other-chat", invitee: Self.ourDidWithBob)))
    #expect(
      try await harness.handle(
        inviteFrame(
          Self.g1, from: Self.carolPairwiseDid, inviterGroupDid: Self.carolG1Did,
          nonce: "nonce-no-invitee", invitee: .some(nil))))

    // Then nothing is packed, queued or sent
    #expect(harness.navia.packs.isEmpty)
    #expect(try await harness.repository.getGroupsWithPendingInviteAnswer().isEmpty)
    #expect(harness.sentMessages.isEmpty)

    // And both are stored as accepted, out of the modal
    for nonce in ["nonce-other-chat", "nonce-no-invitee"] {
      #expect(
        try await harness.invites.findIncomingInvite(nonce: nonce, groupId: Self.g1)?.status
          == "ACCEPTED", "invite \(nonce)")
    }
    #expect(try await harness.invites.getPendingIncomingInvitesSnapshot().isEmpty)
  }

  @Test(
    "should answer only an inviter whose group DID is a current member of the group other than us")
  func answersOnlyACurrentMember() async throws {
    // Given we are in G1 with Bob and Carol, and Carol has since left
    try await joinG1ThroughBob()
    try await rosterFromBob(("Carol", Self.carolG1Did))
    #expect(try await harness.handle(leaveFrame(Self.g1, from: Self.carolG1Did)))
    harness.clearCalls()

    // When Carol invites us to G1 under a DID the group does not list, under our own group DID,
    // and under the DID she left with
    #expect(
      try await harness.handle(
        inviteFrame(
          Self.g1, from: Self.carolPairwiseDid, inviterGroupDid: Self.strangerG1Did,
          nonce: "nonce-unknown")))
    #expect(
      try await harness.handle(
        inviteFrame(
          Self.g1, from: Self.carolPairwiseDid, inviterGroupDid: Self.ourG1Did,
          nonce: "nonce-ours")))
    #expect(
      try await harness.handle(
        inviteFrame(
          Self.g1, from: Self.carolPairwiseDid, inviterGroupDid: Self.carolG1Did,
          nonce: "nonce-left")))

    // Then nothing is packed, queued or sent: our group DID never goes to a DID outside the group
    #expect(harness.navia.packs.isEmpty)
    #expect(try await harness.repository.getGroupsWithPendingInviteAnswer().isEmpty)
    #expect(harness.sentMessages.isEmpty)
    #expect(harness.navia.generated.isEmpty)

    // And each invite is still stored as accepted, as E5a stores it, out of the modal
    for nonce in ["nonce-unknown", "nonce-ours", "nonce-left"] {
      #expect(
        try await harness.invites.findIncomingInvite(nonce: nonce, groupId: Self.g1)?.status
          == "ACCEPTED", "invite \(nonce)")
    }
    #expect(try await harness.invites.getPendingIncomingInvitesSnapshot().isEmpty)
  }

  @Test("should still bring an invite to a group we are not in to the modal and answer nothing")
  func bringsAnInviteToAnotherGroupToTheModal() async throws {
    // Given we are in G1 only
    try await joinG1ThroughBob()
    harness.clearCalls()

    // When Bob invites us to G2
    #expect(
      try await harness.handle(
        inviteFrame(
          Self.g2, from: Self.bobPairwiseDid, inviterGroupDid: Self.bobG2Did, nonce: "nonce-g2")))

    // Then it waits for the user in the modal, and nothing is minted, packed or sent
    #expect(
      try await harness.invites.getPendingIncomingInvitesSnapshot().map(\.nonce) == ["nonce-g2"])
    #expect(harness.navia.generated.isEmpty)
    #expect(harness.navia.packs.isEmpty)
    #expect(harness.repositoryPacks.isEmpty)
    #expect(harness.sentMessages.isEmpty)
  }

  @Test(
    "should drop an invite to a group we are in from a stranger before it is stored or answered")
  func dropsAForgedInvite() async throws {
    // Given we are in G1 with Bob and Carol
    try await joinG1ThroughBob()
    try await rosterFromBob(("Carol", Self.carolG1Did))
    harness.clearCalls()

    // When an invite naming Carol's DIDs arrives from a stranger we have no chat with
    #expect(
      try await harness.handle(
        inviteFrame(
          Self.g1, from: Self.danPairwiseDid, inviterGroupDid: Self.carolG1Did,
          nonce: "nonce-stranger")))

    // Then it is not stored, and nothing is packed or sent
    #expect(
      try await harness.invites.findIncomingInvite(nonce: "nonce-stranger", groupId: Self.g1)
        == nil)
    #expect(harness.navia.packs.isEmpty)
    #expect(harness.sentMessages.isEmpty)
    #expect(harness.navia.generated.isEmpty)
    #expect(
      try await harness.repository.getInviteStanding(groupId: Self.g1).memberPairwiseDids
        == [Self.bobPairwiseDid])
  }

  // MARK: - The modal accept

  @Test("should name our DID in the inviter's chat in the accept the modal sends")
  func modalAcceptNamesOurDid() async throws {
    // Given Bob's invite to G1 waits in the modal
    #expect(
      try await harness.handle(
        inviteFrame(
          Self.g1, from: Self.bobPairwiseDid, inviterGroupDid: Self.bobG1Did,
          nonce: "nonce-bob-1")))
    let stored = try #require(
      try await harness.invites.findIncomingInvite(nonce: "nonce-bob-1", groupId: Self.g1))

    // When the user accepts it
    let joined = await harness.repository.acceptIncomingInvite(
      inviteId: stored.id, ourDisplayName: "David")
    #expect(joined.value == Self.g1)

    // Then the accept goes from our new group DID to Bob's and names our DID in our chat with
    // Bob, so Bob links us only if that is the DID he invited
    let accepts = harness.repositoryPacks.filter {
      $0.from == Self.ourG1Did && $0.to == Self.bobG1Did
    }
    try #require(accepts.count == 1)
    let body = try #require(try packedJSON(accepts[0].message).optJSONObject("body"))
    #expect(body.optString("invitee") == Self.ourDidWithBob)
    #expect(body.optString("nonce") == "nonce-bob-1")
  }

  // MARK: - Helpers

  /// Bob's invite to G1 arrives and the user accepts it in the modal, as "David".
  private func joinG1ThroughBob() async throws {
    #expect(
      try await harness.handle(
        inviteFrame(
          Self.g1, from: Self.bobPairwiseDid, inviterGroupDid: Self.bobG1Did,
          nonce: "nonce-bob-1")))
    let stored = try #require(
      try await harness.invites.findIncomingInvite(nonce: "nonce-bob-1", groupId: Self.g1),
      "Bob's invite to G1 is stored")
    #expect(stored.status == "PENDING")
    let joined = await harness.repository.acceptIncomingInvite(
      inviteId: stored.id, ourDisplayName: "David")
    #expect(joined.value == Self.g1)
  }

  /// Bob's roster for G1: him, us, and `others`.
  private func rosterFromBob(_ others: (name: String, did: String)...) async throws {
    let members = [("Bob", Self.bobG1Did), ("David", Self.ourG1Did)] + others
    #expect(try await harness.handle(rosterFrame(Self.g1, from: Self.bobG1Did, members: members)))
    for (_, did) in others {
      #expect(
        try await harness.members.getMember(groupId: Self.g1, groupDid: did) != nil,
        "roster member is listed")
    }
  }

  /// An invite frame from `from`. `invitee` defaults to our DID in our chat with `from`, as an
  /// invite meant for us names it; `.some(nil)` leaves it out, as an older client does.
  private func inviteFrame(
    _ groupId: String,
    from: String,
    inviterGroupDid: String,
    nonce: String,
    invitee: String?? = nil
  ) -> String {
    var body = jsonObject([
      "group_id": groupId, "did": inviterGroupDid, "nonce": nonce, "group_name": "Projekat",
      "inviter_name": "Inviter",
    ])
    if let invitee = invitee ?? ourDidWith(from) { body.put("invitee", invitee) }
    return groupFrame(
      .groupInvite, id: "invite-\(nonce)", from: from, to: [ourDidWith(from)], body: body)
  }

  /// Our DID in our pairwise chat with `peerDid`; a stranger's frame is addressed as Carol's would
  /// be.
  private func ourDidWith(_ peerDid: String) -> String {
    switch peerDid {
    case Self.bobPairwiseDid: Self.ourDidWithBob
    case Self.malloryPairwiseDid: Self.ourDidWithMallory
    default: Self.ourDidWithCarol
    }
  }

  private func rosterFrame(_ groupId: String, from: String, members: [(name: String, did: String)])
    -> String
  {
    var body = jsonObject(["group_id": groupId])
    body.put("members", rosterMembers(members))
    return groupFrame(
      .groupMembers, id: "roster-\(groupId)-\(members.count)", from: from, to: [Self.ourG1Did],
      body: body)
  }

  private func leaveFrame(_ groupId: String, from: String) -> String {
    groupFrame(
      .groupLeave, id: "leave-\(from)", from: from, to: [Self.ourG1Did],
      body: jsonObject(["group_id": groupId]))
  }

  private func groupMessage(_ id: String) -> MessageRecord {
    MessageRecord(
      id: id, wireId: id, conversationId: Self.g1, senderId: Self.bobG1Did, content: "zdravo svima",
      timestamp: 2_000, status: "DELIVERED", type: "TEXT")
  }

  /// Every `group-invite-accept` NaviaManager packed since its calls were last cleared.
  private func packedAccepts() throws -> [String] {
    try harness.navia.packs.map(\.message).filter {
      try packedJSON($0).optString("type") == DIDCommType.groupInviteAccept.rawValue
    }
  }
}
