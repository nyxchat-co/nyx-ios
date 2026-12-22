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

/// The pictures `ControlOutboxRepositoryImpl` owes: `PROFILE_AVATAR` and `GROUP_AVATAR` rows are
/// dirty flags, and the frame is built from the stored picture when it goes out.
@Suite(.timeLimit(.minutes(1)))
struct ControlOutboxAvatarTests {
  private static let now: Int64 = 1_700_000_000_000
  private static let ceiling: Int64 = 9_007_199_254_740_991
  private static let ours = "did:peer:2.EzOurs"
  private static let groupMe = "did:peer:2.EzGroupMe"

  private let db: TestDatabase
  private let wire = ScriptedControlWire()
  private let clock = ManualClock(wallMillis: ControlOutboxAvatarTests.now)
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

  private static let picture = Data([0xFF, 0xD8, 0xFF, 0xE0] + [UInt8](repeating: 7, count: 40))

  private func avatar(of frame: ScriptedControlWire.Sent?) throws -> JSONObject {
    let frame = try #require(frame)
    return try #require(try body(frame).optJSONObject("avatar"))
  }

  // MARK: Our picture

  @Test("a picture is owed to every active unblocked direct peer and to no group or whistle")
  func setFansOut() async throws {
    try await direct("d1", peer: "did:peer:2.EzA")
    try await direct("blocked", peer: "did:peer:2.EzB", blocked: true)
    try await direct("whistle", peer: "did:peer:2.EzW", type: .whistle)
    try await direct("pending", peer: "did:peer:2.EzP", status: .pending)
    try await group("g1", others: ["did:peer:2.EzX"], creator: false)

    #expect(try await repository.setAvatar(Self.picture))

    #expect(try await owed == ["PROFILE_AVATAR|d1|did:peer:2.EzA"])
    #expect(try await db.account.avatarJpeg() == Self.picture)
    #expect(try await db.account.get()?.avatarRev == Self.now)

    _ = try await flushReleased()
    let avatar = try avatar(of: wire.sent.first)
    #expect(avatar.optLong("rev") == Self.now)
    #expect(avatar.optString("jpeg") == JavaBase64.encode([UInt8](Self.picture)))
  }

  @Test(
    "switching it off for one contact sends a removal to that contact only, and back sends it again"
  )
  func switchOff() async throws {
    try await direct("d1", peer: "did:peer:2.EzA")
    try await direct("d2", peer: "did:peer:2.EzB")
    _ = try await repository.setAvatar(Self.picture)
    _ = try await flushReleased()
    wire.reset()
    clock.advance(by: .seconds(5))

    #expect(try await repository.setShareAvatar(conversationId: "d1", share: false))
    #expect(try await owed == ["PROFILE_AVATAR|d1|did:peer:2.EzA"])
    _ = try await flushReleased()

    #expect(wire.sent.map(\.to) == ["did:peer:2.EzA"])
    let off = try avatar(of: wire.sent.first)
    #expect(off.optLong("rev") == Self.now + 5_000 && !off.has("jpeg"))

    wire.reset()
    clock.advance(by: .seconds(5))
    _ = try await repository.setShareAvatar(conversationId: "d1", share: true)
    _ = try await flushReleased()
    let on = try avatar(of: wire.sent.first)
    #expect(on.has("jpeg"))
  }

  @Test("removing the picture sends a removal to each contact")
  func remove() async throws {
    try await direct("d1", peer: "did:peer:2.EzA")
    _ = try await repository.setAvatar(Self.picture)
    _ = try await flushReleased()
    wire.reset()
    clock.advance(by: .seconds(5))

    #expect(try await repository.setAvatar(nil))
    _ = try await flushReleased()

    let avatar = try avatar(of: wire.sent.first)
    #expect(avatar.optLong("rev") == Self.now + 5_000 && !avatar.has("jpeg"))
    #expect(try await db.account.avatarJpeg() == nil)
  }

  @Test(
    "the biggest picture, with the slashes the writer escapes, still fits a frame of 46000 bytes")
  func biggestFrame() async throws {
    // did:peer:2 DIDs of a realistic length: two keys and a service each
    let ours = "did:peer:2.Ez6LSa" + String(repeating: "x", count: 700)
    let peer = "did:peer:2.Ez6LSb" + String(repeating: "x", count: 700)
    try await db.insert(
      conversationRecord(
        id: "d1",
        participants: [
          participant(ours, "Me", isCurrentUser: true, role: .owner),
          participant(peer, "Peer", isCurrentUser: false),
        ], timestamp: 1_000))
    // Slashes in the base64 are escaped to two characters, so a picture of arbitrary bytes is the larger frame
    var state: UInt64 = 7
    let noise = (0..<ProfileCodec.maxAvatarBytes - 4).map { _ -> UInt8 in
      state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
      return UInt8(truncatingIfNeeded: state >> 33)
    }
    let biggest = Data([0xFF, 0xD8, 0xFF, 0xE0] + noise)
    _ = try await repository.setAvatar(biggest)
    _ = try await flushReleased()

    let frame = try #require(wire.sent.first)
    #expect(frame.envelope.contains("\\/"))
    #expect(frame.envelope.utf8.count <= 46_000, "\(frame.envelope.utf8.count)")
  }

  @Test("a block, a switch off and an unblock still take the picture away from that contact")
  func switchWhileBlocked() async throws {
    try await direct("d1", peer: "did:peer:2.EzA")
    _ = try await repository.setAvatar(Self.picture)
    _ = try await flushReleased()
    wire.reset()
    clock.advance(by: .seconds(5))

    try await db.execute("UPDATE conversations SET blocked = 1 WHERE id = 'd1'")
    #expect(try await repository.setShareAvatar(conversationId: "d1", share: false))
    #expect(try await owed.isEmpty)
    try await db.execute("UPDATE conversations SET blocked = 0 WHERE id = 'd1'")
    try await repository.owePeerProfile(conversationId: "d1", handshake: false)
    _ = try await flushReleased()

    let avatar = try avatar(of: wire.sent.first)
    #expect(avatar.optLong("rev") == Self.now + 5_000 && !avatar.has("jpeg"))
  }

  @Test("the same picture again changes nothing, and a group's the same or none says so")
  func unchanged() async throws {
    try await direct("d1", peer: "did:peer:2.EzA")
    try await group("mine", others: ["did:peer:2.EzX"], creator: true)
    _ = try await repository.setAvatar(Self.picture)
    clock.advance(by: .seconds(5))
    #expect(try await repository.setAvatar(Self.picture))
    #expect(try await db.account.get()?.avatarRev == Self.now)

    #expect(try await repository.setGroupAvatar(groupId: "mine", jpeg: nil) == false)
    _ = try await repository.setGroupAvatar(groupId: "mine", jpeg: Self.picture)
    #expect(try await repository.setGroupAvatar(groupId: "mine", jpeg: Self.picture) == false)
  }

  // MARK: The group's picture

  @Test("only the creator sets the group picture; it is owed to the members and written as a line")
  func groupPicture() async throws {
    try await group("mine", others: ["did:peer:2.EzX", "did:peer:2.EzY"], creator: true)
    try await group("theirs", others: ["did:peer:2.EzX"], creator: false)

    #expect(try await repository.setGroupAvatar(groupId: "theirs", jpeg: Self.picture) == false)
    #expect(try await owed.isEmpty)

    #expect(try await repository.setGroupAvatar(groupId: "mine", jpeg: Self.picture))
    #expect(
      try await owed == ["GROUP_AVATAR|mine|did:peer:2.EzX", "GROUP_AVATAR|mine|did:peer:2.EzY"])
    #expect(try await lines().contains { $0.contains("\"gpic\"") })
    #expect(try await db.conversations.avatarJpeg(conversationId: "mine") == Self.picture)
  }

  @Test("a member added later is owed the group picture")
  func newMemberOwed() async throws {
    try await group("mine", others: ["did:peer:2.EzX"], creator: true)
    _ = try await repository.setGroupAvatar(groupId: "mine", jpeg: Self.picture)
    _ = try await flushReleased()

    try await repository.oweGroupInfo(groupId: "mine", memberDids: ["did:peer:2.EzNew"])

    #expect(try await owed.contains("GROUP_AVATAR|mine|did:peer:2.EzNew"))
  }
}
