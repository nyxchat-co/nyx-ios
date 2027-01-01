import Foundation
import NyxDomain
import NyxFoundation
import NyxPersistence
import NyxProtocol
import Testing

@testable import NyxData
@testable import NyxPersistence

/// `applyPeerAvatar` and `applyGroupAvatar` of `MessageControlRepositoryImpl` over a real
/// database: a newer revision wins, a removal deletes the picture, and a group's picture is only
/// the creator's.
@Suite(.timeLimit(.minutes(1)))
struct MessageControlRepositoryImplAvatarTests {
  private static let peer = "did:peer:2.EzPeer"
  private static let creator = "did:peer:2.EzCreator"
  private static let jpeg = [UInt8]([0xFF, 0xD8, 0xFF, 0xE0, 9, 9, 9])

  private let harness: MessageHarness
  private let repository: MessageControlRepositoryImpl

  init() async throws {
    let harness = try MessageHarness()
    self.harness = harness
    repository = MessageControlRepositoryImpl(
      messageStore: harness.db.messages, conversationStore: harness.db.conversations,
      groupPendingFrameStore: GroupPendingFrameStore(database: harness.db.database),
      contactStore: harness.db.contacts, groupMemberStore: harness.db.groupMembers,
      transaction: GRDBTransactionRunner(database: harness.db.database), clock: harness.wallClock)
    try await harness.db.insert(
      conversationRecord(
        id: "c1",
        participants: [
          participant("did:peer:2.EzOurs", "Me", isCurrentUser: true, role: .owner),
          participant(Self.peer, "Ana", isCurrentUser: false),
        ], timestamp: 1_000))
    try await harness.db.insert(
      conversationRecord(
        id: "g1", type: .group, name: "Family",
        participants: [
          participant("did:peer:2.EzMe", "Me", isCurrentUser: true, role: .owner),
          participant(Self.creator, "Cora", isCurrentUser: false),
        ], timestamp: 1_000))
    try await harness.db.groupMembers.insertMember(
      GroupMemberRecord(
        groupId: "g1", groupDid: "did:peer:2.EzMe", displayName: "Me", isSelf: true, addedAt: 1,
        adminDid: Self.creator))
  }

  private func peerPicture() async throws -> Data? {
    try await harness.db.conversations.avatarJpeg(conversationId: "c1")
  }

  @Test("a peer's picture applies when newer, is dropped when stale, and is deleted by a removal")
  func peerRegister() async throws {
    let steps: [(rev: Int64, jpeg: [UInt8]?, applied: Bool, held: Bool)] = [
      (5, Self.jpeg, true, true),
      (5, nil, false, true),
      (4, nil, false, true),
      (6, nil, true, false),
    ]
    for step in steps {
      let applied = try await repository.applyPeerAvatar(
        conversationId: "c1", peerDid: Self.peer,
        avatar: ProfileAvatar(rev: step.rev, jpeg: step.jpeg))
      #expect(applied == step.applied, "rev \(step.rev)")
      #expect((try await peerPicture() != nil) == step.held, "rev \(step.rev)")
    }
    let chat = try #require(try await harness.db.conversations.getConversationById("c1"))
    #expect(chat.avatarRev == 6 && !chat.hasAvatar)
  }

  @Test("a revision past the ceiling applies nothing, and a stored one past it holds nothing back")
  func revisionCeiling() async throws {
    let ceiling = harness.wallClock.currentTimeMillis + Revisions.maxAhead
    func picture(_ rev: Int64) async throws -> Bool {
      try await repository.applyPeerAvatar(
        conversationId: "c1", peerDid: Self.peer,
        avatar: ProfileAvatar(rev: rev, jpeg: Self.jpeg))
    }
    #expect(try await !picture(ceiling + 1))
    #expect(
      try await !repository.applyPeerName(
        conversationId: "c1", peerDid: Self.peer, name: ProfileName(rev: ceiling + 1, value: "Bo"),
        receivedAt: 2))

    try await harness.db.conversations.setNameRev(conversationId: "c1", rev: ceiling + 2)
    try await harness.db.conversations.setAvatar(conversationId: "c1", jpeg: nil, rev: ceiling + 2)
    #expect(try await picture(5))
    #expect(
      try await repository.applyPeerName(
        conversationId: "c1", peerDid: Self.peer, name: ProfileName(rev: 5, value: "Bo"),
        receivedAt: 2))
  }

  @Test("a picture from someone who is no party of the chat is not applied")
  func foreignPeer() async throws {
    let applied = try await repository.applyPeerAvatar(
      conversationId: "c1", peerDid: "did:peer:2.EzStranger",
      avatar: ProfileAvatar(rev: 5, jpeg: Self.jpeg))
    #expect(!applied)
    #expect(try await peerPicture() == nil)
  }

  @Test("a group picture applies from the creator with a line, and from nobody else")
  func groupPicture() async throws {
    let avatar = ProfileAvatar(rev: 5, jpeg: Self.jpeg)
    let stranger = try await repository.applyGroupAvatar(
      groupId: "g1", byDid: "did:peer:2.EzMember", avatar: avatar, receivedAt: 2_000)
    #expect(!stranger)

    let applied = try await repository.applyGroupAvatar(
      groupId: "g1", byDid: Self.creator, avatar: avatar, receivedAt: 2_000)
    #expect(applied)
    #expect(try await harness.db.conversations.avatarJpeg(conversationId: "g1") == Data(Self.jpeg))
    let lines = try await harness.db.database.read { db in
      try String.fetchAll(db, sql: "SELECT content FROM messages WHERE type = 'SYSTEM'")
    }
    #expect(lines.count == 1 && lines[0].contains("gpic"))

    let stale = try await repository.applyGroupAvatar(
      groupId: "g1", byDid: Self.creator, avatar: ProfileAvatar(rev: 5, jpeg: nil),
      receivedAt: 3_000)
    #expect(!stale)
  }
}
