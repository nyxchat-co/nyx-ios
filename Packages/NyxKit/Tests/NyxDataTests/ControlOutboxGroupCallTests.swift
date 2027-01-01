import Foundation
import GRDB
import NyxCallProtocol
import NyxDomain
import NyxFoundation
import NyxPersistence
import NyxProtocol
import NyxTestSupport
import Testing
import os

@testable import NyxData
@testable import NyxPersistence

/// The group call's two rows in the control outbox: a start goes out at once and wakes, an end
/// leaves by itself right after the start and is otherwise held until a frame to the same member
/// pays the wake, and both end with their room.
@Suite(.timeLimit(.minutes(1)))
struct ControlOutboxGroupCallTests {
  private static let now: Int64 = 1_700_000_000_000
  private static let hourMs: Int64 = 60 * 60 * 1_000
  private static let hour = now - now % hourMs
  private static let groupMe = "did:peer:2.EzGroupMe"
  private static let ana = "did:peer:2.EzAna"
  private static let ben = "did:peer:2.EzBen"
  private static let callId = "6f1c2b3a-0d4e-4f5a-8b6c-7d8e9f0a1b2c"

  private let db: TestDatabase
  private let wire = ScriptedControlWire()
  private let clock = ManualClock(wallMillis: ControlOutboxGroupCallTests.now)
  private let repository: ControlOutboxRepositoryImpl
  /// The outbox over what the database holds, as a start of the app makes it.
  private let afterRestart: ControlOutboxRepositoryImpl
  private let secret = GroupCallSecret.random()

  init() async throws {
    let db = try TestDatabase()
    self.db = db
    let outbox = { [wire, clock] in
      ControlOutboxRepositoryImpl(
        conversationStore: db.conversations, messageStore: db.messages,
        outboxStore: MessageControlOutboxStore(database: db.database),
        groupMemberStore: db.groupMembers, accountStore: db.account,
        chatDeletes: db.chatDeleteOutbox,
        transaction: GRDBTransactionRunner(database: db.database), wire: wire,
        removePacked: { _ in }, clock: clock, log: RecordingLogSink().log(.chat))
    }
    repository = outbox()
    afterRestart = outbox()
    try await db.insert(
      conversationRecord(
        id: "g1", type: .group, name: "Family",
        participants: [
          participant(Self.groupMe, "Me", isCurrentUser: true, role: .owner),
          participant(Self.ana, "Ana", isCurrentUser: false),
          participant(Self.ben, "Ben", isCurrentUser: false),
        ], timestamp: 1_000))
    for (did, name, isSelf) in [
      (Self.groupMe, "Me", true), (Self.ana, "Ana", false), (Self.ben, "Ben", false),
    ] {
      try await db.groupMembers.insertMember(
        GroupMemberRecord(
          groupId: "g1", groupDid: did, displayName: name, isSelf: isSelf, addedAt: 1))
    }
  }

  private var start: GroupCallStartBody {
    GroupCallStartBody(groupId: "g1", callId: Self.callId, secret: secret, video: true)
  }

  private var owed: [String] {
    get async throws {
      try await MessageControlOutboxStore(database: db.database).getAll()
        .map { "\($0.kind)|\($0.recipientDid)" }.sorted()
    }
  }

  @Test("a start goes to every other member at once, with the secret in the frame")
  func startGoesToEveryMember() async throws {
    try await repository.oweGroupCallStart(start)

    let summary = try await repository.flush()

    #expect(summary.sent == 2)
    #expect(Set(wire.sent.map(\.to)) == [Self.ana, Self.ben])
    let frame = try JSONObject(parsing: #require(wire.sent.first).envelope)
    #expect(frame.optString("type") == DIDCommType.gcallStart.rawValue)
    #expect(frame.optString("from") == Self.groupMe)
    #expect(GroupCallStartBody.decode(frame.opt("body")) == start)
    #expect(try await owed.isEmpty)
  }

  @Test(
    "each member whose start the mediator took is rung, with the call, our group DID and the queue time, and the rings hear of the end once it is queued"
  )
  func takenStartRingsItsMember() async throws {
    let rung = OSAllocatedUnfairLock<[String]>(initialState: [])
    let ended = OSAllocatedUnfairLock<[String]>(initialState: [])
    repository.setGroupStartRings(
      .init(
        started: { groupId, callId, ourRoot, recipient, queuedAt in
          rung.withLock { $0.append("\(groupId)|\(callId)|\(ourRoot)|\(recipient)|\(queuedAt)") }
        }, ended: { callId in ended.withLock { $0.append(callId) } }))
    try await repository.oweGroupCallStart(start)

    _ = try await repository.flush()

    let ring = { (did: String) in "g1|\(Self.callId)|\(Self.groupMe)|\(did)|\(Self.now)" }
    #expect(rung.withLock { $0 }.sorted() == [ring(Self.ana), ring(Self.ben)])
    #expect(ended.withLock { $0.isEmpty })

    try await repository.oweGroupCallEnd(groupId: "g1", callId: Self.callId)

    #expect(ended.withLock { $0 } == [Self.callId])
  }

  @Test(
    "an end leaves by itself only within a minute of its own start being taken",
    arguments: [(20_000, true), (59_999, true), (60_000, false), (300_000, false)])
  func endRightAfterItsStart(ageMs: Int64, leaves: Bool) async throws {
    try await repository.oweGroupCallStart(start)
    _ = try await repository.flush()
    clock.advance(by: .milliseconds(ageMs))
    try await repository.oweGroupCallEnd(groupId: "g1", callId: Self.callId)

    #expect(try await repository.flush().sent == (leaves ? 2 : 0))
  }

  @Test("an end whose start is not fresh follows a frame to the same member")
  func endIsHeld() async throws {
    try await repository.oweGroupCallEnd(groupId: "g1", callId: Self.callId)

    #expect(try await repository.flush().sent == 0)
    #expect(wire.sent.isEmpty)
    #expect(try await owed == ["GCALL_END|\(Self.ana)", "GCALL_END|\(Self.ben)"])

    let released = try await repository.releaseBehind(Self.ana)

    #expect(released.sent == 1)
    #expect(wire.sent.map(\.to) == [Self.ana])
    let frame = try JSONObject(parsing: #require(wire.sent.first).envelope)
    #expect(frame.optString("type") == DIDCommType.gcallEnd.rawValue)
    #expect(
      GroupCallEndBody.decode(frame.opt("body"))
        == GroupCallEndBody(groupId: "g1", callId: Self.callId))
    #expect(try await owed == ["GCALL_END|\(Self.ben)"])
  }

  @Test("an unpaid recipient is asked once in a pass, and a call's start reaches the others")
  func unpaidRecipientsHoldNobodyElse() async throws {
    let gone = "did:peer:2.EzGone"
    let outbox = MessageControlOutboxStore(database: db.database)
    try await db.chatDeleteOutbox.enqueue(
      ChatDeleteOutboxRecord(ourDid: "did:peer:2.EzOurs", peerDid: gone, queuedAt: Self.now))
    try await outbox.enqueue(
      MessageControlOutboxRecord(
        kind: ControlOutboxKind.delete.rawValue, conversationId: "g1",
        targetSenderDid: Self.groupMe, targetWireId: "m1", recipientDid: Self.ana,
        queuedAt: Self.now))
    try await repository.oweGroupCallStart(start)
    wire.leaveUnpaid([gone, Self.ana])

    let passes = ControlOutboxRepositoryImpl.maxAttempts + 1
    for _ in 0..<passes { _ = try await repository.flush() }

    #expect(wire.sent.filter { $0.to == Self.ben }.count == 1)
    #expect(
      wire.sent.map(\.to).filter { $0 != Self.ben }
        == Array(repeating: [gone, Self.ana], count: passes).flatMap { $0 })
    #expect(try await owed == ["DELETE|\(Self.ana)", "GCALL_START|\(Self.ana)"])
    #expect(try await db.chatDeleteOutbox.getAll().count == 1)

    // Somebody pays for them: no attempt was spent
    wire.leaveUnpaid([])
    _ = try await repository.flush()
    #expect(try await owed.isEmpty)
    #expect(try await db.chatDeleteOutbox.getAll().isEmpty)
  }

  @Test("a start that a restart of the app finds unsent is dropped, and an end stays")
  func startOfAnEarlierRunIsDropped() async throws {
    try await repository.oweGroupCallStart(start)
    try await repository.oweGroupCallEnd(groupId: "g1", callId: "another call")

    _ = try await afterRestart.flush()

    #expect(wire.sent.isEmpty)
    #expect(try await owed == ["GCALL_END|\(Self.ana)", "GCALL_END|\(Self.ben)"])
  }

  @Test("a call that ends before its start left tells nobody anything")
  func endBeforeTheStartLeft() async throws {
    try await repository.oweGroupCallStart(start)
    try await repository.oweGroupCallEnd(groupId: "g1", callId: Self.callId)

    _ = try await repository.flush()

    #expect(wire.sent.isEmpty)
    #expect(try await owed.isEmpty)
  }

  @Test("a call that ends while its start goes out tells the member it went to, and no other")
  func endDuringTheStart() async throws {
    try await repository.oweGroupCallStart(start)
    wire.onSend { [repository] in
      try? await repository.oweGroupCallEnd(groupId: "g1", callId: Self.callId)
    }

    _ = try await repository.flush()

    #expect(wire.sent.count == 1)
    let member = try #require(wire.sent.first).to
    #expect(try await owed == ["GCALL_END|\(member)"])
  }

  @Test(
    "a start has left once a member's queue took it or may have, and not while it waits for a session",
    arguments: [(WireResult.acked, true), (.unconfirmed, true), (.noSession, false)])
  func startLeft(answer: WireResult, left: Bool) async throws {
    wire.answer(answer)
    try await repository.oweGroupCallStart(start)
    await repository.flushGroupCalls()

    #expect(await repository.groupStartLeft(Self.callId) == left)
  }

  @Test("a start is told to the other devices of the account")
  func startIsSynced() async throws {
    let sync = RecordingSync()
    repository.setSyncRecorder(sync)
    try await repository.oweGroupCallStart(start)

    _ = try await repository.flush()

    #expect(Set(sync.calls) == ["sent g1 gcall-start"])
  }

  @Test("a start older than its room is dropped unsent")
  func staleStartIsDropped() async throws {
    try await repository.oweGroupCallStart(start)
    clock.advance(by: .milliseconds(GroupCallLimits.roomLifetimeMs + 1))

    let summary = try await repository.flush()

    #expect(summary.sent == 0)
    #expect(summary.dropped == 2)
    #expect(wire.sent.isEmpty)
    #expect(try await owed.isEmpty)
  }

  @Test(
    "a reconcile makes our ring key, owes it to every member once, and the held frame carries it"
  )
  func ringKeyIsOwedOnce() async throws {
    let keys = GroupRingKeyStore(database: db.database)
    repository.setGroupRingKeys(keys)

    #expect(try await repository.reconcileGroupRingKey(groupId: "g1"))
    #expect(try await owed == ["GCALL_RING_KEY|\(Self.ana)", "GCALL_RING_KEY|\(Self.ben)"])
    #expect(try await repository.reconcileGroupRingKey(groupId: "g1") == false)

    #expect(try await repository.flush().sent == 0)
    _ = try await repository.releaseBehind(Self.ana)

    let frame = try JSONObject(parsing: #require(wire.sent.first).envelope)
    #expect(frame.optString("type") == DIDCommType.gcallRingKey.rawValue)
    #expect(frame.optString("from") == Self.groupMe)
    let body = try #require(GroupRingKeyBody.decode(frame.opt("body")))
    #expect(body.key == (try await keys.key(groupId: "g1", did: Self.groupMe)))
    #expect(body.n == Self.hour + GroupCallLimits.ringKeyMaxAheadMs + 1)
  }

  @Test("a ring key frame that was refused is owed again")
  func refusedRingKeyIsOwedAgain() async throws {
    let keys = GroupRingKeyStore(database: db.database)
    repository.setGroupRingKeys(keys)
    _ = try await repository.reconcileGroupRingKey(groupId: "g1")
    wire.answer(.refused)
    _ = try await repository.releaseBehind(Self.ana)
    #expect(try await owed == ["GCALL_RING_KEY|\(Self.ben)"])

    _ = try await repository.reconcileGroupRingKey(groupId: "g1")

    #expect(try await owed == ["GCALL_RING_KEY|\(Self.ana)", "GCALL_RING_KEY|\(Self.ben)"])
  }

  @Test("where a linked device was listed the main device keeps its key and raises its n in time")
  func raisedWhereALinkedDeviceWas() async throws {
    let keys = GroupRingKeyStore(database: db.database)
    try await listADevice(under: Self.groupMe)
    // The shortest time every draw allows
    let outbox = mainOutbox { $0.lowerBound }
    outbox.setGroupRingKeys(keys)
    let key = Data(repeating: 3, count: 32)
    // An `n` above the hour, with a key every member was queued
    try await keys.renew(groupId: "g1", did: Self.groupMe, key: key, n: Self.now)
    try await keys.markSent(groupId: "g1", did: Self.ana, n: Self.now)
    try await keys.markSent(groupId: "g1", did: Self.ben, n: Self.now)
    func own() async throws -> GroupRingKeyRecord? {
      try await keys.rows(groupId: "g1").first { $0.did == Self.groupMe }
    }
    let raised = Self.hour + GroupCallLimits.ringKeyMaxAheadMs

    // The first look only draws the time
    #expect(try await outbox.reconcileGroupRingKey(groupId: "g1") == false)
    #expect(try await own()?.n == Self.now)
    #expect(try await outbox.reconcileGroupRingKey(groupId: "g1") == false)
    #expect(try await own()?.n == raised)
    #expect(try await own()?.key == key)
    #expect(try await owed == ["GCALL_RING_KEY|\(Self.ana)", "GCALL_RING_KEY|\(Self.ben)"])
    // Who holds the key is not forgotten, or a leaver would keep one that still rings
    #expect(try await keys.rows(groupId: "g1").first { $0.did == Self.ana }?.sentN == raised)
    clock.advance(by: .seconds(4 * 24 * 60 * 60))
    _ = try await outbox.reconcileGroupRingKey(groupId: "g1")
    #expect(try await own()?.n == raised)
    clock.advance(by: .seconds(24 * 60 * 60))
    _ = try await outbox.reconcileGroupRingKey(groupId: "g1")
    #expect(try await own()?.n == raised + 5 * 24 * Self.hourMs)
  }

  @Test("each group's raise has a time of its own, drawn anew after each")
  func raisesAreApart() async throws {
    let keys = GroupRingKeyStore(database: db.database)
    let otherMe = "did:peer:2.EzOtherMe"
    try await db.insert(
      conversationRecord(
        id: "g2", type: .group, name: "Work",
        participants: [
          participant(otherMe, "Me", isCurrentUser: true, role: .owner),
          participant(Self.ben, "Ben", isCurrentUser: false),
        ]))
    try await db.groupMembers.insertMember(
      GroupMemberRecord(
        groupId: "g2", groupDid: otherMe, displayName: "Me", isSelf: true, addedAt: 1))
    try await db.groupMembers.insertMember(
      GroupMemberRecord(groupId: "g2", groupDid: Self.ben, displayName: "Ben", addedAt: 1))
    try await listADevice(under: Self.groupMe)
    try await listADevice(under: otherMe)
    let day: Int64 = 24 * 60 * 60 * 1_000
    let draws = OSAllocatedUnfairLock(initialState: [1 * day, 3 * day, 6 * day, 8 * day, 9 * day])
    let asked = OSAllocatedUnfairLock(initialState: [ClosedRange<Int64>]())
    let outbox = mainOutbox { range in
      asked.withLock { $0.append(range) }
      return draws.withLock { $0.removeFirst() }
    }
    outbox.setGroupRingKeys(keys)
    /// The raised `n` of each group after a look at both, `days` from the start; 0 while unraised.
    func look(after days: Int64) async throws -> [Int64] {
      clock.setWall(Date(timeIntervalSince1970: Double(Self.now + days * day) / 1_000))
      var raised: [Int64] = []
      for (group, me) in [("g1", Self.groupMe), ("g2", otherMe)] {
        _ = try await outbox.reconcileGroupRingKey(groupId: group)
        let n = try #require(try await keys.rows(groupId: group).first { $0.did == me }?.n)
        raised.append(n > Self.hour + day + 1 ? n : 0)
      }
      return raised
    }
    func after(_ days: Int64) -> Int64 { Self.hour + days * day + day }

    #expect(try await look(after: 0) == [0, 0])
    #expect(try await look(after: 1) == [after(1), 0])
    #expect(try await look(after: 3) == [after(1), after(3)])
    #expect(try await look(after: 7) == [after(7), after(3)])
    let first = GroupCallLimits.ringKeyFirstRaiseMs
    let next = GroupCallLimits.ringKeyRaiseMs
    #expect(asked.withLock { $0 } == [first, first, next, next, next])
  }

  @Test(
    "the account raises one group's n a day, the one that has waited longest, and a leaver waits for none of it"
  )
  func oneRaiseADay() async throws {
    let keys = GroupRingKeyStore(database: db.database)
    let otherMe = "did:peer:2.EzOtherMe"
    try await db.insert(
      conversationRecord(
        id: "g2", type: .group, name: "Work",
        participants: [
          participant(otherMe, "Me", isCurrentUser: true, role: .owner),
          participant(Self.ben, "Ben", isCurrentUser: false),
        ]))
    try await db.groupMembers.insertMember(
      GroupMemberRecord(
        groupId: "g2", groupDid: otherMe, displayName: "Me", isSelf: true, addedAt: 1))
    try await db.groupMembers.insertMember(
      GroupMemberRecord(groupId: "g2", groupDid: Self.ben, displayName: "Ben", addedAt: 1))
    try await listADevice(under: Self.groupMe)
    try await listADevice(under: otherMe)
    // The longest time every draw allows: 5 days to the first raise, 9 between two
    let outbox = mainOutbox { $0.upperBound }
    outbox.setGroupRingKeys(keys)
    let hour = Self.hourMs
    let day = 24 * hour
    var numbers: [String: Int64] = [:]
    /// The groups whose `n` a pass over `groups`, `time` from the start, raised.
    func raised(after time: Int64, _ groups: [String] = ["g1", "g2"]) async throws -> [String] {
      clock.setWall(Date(timeIntervalSince1970: Double(Self.now + time) / 1_000))
      var raised: [String] = []
      for group in groups {
        _ = try await outbox.reconcileGroupRingKey(groupId: group, among: groups)
        let me = group == "g1" ? Self.groupMe : otherMe
        let n = try #require(try await keys.rows(groupId: group).first { $0.did == me }?.n)
        if let before = numbers[group], before != n { raised.append(group) }
        numbers[group] = n
      }
      return raised
    }

    #expect(try await raised(after: 0, ["g1"]) == [])
    #expect(try await raised(after: hour, ["g2"]) == [])
    #expect(try await raised(after: 5 * day) == ["g1"])
    // Due within a day of that raise: it stays due
    #expect(try await raised(after: 5 * day + hour) == [])
    #expect(try await raised(after: 6 * day) == ["g2"])
    // Both due: the one due longer is raised, and the other keeps its place
    #expect(try await raised(after: 15 * day) == ["g1"])
    #expect(try await raised(after: 24 * day) == ["g2"])

    try await db.groupMembers.markLeft(
      groupId: "g1", groupDid: Self.ana, leftAt: Self.now, reason: "LEFT")
    #expect(try await outbox.reconcileGroupRingKey(groupId: "g1", among: ["g1", "g2"]))
  }

  @Test("a group of nine takes no raise, however long it has been one of the account's")
  func largeGroupTakesNoRaise() async throws {
    let keys = GroupRingKeyStore(database: db.database)
    // g1 grows to nine, g2 has five
    for index in 0..<6 {
      try await db.groupMembers.insertMember(
        GroupMemberRecord(
          groupId: "g1", groupDid: "did:peer:2.EzMore\(index)", displayName: "More", addedAt: 1))
    }
    let otherMe = "did:peer:2.EzOtherMe"
    let others = (0..<4).map { "did:peer:2.EzOther\($0)" }
    try await db.insert(
      conversationRecord(
        id: "g2", type: .group, name: "Work",
        participants: [participant(otherMe, "Me", isCurrentUser: true, role: .owner)]
          + others.map { participant($0, "Other", isCurrentUser: false) }))
    try await db.groupMembers.insertMember(
      GroupMemberRecord(
        groupId: "g2", groupDid: otherMe, displayName: "Me", isSelf: true, addedAt: 1))
    for did in others {
      try await db.groupMembers.insertMember(
        GroupMemberRecord(groupId: "g2", groupDid: did, displayName: "Other", addedAt: 1))
    }
    try await listADevice(under: Self.groupMe)
    try await listADevice(under: otherMe)
    let outbox = mainOutbox { $0.upperBound }
    outbox.setGroupRingKeys(keys)
    let hour = Self.hourMs
    func pass(after time: Int64, _ group: String) async throws {
      clock.setWall(Date(timeIntervalSince1970: Double(Self.now + time) / 1_000))
      _ = try await outbox.reconcileGroupRingKey(groupId: group, among: ["g1", "g2"])
    }
    func number(_ group: String, _ me: String) async throws -> Int64? {
      try await keys.rows(groupId: group).first { $0.did == me }?.n
    }
    try await pass(after: 0, "g1")
    try await pass(after: hour, "g2")
    let large = try await number("g1", Self.groupMe)
    let small = try #require(try await number("g2", otherMe))

    try await pass(after: 6 * 24 * hour, "g2")
    try await pass(after: 6 * 24 * hour, "g1")

    #expect(try #require(try await number("g2", otherMe)) > small)
    #expect(try await number("g1", Self.groupMe) == large)
  }

  @Test("the times kept for a group's ring key go with its chat")
  func ringKeyTimesGo() async throws {
    let keys = [
      "ring-key:g1", "ring-key-wait:g1", "ring-key-last", "ring-key:gone", "ring-key-wait:gone",
    ]
    try await db.database.write { db in
      for key in keys {
        try db.execute(sql: "INSERT INTO sync_revs (key, rev) VALUES (?, 1)", arguments: [key])
      }
    }

    try await db.deviceStore.pruneRingKeyTimes()

    let kept = try await db.database.read { db in
      try String.fetchAll(db, sql: "SELECT key FROM sync_revs WHERE key LIKE 'ring-key%'")
    }
    #expect(kept.sorted() == ["ring-key-last", "ring-key-wait:g1", "ring-key:g1"])
  }

  private func listADevice(under root: String) async throws {
    _ = try await db.deviceStore.apply(
      DeviceListRecord(rootDid: root, own: true, version: 1, tag: "t", blob: Data()),
      devices: [
        DeviceRecord(
          rootDid: root, deviceDid: root + "-tablet", ik: Data(repeating: 1, count: 32))
      ], now: 1)
  }

  /// The outbox of a main device that knows its devices.
  private func mainOutbox(
    draw: @escaping @Sendable (ClosedRange<Int64>) -> Int64
  ) -> ControlOutboxRepositoryImpl {
    ControlOutboxRepositoryImpl(
      conversationStore: db.conversations, messageStore: db.messages,
      outboxStore: MessageControlOutboxStore(database: db.database),
      groupMemberStore: db.groupMembers, accountStore: db.account,
      chatDeletes: db.chatDeleteOutbox,
      transaction: GRDBTransactionRunner(database: db.database), wire: wire,
      devices: db.devices, removePacked: { _ in }, clock: clock, log: RecordingLogSink().log(.chat),
      draw: draw)
  }

  @Test(
    "a linked device's ring key is its own DID's, in the device type, and one queued before it is owed again"
  )
  func linkedRingKey() async throws {
    let keys = GroupRingKeyStore(database: db.database)
    let linked = "did:peer:2.EzGroupMe-tablet"
    try await db.deviceStore.putOwnDevice(
      OwnDeviceRecord(
        id: "d1", name: "Phone", platform: "ios", main: true, linkOurDid: "did:peer:2.l1",
        linkPeerDid: "did:peer:2.l2"))
    _ = try await db.deviceStore.apply(
      DeviceListRecord(rootDid: Self.groupMe, own: true, version: 1, tag: "t", blob: Data()),
      devices: [
        DeviceRecord(
          rootDid: Self.groupMe, deviceDid: linked, ik: Data(repeating: 1, count: 32),
          thisDevice: true)
      ], now: 1)
    let outbox = ControlOutboxRepositoryImpl(
      conversationStore: db.conversations, messageStore: db.messages,
      outboxStore: MessageControlOutboxStore(database: db.database),
      groupMemberStore: db.groupMembers, accountStore: db.account,
      chatDeletes: db.chatDeleteOutbox,
      transaction: GRDBTransactionRunner(database: db.database), wire: wire,
      devices: db.devices, removePacked: { _ in }, clock: clock, log: RecordingLogSink().log(.chat))
    outbox.setGroupRingKeys(keys)
    // As a plain frame left it
    try await keys.renew(groupId: "g1", did: linked, key: Data(repeating: 3, count: 32), n: 7)
    try await keys.markSent(groupId: "g1", did: Self.ana, n: 7)
    try await keys.markSent(groupId: "g1", did: Self.ben, n: 7)

    _ = try await outbox.reconcileGroupRingKey(groupId: "g1")
    #expect(try await owed == ["GCALL_RING_KEY|\(Self.ana)", "GCALL_RING_KEY|\(Self.ben)"])
    _ = try await outbox.releaseBehind(Self.ana)

    let frame = try JSONObject(parsing: #require(wire.sent.first).envelope)
    #expect(frame.optString("type") == DIDCommType.gcallRingKeyDevice.rawValue)
    #expect(frame.optString("from") == Self.groupMe)
    #expect(try #require(GroupRingKeyBody.decode(frame.opt("body"))).n == 7)
    // Queued once: the next look owes Ana nothing, and nor does one four days on
    _ = try await outbox.reconcileGroupRingKey(groupId: "g1")
    #expect(try await owed == ["GCALL_RING_KEY|\(Self.ben)"])
    clock.advance(by: .seconds(4 * 24 * 60 * 60))
    _ = try await outbox.reconcileGroupRingKey(groupId: "g1")
    #expect(try await owed == ["GCALL_RING_KEY|\(Self.ben)"])
    // Nine days on it is owed again, in case the member could not read it then
    clock.advance(by: .seconds(5 * 24 * 60 * 60))
    _ = try await outbox.reconcileGroupRingKey(groupId: "g1")
    #expect(try await owed == ["GCALL_RING_KEY|\(Self.ana)", "GCALL_RING_KEY|\(Self.ben)"])
  }

  @Test("a member's first key has ours go to that member once more, and no later one does")
  func memberKeyIsAnswered() async throws {
    let keys = GroupRingKeyStore(database: db.database)
    repository.setGroupRingKeys(keys)
    let advertised = OSAllocatedUnfairLock(initialState: [String]())
    let ringKeys = GroupRingKeyRepository(
      store: keys, groupMembers: db.groupMembers, mailboxes: MailboxStore(database: db.database),
      devices: nil, outbox: { [repository] in repository },
      sessionsReady: { AsyncStream { $0.finish() } },
      readvertise: { groupId in advertised.withLock { $0.append(groupId) } }, clock: clock)
    await ringKeys.reconcile("g1")
    _ = try await repository.releaseBehind(Self.ana)

    var sent: [Int] = []
    for n: Int64 in [5, 5, 4, 6, 6] {
      let body = GroupRingKeyBody(groupId: "g1", key: Data(repeating: 2, count: 32), n: n)
      _ = try await ringKeys.applyRingKey(body, from: Self.ana)
      await ringKeys.reconcile("g1")
      _ = try await repository.releaseBehind(Self.ana)
      sent.append(wire.sent.filter { $0.to == Self.ana }.count)
    }

    #expect(sent == [2, 2, 2, 2, 2])
    #expect(wire.sent.allSatisfy { $0.to == Self.ana })
    #expect(advertised.withLock { $0 } == ["g1"])
  }

  @Test("a member that leaves while it is owed our key again has ours made anew")
  func leaverOwedAgainHeldOurKey() async throws {
    let keys = GroupRingKeyStore(database: db.database)
    repository.setGroupRingKeys(keys)
    _ = try await repository.reconcileGroupRingKey(groupId: "g1")
    _ = try await keys.acceptPeerKey(
      groupId: "g1", did: Self.ana, key: Data(repeating: 2, count: 32), n: 5)
    #expect(try await keys.rows(groupId: "g1").first { $0.did == Self.ana }?.sentN == 0)

    try await db.groupMembers.markLeft(
      groupId: "g1", groupDid: Self.ana, leftAt: Self.now, reason: "LEFT")

    #expect(try await repository.reconcileGroupRingKey(groupId: "g1"))
  }

  @Test("a start for a group that is not ours queues nothing")
  func unknownGroupQueuesNothing() async throws {
    try await repository.oweGroupCallStart(
      GroupCallStartBody(groupId: "nope", callId: Self.callId, secret: secret, video: false))

    #expect(try await owed.isEmpty)
  }
}
