import Foundation
import GRDB
import NyxDomain
import NyxFoundation
import NyxNetwork
import NyxPersistence
import NyxProtocol
import NyxTestSupport
import Testing
import os

@testable import NyxData
@testable import NyxPersistence

/// The rows a recipient's phone must never wake for: a name or a picture goes out behind a frame
/// that wakes it anyway, and never alone.
@Suite(.timeLimit(.minutes(1)))
struct ControlOutboxQuietTests {
  private static let now: Int64 = 1_700_000_000_000
  private static let ours = "did:peer:2.EzOurs"
  private static let groupMe = "did:peer:2.EzGroupMe"
  private static let ana = "did:peer:2.EzAna"
  private static let ben = "did:peer:2.EzBen"

  private let db: TestDatabase
  private let wire = ScriptedControlWire()
  private let clock = ManualClock(wallMillis: ControlOutboxQuietTests.now)
  private let repository: ControlOutboxRepositoryImpl
  private let follows = OSAllocatedUnfairLock(initialState: true)
  /// The recipients whose pair waits for a session.
  private let noSession = OSAllocatedUnfairLock(initialState: Set<String>())

  init() async throws {
    let db = try TestDatabase()
    let wire = wire
    self.db = db
    let box = OSAllocatedUnfairLock<ControlOutboxRepositoryImpl?>(initialState: nil)
    let follows = follows
    let noSession = noSession
    let following = FollowingWire(wire) { follows.withLock { $0 } ? box.withLock { $0 } : nil }
    let repository = ControlOutboxRepositoryImpl(
      conversationStore: db.conversations, messageStore: db.messages,
      outboxStore: MessageControlOutboxStore(database: db.database),
      groupMemberStore: db.groupMembers, accountStore: db.account,
      chatDeletes: db.chatDeleteOutbox,
      transaction: GRDBTransactionRunner(database: db.database), wire: following,
      removePacked: { _ in }, awaits: { _, to in noSession.withLock { $0.contains(to) } },
      clock: clock, log: RecordingLogSink().log(.chat))
    box.withLock { $0 = repository }
    self.repository = repository
    try await db.account.setDisplayName("Old")
  }

  private func direct(_ id: String, peer: String) async throws {
    try await db.insert(
      conversationRecord(
        id: id, type: .direct, status: .active,
        participants: [
          participant(Self.ours, "Me", isCurrentUser: true, role: .owner),
          participant(peer, "Peer", isCurrentUser: false),
        ], timestamp: 1_000))
  }

  private func enqueue(_ kind: ControlOutboxKind, _ chat: String, _ to: String, at: Int64? = nil)
    async throws
  {
    try await MessageControlOutboxStore(database: db.database).enqueue(
      MessageControlOutboxRecord(
        kind: kind.rawValue, conversationId: chat, targetSenderDid: "", targetWireId: "",
        recipientDid: to, queuedAt: at ?? Self.now))
  }

  private var owed: [String] {
    get async throws {
      try await MessageControlOutboxStore(database: db.database).getAll()
        .map { "\($0.kind)|\($0.recipientDid)" }.sorted()
    }
  }

  private var types: [String] {
    get throws {
      try wire.sent.map { try JSONObject(parsing: $0.envelope).optString("type", fallback: "") }
    }
  }

  @Test("a plain flush sends every kind but the four quiet ones, which stay queued")
  func plainFlushLeavesQuietRows() async throws {
    follows.withLock { $0 = false }
    try await groupWithNewMember()
    try await db.execute("UPDATE conversations SET avatar_rev = 2 WHERE id = 'g1'")
    try await db.account.setNameRev(5)
    try await db.account.setAvatarRev(2)
    try await direct("d1", peer: Self.ana)
    _ = try await repository.setChatTimer(conversationId: "d1", secs: 60)
    try await enqueue(.profileName, "d1", Self.ana)
    try await enqueue(.profileAvatar, "d1", Self.ana)
    try await enqueue(.groupName, "g1", Self.ana)
    try await enqueue(.groupAvatar, "g1", Self.ana)

    let summary = try await repository.flush()

    #expect(summary.sent == 1)
    #expect(try types == [DIDCommType.chatTimer.rawValue])
    #expect(
      try await owed == [
        "GROUP_AVATAR|\(Self.ana)", "GROUP_NAME|\(Self.ana)", "PROFILE_AVATAR|\(Self.ana)",
        "PROFILE_NAME|\(Self.ana)",
      ])
  }

  private var devicesBody: DevicesBody { DevicesBody(list: Data([1, 2, 3]), bundles: []) }

  @Test("an announce sends every list owed in its chat and no other row, and says when one stays")
  func chatListsAreReleased() async throws {
    follows.withLock { $0 = false }
    try await direct("d1", peer: Self.ana)
    try await direct("d2", peer: Self.ben)
    try await repository.oweDevices(conversationId: "d1", recipient: Self.ana, body: devicesBody)
    try await repository.oweDevices(conversationId: "d2", recipient: Self.ben, body: devicesBody)
    let spare = SpareBundle(
      otk: Data(repeating: 1, count: 32), kem: Data(repeating: 2, count: PeerBundle.kemBytes),
      caps: 0)
    try await repository.oweSpare(ourDid: Self.ours, peerDid: Self.ana, spare: spare)
    try await enqueue(.profileName, "d1", Self.ana)

    #expect(try await repository.releaseDevices(conversationId: "d1") == [])

    #expect(try types == [DIDCommType.devices.rawValue])
    #expect(
      try await owed == [
        "DEVICES|\(Self.ben)", "PROFILE_NAME|\(Self.ana)", "SPARE|\(Self.ana)",
      ])
    #expect(
      try await repository.releaseDevices(conversationId: "d1") == [], "nothing owed is done")
  }

  @Test("a list that cannot leave is named, is not packed with no session, and stays quiet")
  func listThatCannotLeave() async throws {
    follows.withLock { $0 = false }
    try await direct("d1", peer: Self.ana)
    try await repository.oweDevices(conversationId: "d1", recipient: Self.ana, body: devicesBody)
    noSession.withLock { $0 = [Self.ana] }

    // Packing it would ask for a session each time
    for _ in 0..<2 {
      #expect(try await repository.releaseDevices(conversationId: "d1") == [Self.ana])
    }
    #expect(try types == [])

    noSession.withLock { $0 = [] }
    wire.leaveUnpaid([Self.ana])
    #expect(try await repository.releaseDevices(conversationId: "d1") == [Self.ana])

    // Not left marked: a later pass does not send it alone
    wire.leaveUnpaid([])
    wire.reset()
    _ = try await repository.flush()
    #expect(try types == [])
    #expect(try await owed == ["DEVICES|\(Self.ana)"])
  }

  @Test(
    "a lost device's list leaves on a plain pass with nothing kept in memory, a quiet removal's waits"
  )
  func lostDeviceListLeavesByItsStoredMark() async throws {
    follows.withLock { $0 = false }
    try await direct("d1", peer: Self.ana)
    try await direct("d2", peer: Self.ben)
    try await repository.oweDevices(
      conversationId: "d1", recipient: Self.ana, body: devicesBody,
      removal: RemovalTelling.atOnce)
    try await repository.oweDevices(
      conversationId: "d2", recipient: Self.ben, body: devicesBody, removal: RemovalTelling.quiet)
    // A later list over the row takes the removal in, and keeps its mark
    try await repository.oweDevices(conversationId: "d1", recipient: Self.ana, body: devicesBody)

    _ = try await repository.flush()

    #expect(try types == [DIDCommType.devices.rawValue])
    #expect(try await owed == ["DEVICES|\(Self.ben)"])
  }

  @Test("an announce leaves the at-once mark of a list that already had it")
  func releaseKeepsAnEarlierMark() async throws {
    follows.withLock { $0 = false }
    try await direct("d1", peer: Self.ana)
    try await repository.oweDevices(conversationId: "d1", recipient: Self.ana, body: devicesBody)
    wire.leaveUnpaid([Self.ana])
    // As a removal marks its list, which could not leave just then
    #expect(await repository.releaseDevices(conversationId: "d1", recipient: Self.ana) == false)
    #expect(try await repository.releaseDevices(conversationId: "d1") == [Self.ana])

    wire.leaveUnpaid([])
    wire.reset()
    _ = try await repository.flush()

    #expect(try types == [DIDCommType.devices.rawValue])
  }

  @Test("an announce that finds a pass running waits for it to send the lists")
  func announceWaitsForTheRunningPass() async throws {
    follows.withLock { $0 = false }
    try await direct("d1", peer: Self.ana)
    try await direct("d2", peer: Self.ben)
    try await repository.oweDevices(conversationId: "d1", recipient: Self.ana, body: devicesBody)
    _ = try await repository.setChatTimer(conversationId: "d2", secs: 60)
    let gate = AsyncOneShot<Bool>()
    wire.onSend { _ = try? await gate.value() }
    let pass = Task { [repository] in _ = try await repository.flush() }
    #expect(await waitUntil { wire.sent.count == 1 })

    let announce = Task { [repository] in
      try await repository.releaseDevices(conversationId: "d1")
    }
    #expect(await waitUntil { repository.idleWaiterCount == 1 })
    gate.complete(true)

    #expect(try await announce.value == [])
    try await pass.value
  }

  @Test("a device list and a spare bundle wait for a release, and then leave behind it")
  func deviceRowsAreQuiet() async throws {
    follows.withLock { $0 = false }
    try await direct("d1", peer: Self.ana)
    let spare = SpareBundle(
      otk: Data(repeating: 1, count: 32), kem: Data(repeating: 2, count: PeerBundle.kemBytes),
      caps: 0)
    try await repository.oweDevices(conversationId: "d1", recipient: Self.ana, body: devicesBody)
    try await repository.oweSpare(ourDid: Self.ours, peerDid: Self.ana, spare: spare)

    let plain = try await repository.flush()

    #expect(plain.sent == 0)
    #expect(try await owed == ["DEVICES|\(Self.ana)", "SPARE|\(Self.ana)"])

    let released = try await repository.releaseBehind(Self.ana)

    #expect(released.sent == 2)
    #expect(
      try types == [DIDCommType.devices.rawValue, DIDCommType.spare.rawValue])
    #expect(try await owed.isEmpty)
  }

  @Test("a newer device list takes the place of the one still queued for the device")
  func newerListReplacesTheOlder() async throws {
    try await direct("d1", peer: Self.ana)
    try await repository.oweDevices(conversationId: "d1", recipient: Self.ana, body: devicesBody)
    try await repository.oweDevices(
      conversationId: "d1", recipient: Self.ana,
      body: DevicesBody(list: Data([9]), bundles: []))

    let rows = try await MessageControlOutboxStore(database: db.database).getAll()

    #expect(rows.count == 1)
    #expect(rows.first?.payload == DevicesBody(list: Data([9]), bundles: []).encoded().serialized())
  }

  @Test("a list owed for a stale tag does not take the place of the row already queued")
  func queuedListStays() async throws {
    try await direct("d1", peer: Self.ana)
    try await repository.oweDevicesUnlessQueued(
      conversationId: "d1", recipient: Self.ana, body: devicesBody)
    try await repository.oweDevicesUnlessQueued(
      conversationId: "d1", recipient: Self.ana,
      body: DevicesBody(list: Data([9]), bundles: []))

    let rows = try await MessageControlOutboxStore(database: db.database).getAll()

    #expect(rows.map(\.payload) == [devicesBody.encoded().serialized()])
  }

  @Test("a device list queued for a device of the peer is sent to that device DID")
  func listGoesToTheDevice() async throws {
    let device = "did:peer:2.EzAnaPhone"
    _ = try await db.deviceStore.apply(
      DeviceListRecord(rootDid: Self.ana, own: false, version: 1, tag: "t", blob: Data()),
      devices: [DeviceRecord(rootDid: Self.ana, deviceDid: device, ik: Data(count: 32))], now: 1)
    try await direct("d1", peer: Self.ana)
    let toDevices = ControlOutboxRepositoryImpl(
      conversationStore: db.conversations, messageStore: db.messages,
      outboxStore: MessageControlOutboxStore(database: db.database),
      groupMemberStore: db.groupMembers, accountStore: db.account,
      chatDeletes: db.chatDeleteOutbox,
      transaction: GRDBTransactionRunner(database: db.database), wire: wire,
      devices: db.devices, removePacked: { _ in }, clock: clock,
      log: RecordingLogSink().log(.chat))
    try await toDevices.oweDevices(conversationId: "d1", recipient: device, body: devicesBody)

    _ = try await toDevices.releaseBehind(device)

    #expect(wire.sent.map(\.to) == [device])
    #expect(try types == [DIDCommType.devices.rawValue])
  }

  @Test("a release sends that recipient's quiet rows: no other chat's rows, no row of another kind")
  func releaseIsPerRecipient() async throws {
    try await direct("d1", peer: Self.ana)
    try await direct("d2", peer: Self.ben)
    _ = try await repository.setDisplayName("New")
    _ = try await repository.setChatTimer(conversationId: "d1", secs: 60)
    _ = try await repository.setChatTimer(conversationId: "d2", secs: 60)

    let summary = try await repository.releaseBehind(Self.ana)

    #expect(summary.sent == 1)
    #expect(wire.sent.map(\.to) == [Self.ana])
    #expect(try types == [DIDCommType.profile.rawValue])
    #expect(
      try await owed == [
        "PROFILE_NAME|\(Self.ben)", "TIMER|\(Self.ana)", "TIMER|\(Self.ben)",
      ])
  }

  @Test("a release made while a pass runs is not lost with that pass")
  func releaseDuringPass() async throws {
    try await direct("d1", peer: Self.ana)
    try await direct("d2", peer: Self.ben)
    _ = try await repository.setDisplayName("New")
    wire.onSend { [repository] in repository.release(Self.ben) }

    _ = try await repository.releaseBehind(Self.ana)

    #expect(await waitUntil { wire.sent.count == 2 })
    #expect(Set(wire.sent.map(\.to)) == [Self.ana, Self.ben])
    #expect(try await owed.isEmpty)
  }

  @Test("a reaction the mediator took lets the quiet rows follow it, and the pass after stops")
  func reactionReleases() async throws {
    try await direct("d1", peer: Self.ana)
    try await db.store(message("m1", in: "d1", from: Self.ana, content: "zdravo", status: .sent))
    _ = try await repository.setDisplayName("New")
    _ = try await repository.react(messageId: "m1", emoji: "👍")

    _ = try await repository.flush()

    #expect(await waitUntil { wire.sent.count == 2 })
    #expect(try types.first == DIDCommType.reaction.rawValue)
    #expect(try await owed.isEmpty)
    // The ACK of the quiet frame asks for a pass too; it finds nothing owed
    #expect(await waitUntil(timeout: .milliseconds(300)) { wire.sent.count > 2 } == false)
  }

  @Test("a reaction that was held leaves the quiet rows queued")
  func heldReactionDoesNotRelease() async throws {
    try await direct("d1", peer: Self.ana)
    try await db.store(message("m1", in: "d1", from: Self.ana, content: "zdravo", status: .sent))
    _ = try await repository.setDisplayName("New")
    _ = try await repository.react(messageId: "m1", emoji: "👍")
    wire.answer(.held)

    _ = try await repository.flush()

    #expect(wire.sent.count == 1)
    #expect(try await owed.contains("PROFILE_NAME|\(Self.ana)"))
  }

  @Test("a quiet row older than the age bound stays, a plain one is dropped")
  func ageBound() async throws {
    try await direct("d1", peer: Self.ana)
    let old = Self.now - ControlOutboxRepositoryImpl.maxAgeMs - 1
    try await db.account.setNameRev(5)
    try await enqueue(.profileName, "d1", Self.ana, at: old)
    try await enqueue(.timer, "d1", Self.ana, at: old)
    wire.answer(.held)
    repository.release(Self.ana)

    let summary = try await repository.flush()

    #expect(summary.dropped == 1)
    #expect(try await owed == ["PROFILE_NAME|\(Self.ana)"])
  }

  @Test("a release that ends held leaves the rows quiet for the next plain flush")
  func heldReleaseDoesNotLinger() async throws {
    try await direct("d1", peer: Self.ana)
    _ = try await repository.setDisplayName("New")
    wire.answer(.held)
    _ = try await repository.releaseBehind(Self.ana)
    wire.answer(.acked)
    wire.reset()

    let summary = try await repository.flush()

    #expect(summary.sent == 0 && wire.sent.isEmpty)
    #expect(try await owed == ["PROFILE_NAME|\(Self.ana)"])
  }

  @Test("our name owed at a handshake goes in the next pass, at an unblock it waits")
  func handshakeVersusUnblock() async throws {
    try await direct("d1", peer: Self.ana)
    try await direct("d2", peer: Self.ben)
    try await db.account.setNameRev(5)

    try await repository.owePeerProfile(conversationId: "d2", handshake: false)
    _ = try await repository.flush()
    #expect(wire.sent.isEmpty)

    try await repository.owePeerProfile(conversationId: "d1", handshake: true)
    _ = try await repository.flush()
    #expect(wire.sent.map(\.to) == [Self.ana])
    #expect(try await owed == ["PROFILE_NAME|\(Self.ben)"])
  }

  private func groupWithNewMember() async throws {
    try await db.insert(
      conversationRecord(
        id: "g1", type: .group, name: "Family",
        participants: [
          participant(Self.groupMe, "Me", isCurrentUser: true, role: .owner),
          participant(Self.ana, "Ana", isCurrentUser: false),
        ], timestamp: 1_000))
    try await db.groupMembers.insertMember(
      GroupMemberRecord(
        groupId: "g1", groupDid: Self.groupMe, displayName: "Me", isSelf: true, addedAt: 1,
        adminDid: Self.groupMe))
    try await db.groupMembers.insertMember(
      GroupMemberRecord(groupId: "g1", groupDid: Self.ana, displayName: "Ana", addedAt: 1))
    try await db.execute("UPDATE conversations SET name_rev = 3 WHERE id = 'g1'")
  }

  @Test("a member added to a group we created is sent the group's name at once")
  func newMemberGroupInfo() async throws {
    try await groupWithNewMember()

    try await repository.oweGroupInfo(groupId: "g1", memberDids: [Self.ana])
    _ = try await repository.flush()

    #expect(wire.sent.map(\.to) == [Self.ana])
    #expect(try await owed.isEmpty)
  }

  @Test("a new member without a session is still owed at once when the session is ready")
  func newMemberWithoutSession() async throws {
    try await groupWithNewMember()
    wire.answer(.noSession)

    try await repository.oweGroupInfo(groupId: "g1", memberDids: [Self.ana])
    _ = try await repository.flush()
    #expect(try await owed == ["GROUP_NAME|\(Self.ana)"])

    wire.answer(.acked)
    wire.reset()
    _ = try await repository.flush()

    #expect(wire.sent.map(\.to) == [Self.ana])
    #expect(try await owed.isEmpty)
  }

  @Test("a rename and a picture the creator sets go to every member in the next flush")
  func creatorChangeGoesAtOnce() async throws {
    try await groupWithNewMember()

    #expect(try await repository.renameGroup(groupId: "g1", name: "Friends"))
    #expect(try await repository.setGroupAvatar(groupId: "g1", jpeg: Data([1, 2, 3])))
    _ = try await repository.flush()

    #expect(wire.sent.map(\.to) == [Self.ana, Self.ana])
    #expect(try await owed.isEmpty)
  }

  @Test("a quiet row nothing is left to tell is dropped by a plain pass, unsent")
  func moot() async throws {
    try await direct("d1", peer: Self.ana)
    try await enqueue(.groupName, "d1", Self.ana)

    let summary = try await repository.flush()

    #expect(summary.dropped == 1 && wire.sent.isEmpty)
    #expect(try await owed.isEmpty)
  }

  @Test("deleting a chat removes the quiet rows it was owed")
  func deletedChatClearsRows() async throws {
    try await direct("d1", peer: Self.ana)
    _ = try await repository.setDisplayName("New")

    try await db.execute("DELETE FROM conversations WHERE id = 'd1'")

    #expect(try await owed.isEmpty)
  }
}

/// A `ControlWire` that tells the followers of each frame the mediator took, as `NaviaControlWire`
/// does.
private final class FollowingWire: ControlWire {
  private let inner: ScriptedControlWire
  private let follower: @Sendable () -> (any PeerFrameFollower)?

  init(_ inner: ScriptedControlWire, follower: @escaping @Sendable () -> (any PeerFrameFollower)?) {
    self.inner = inner
    self.follower = follower
  }

  func send(envelope: String, from: String, to: String) async throws -> WireResult {
    let result = try await inner.send(envelope: envelope, from: from, to: to)
    if result == .acked { follower()?.frameWent(to: to) }
    return result
  }
}
