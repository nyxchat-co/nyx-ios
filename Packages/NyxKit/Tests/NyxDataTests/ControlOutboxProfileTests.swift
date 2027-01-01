import Foundation
import GRDB
import NyxDomain
import NyxFoundation
import NyxPersistence
import NyxProtocol
import NyxTestSupport
import Testing

@testable import NyxData
@testable import NyxPersistence

/// The names `ControlOutboxRepositoryImpl` owes: nyx-android's `ControlOutboxProfileTest`. A
/// `PROFILE_NAME` row is a dirty flag read from the account when it goes out, a `GROUP_NAME` row
/// the same from the group, which only its creator sends.
@Suite(.timeLimit(.minutes(1)))
struct ControlOutboxProfileTests {
  private static let now: Int64 = 1_700_000_000_000
  private static let ceiling: Int64 = 9_007_199_254_740_991
  private static let ours = "did:peer:2.EzOurs"
  private static let groupMe = "did:peer:2.EzGroupMe"

  private let db: TestDatabase
  private let wire = ScriptedControlWire()
  private let clock = ManualClock(wallMillis: ControlOutboxProfileTests.now)
  private let repository: ControlOutboxRepositoryImpl

  init() async throws {
    db = try TestDatabase()
    repository = ControlOutboxRepositoryImpl(
      conversationStore: db.conversations, messageStore: db.messages,
      outboxStore: MessageControlOutboxStore(database: db.database),
      groupMemberStore: db.groupMembers, accountStore: db.account,
      chatDeletes: db.chatDeleteOutbox,
      transaction: GRDBTransactionRunner(database: db.database), wire: wire,
      removePacked: { _ in }, clock: clock, log: RecordingLogSink().log(.chat))
    try await db.account.setDisplayName("Old")
  }

  /// Flushes with every recipient that is owed something released, as the frame that follows a
  /// message to each would.
  private func flushReleased() async throws -> ControlFlushSummary {
    let owed = try await MessageControlOutboxStore(database: db.database).getAll()
    for recipient in Set(owed.map(\.recipientDid)) { repository.release(recipient) }
    return try await repository.flush()
  }

  // MARK: Fixtures

  private func direct(
    _ id: String, peer: String, type: ConversationType = .direct,
    status: ConversationStatus = .active, blocked: Bool = false
  ) async throws {
    try await db.insert(
      conversationRecord(
        id: id, type: type, status: status,
        participants: [
          participant(Self.ours, "Me", isCurrentUser: true, role: .owner),
          participant(peer, "Peer", isCurrentUser: false),
        ], timestamp: 1_000))
    if blocked { try await db.execute("UPDATE conversations SET blocked = 1 WHERE id = '\(id)'") }
  }

  /// An active group of ours with `others`; `creator` makes our own row the creator's.
  private func group(
    _ id: String, others: [String], creator: Bool, name: String? = "Family", nameRev: Int64 = 0
  ) async throws {
    try await db.insert(
      conversationRecord(
        id: id, type: .group, name: name,
        participants: [participant(Self.groupMe, "Old", isCurrentUser: true, role: .owner)]
          + others.map { participant($0, "Member", isCurrentUser: false) },
        timestamp: 1_000))
    try await db.groupMembers.insertMember(
      GroupMemberRecord(
        groupId: id, groupDid: Self.groupMe, displayName: "Old", isSelf: true, addedAt: 1,
        adminDid: creator ? Self.groupMe : "did:peer:2.EzCreator"))
    for did in others {
      try await db.groupMembers.insertMember(
        GroupMemberRecord(groupId: id, groupDid: did, displayName: "Member", addedAt: 1))
    }
    try await db.execute("UPDATE conversations SET name_rev = \(nameRev) WHERE id = '\(id)'")
  }

  private var owed: [String] {
    get async throws {
      try await MessageControlOutboxStore(database: db.database).getAll()
        .map { "\($0.kind)|\($0.conversationId)|\($0.recipientDid)" }.sorted()
    }
  }

  private func lines() async throws -> [String] {
    try await db.database.read { db in
      try String.fetchAll(db, sql: "SELECT content FROM messages WHERE type = 'SYSTEM'")
    }
  }

  private func body(_ frame: ScriptedControlWire.Sent) throws -> JSONObject {
    try #require(try JSONObject(parsing: frame.envelope).optJSONObject("body"))
  }

  // MARK: A new display name

  @Test("a new name is owed to every active unblocked peer and group member, and nobody else")
  func renameFansOut() async throws {
    try await direct("d1", peer: "did:peer:2.EzA")
    try await direct("blocked", peer: "did:peer:2.EzB", blocked: true)
    try await direct("whistle", peer: "did:peer:2.EzW", type: .whistle)
    try await direct("pending", peer: "did:peer:2.EzP", status: .pending)
    try await direct("note", peer: "did:peer:2.EzN", type: .noteToSelf)
    try await group("g1", others: ["did:peer:2.EzX", "did:peer:2.EzY"], creator: false)

    #expect(try await repository.setDisplayName("New"))

    #expect(
      try await owed == [
        "PROFILE_NAME|d1|did:peer:2.EzA", "PROFILE_NAME|g1|did:peer:2.EzX",
        "PROFILE_NAME|g1|did:peer:2.EzY",
      ])
    let account = try #require(try await db.account.get())
    #expect(account.displayName == "New" && account.nameRev == Self.now)
  }

  @Test("our own rows in every group carry the new name, so a roster does not revert it")
  func renameWritesOurRows() async throws {
    try await group("g1", others: ["did:peer:2.EzX"], creator: true)

    _ = try await repository.setDisplayName("New")

    let own = try #require(try await db.groupMembers.getSelfMember(groupId: "g1"))
    #expect(own.displayName == "New")
    let chat = try #require(try await db.conversations.getConversationById("g1"))
    let mirrored = ConversationMapper.toDomainModel(chat).participants.first(where: \.isCurrentUser)
    #expect(mirrored?.displayName == "New")
  }

  @Test("two renames while a peer is offline cost it one frame, with the last name")
  func twoRenamesOneFrame() async throws {
    try await direct("d1", peer: "did:peer:2.EzA")
    _ = try await repository.setDisplayName("First")
    clock.advance(by: .seconds(5))
    _ = try await repository.setDisplayName("Second")

    _ = try await flushReleased()

    #expect(wire.sent.count == 1)
    let frame = try #require(wire.sent.first)
    #expect(frame.to == "did:peer:2.EzA" && frame.from == Self.ours)
    let name = try #require(try body(frame).optJSONObject("name"))
    #expect(name.optString("value") == "Second")
    #expect(name.optLong("rev") == Self.now + 5_000)
  }

  @Test("the revision is the clock, above the stored one, and the same name is no change")
  func revisions() async throws {
    try await direct("d1", peer: "did:peer:2.EzA")
    try await db.account.setNameRev(Self.now + 10_000)

    #expect(try await repository.setDisplayName("New"))
    #expect(try await db.account.get()?.nameRev == Self.now + 10_001)

    #expect(try await repository.setDisplayName("New"))
    #expect(try await db.account.get()?.nameRev == Self.now + 10_001)

    // One stored past the ceiling is no clock's: the next change replaces it
    try await db.account.setNameRev(Self.ceiling)
    #expect(try await repository.setDisplayName("Newer"))
    #expect(try await db.account.get()?.nameRev == Self.now)
  }

  @Test("a name another device set renames us in our groups too, and owes no peer a frame")
  func takenName() async throws {
    try await direct("d1", peer: "did:peer:2.EzA")
    try await group("g1", others: ["did:peer:2.EzB"], creator: false)
    try await db.account.setNameRev(Self.now)

    #expect(try await !repository.takeDisplayName("Stale", rev: Self.now - 1))
    #expect(try await repository.takeDisplayName("Taken", rev: Self.now + 1))

    #expect(try await db.account.get()?.displayName == "Taken")
    #expect(try await db.account.get()?.nameRev == Self.now + 1)
    let member = try await db.groupMembers.getMember(groupId: "g1", groupDid: Self.groupMe)
    #expect(member?.displayName == "Taken")
    let group = try #require(try await db.conversations.getConversationById("g1"))
    #expect(
      ConversationMapper.toDomainModel(group).participants.first(where: \.isCurrentUser)?
        .displayName == "Taken")
    // A 1.0 device names no rev: the held one stays
    #expect(try await repository.takeDisplayName("Older app", rev: nil))
    #expect(try await db.account.get()?.nameRev == Self.now + 1)
    #expect(try await owed.isEmpty)
  }

  @Test("a name owed to a chat that was blocked since is dropped, not sent")
  func staleRows() async throws {
    try await direct("d1", peer: "did:peer:2.EzA")
    _ = try await repository.setDisplayName("New")
    try await db.execute("UPDATE conversations SET blocked = 1")

    _ = try await flushReleased()

    #expect(wire.sent.isEmpty)
    #expect(try await owed.isEmpty)
  }

  // MARK: Owing again

  @Test("a chat that goes active or is unblocked owes the name, a direct one and once renamed")
  func owesTheChat() async throws {
    try await direct("d1", peer: "did:peer:2.EzA")
    try await direct("blocked", peer: "did:peer:2.EzB", blocked: true)
    try await group("g1", others: ["did:peer:2.EzX"], creator: true)

    try await repository.owePeerProfile(conversationId: "d1", handshake: false)
    #expect(try await owed.isEmpty)

    try await db.account.setNameRev(5)
    for id in ["d1", "blocked", "g1", "nobody"] {
      try await repository.owePeerProfile(conversationId: id, handshake: false)
    }

    #expect(try await owed == ["PROFILE_NAME|d1|did:peer:2.EzA"])
  }

  @Test(
    "a peer whose ratchet was reset is owed the name in each chat and group, and the group's name we created"
  )
  func owesThePeer() async throws {
    try await direct("d1", peer: "did:peer:2.EzA")
    try await group("mine", others: ["did:peer:2.EzA"], creator: true, nameRev: 4)
    try await group("theirs", others: ["did:peer:2.EzA"], creator: false, nameRev: 4)

    try await repository.owePeerProfile(ourDid: Self.ours, peerDid: "did:peer:2.EzA")
    #expect(try await owed.isEmpty)

    try await db.account.setNameRev(5)
    try await repository.owePeerProfile(ourDid: Self.ours, peerDid: "did:peer:2.EzA")
    try await repository.owePeerProfile(ourDid: Self.groupMe, peerDid: "did:peer:2.EzA")

    #expect(
      try await owed == [
        "GROUP_NAME|mine|did:peer:2.EzA", "PROFILE_NAME|d1|did:peer:2.EzA",
        "PROFILE_NAME|mine|did:peer:2.EzA", "PROFILE_NAME|theirs|did:peer:2.EzA",
      ])
  }

  @Test("a member added to a group we created is owed its name once it was ever set")
  func owesNewMembers() async throws {
    try await group("unnamed", others: ["did:peer:2.EzX"], creator: true)
    try await group("named", others: ["did:peer:2.EzX"], creator: true, nameRev: 3)
    try await group("theirs", others: ["did:peer:2.EzX"], creator: false, nameRev: 3)

    for id in ["unnamed", "named", "theirs"] {
      try await repository.oweGroupInfo(groupId: id, memberDids: ["did:peer:2.EzX"])
    }

    #expect(try await owed == ["GROUP_NAME|named|did:peer:2.EzX"])
  }

  // MARK: Renaming a group

  @Test("the creator renames the group: name, revision, system line and a row per other member")
  func renamesTheGroup() async throws {
    try await group("g1", others: ["did:peer:2.EzX", "did:peer:2.EzY"], creator: true)

    #expect(try await repository.renameGroup(groupId: "g1", name: "  Friends  "))

    let chat = try #require(try await db.conversations.getConversationById("g1"))
    #expect(chat.displayName == "Friends" && chat.nameRev == Self.now)
    #expect(
      try await owed == ["GROUP_NAME|g1|did:peer:2.EzX", "GROUP_NAME|g1|did:peer:2.EzY"])
    let line = try #require(try await lines().first.flatMap(SystemLineCodec.decode))
    #expect(line == .groupRenamed(byDid: Self.groupMe, now: "Friends"))

    _ = try await flushReleased()
    let frame = try #require(wire.sent.first)
    #expect(frame.from == Self.groupMe)
    let sent = try body(frame)
    #expect(sent.optString("group_id") == "g1")
    #expect(sent.optJSONObject("name")?.optString("value") == "Friends")
  }

  @Test("our other devices are told of a group's new name and picture once each")
  func tellsOurOtherDevicesOnce() async throws {
    try await group("g1", others: ["did:peer:2.EzX", "did:peer:2.EzY"], creator: true)
    let sync = RecordingSync()
    repository.setSyncRecorder(sync)

    _ = try await repository.renameGroup(groupId: "g1", name: "Friends")
    _ = try await repository.setGroupAvatar(groupId: "g1", jpeg: Data([1]))
    _ = try await flushReleased()
    #expect(wire.sent.count == 4)
    #expect(sync.calls == ["sent g1 group-info", "sent g1 group-info"])

    clock.advance(by: .milliseconds(1))
    _ = try await repository.renameGroup(groupId: "g1", name: "Family")
    _ = try await flushReleased()
    #expect(sync.calls.count == 3)
  }

  @Test("our other devices are told of our picture when it changes, and not when it does not")
  func tellsOurOtherDevicesOfOurPicture() async throws {
    let sync = RecordingSync()
    repository.setSyncRecorder(sync)

    _ = try await repository.setAvatar(Data([1]))
    _ = try await repository.setAvatar(Data([1]))
    _ = try await repository.setAvatar(nil)
    _ = try await repository.setAvatar(nil)

    #expect(sync.calls == ["picture own", "picture own"])
  }

  @Test("our other devices are told of our picture switched off for a contact, and not of it on")
  func tellsOurOtherDevicesOfSharingOff() async throws {
    try await direct("d1", peer: "did:peer:2.EzA")
    let sync = RecordingSync()
    repository.setSyncRecorder(sync)

    _ = try await repository.setShareAvatar(conversationId: "d1", share: false)
    _ = try await repository.setShareAvatar(conversationId: "d1", share: true)

    #expect(sync.calls == ["conv d1 sharing-off"])
  }

  @Test("our name and picture are told to our devices when the screen that set them is gone")
  func tellsThoughCancelled() async throws {
    try await direct("d1", peer: "did:peer:2.EzA")
    let sync = RecordingSync()
    repository.setSyncRecorder(sync)
    let repository = self.repository

    try await Task {
      withUnsafeCurrentTask { $0?.cancel() }
      _ = try await repository.setDisplayName("New")
      _ = try await repository.setAvatar(Data([1]))
      _ = try await repository.setShareAvatar(conversationId: "d1", share: false)
    }.value

    #expect(sync.calls == ["settings New -", "picture own", "conv d1 sharing-off"])
  }

  @Test("nobody else renames: not a member, not an active group, not to a blank or the same name")
  func refusals() async throws {
    try await group("theirs", others: ["did:peer:2.EzX"], creator: false)
    try await group("mine", others: ["did:peer:2.EzX"], creator: true, name: "Family")
    try await direct("d1", peer: "did:peer:2.EzA")

    #expect(try await repository.renameGroup(groupId: "theirs", name: "Friends") == false)
    #expect(try await repository.renameGroup(groupId: "d1", name: "Friends") == false)
    #expect(try await repository.renameGroup(groupId: "nobody", name: "Friends") == false)
    #expect(try await repository.renameGroup(groupId: "mine", name: "   ") == false)
    #expect(try await repository.renameGroup(groupId: "mine", name: "Family") == false)
    try await db.execute("UPDATE conversations SET status = 'CLOSED' WHERE id = 'mine'")
    #expect(try await repository.renameGroup(groupId: "mine", name: "Friends") == false)

    #expect(try await owed.isEmpty)
    #expect(try await lines().isEmpty)
  }

  @Test("a group name we do not own is dropped at flush, not sent")
  func groupRowOfAGroupWeDoNotOwn() async throws {
    try await group("theirs", others: ["did:peer:2.EzX"], creator: false, nameRev: 3)
    try await MessageControlOutboxStore(database: db.database).enqueue(
      MessageControlOutboxRecord(
        kind: "GROUP_NAME", conversationId: "theirs", targetSenderDid: "", targetWireId: "",
        recipientDid: "did:peer:2.EzX", queuedAt: Self.now))

    let summary = try await flushReleased()

    #expect(wire.sent.isEmpty)
    #expect(summary.dropped == 1)
  }
}
