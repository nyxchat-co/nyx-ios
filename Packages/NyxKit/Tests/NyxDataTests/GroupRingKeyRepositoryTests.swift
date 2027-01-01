import Foundation
import NyxCallProtocol
import NyxDomain
import NyxFoundation
import NyxPersistence
import NyxTestSupport
import Testing
import os

@testable import NyxData

/// The ring keys members hand us, and the chats whose ring changes
/// (`docs/protocols/group-calls.md`, "Ring wake").
@Suite(.timeLimit(.minutes(1)))
struct GroupRingKeyRepositoryTests {
  static let now: Int64 = 1_700_000_000_000
  static let hour = now - now % (60 * 60 * 1_000)
  static let ana = "did:peer:2.EzAna"
  static let gone = "did:peer:2.EzGone"

  private let db: TestDatabase
  private let keys: GroupRingKeyStore
  private let repository: GroupRingKeyRepository

  init() async throws {
    let db = try TestDatabase()
    self.db = db
    keys = GroupRingKeyStore(database: db.database)
    let outbox = ControlOutboxRepositoryImpl(
      conversationStore: db.conversations, messageStore: db.messages,
      outboxStore: MessageControlOutboxStore(database: db.database),
      groupMemberStore: db.groupMembers, accountStore: db.account,
      chatDeletes: db.chatDeleteOutbox, transaction: GRDBTransactionRunner(database: db.database),
      wire: ScriptedControlWire(), removePacked: { _ in },
      clock: ManualClock(wallMillis: Self.now), log: RecordingLogSink().log(.chat))
    repository = GroupRingKeyRepository(
      store: keys, groupMembers: db.groupMembers, mailboxes: MailboxStore(database: db.database),
      devices: nil, outbox: { outbox }, sessionsReady: { AsyncStream { $0.finish() } },
      readvertise: { _ in }, clock: ManualClock(wallMillis: Self.now))
    try await db.insert(
      conversationRecord(
        id: "g1", type: .group, name: "Family",
        participants: [participant(Self.ana, "Ana", isCurrentUser: false)], timestamp: 1))
    try await db.groupMembers.insertMember(
      GroupMemberRecord(groupId: "g1", groupDid: Self.ana, displayName: "Ana", addedAt: 1))
  }

  @Test(
    "a member's key is taken only when its n is greater than the held one",
    arguments: [
      (nil, 5, true), (5, 6, true), (5, 5, false), (5, 4, false),
    ] as [(Int64?, Int64, Bool)])
  func memberKeyNeedsAGreaterN(held: Int64?, n: Int64, taken: Bool) async throws {
    if let held {
      _ = try await keys.acceptPeerKey(
        groupId: "g1", did: Self.ana, key: Data(repeating: 1, count: 32), n: held)
    }
    let key = Data(repeating: 2, count: 32)

    #expect(
      try await repository.applyRingKey(
        GroupRingKeyBody(groupId: "g1", key: key, n: n), from: Self.ana) == taken)
    #expect((try await keys.key(groupId: "g1", did: Self.ana) == key) == taken)
  }

  static let day: Int64 = 24 * 60 * 60 * 1_000

  @Test(
    "an n from more than a day ahead is kept as a day ahead, and the later of two such keys stays",
    arguments: [
      (nil, now + day + 5, now + day, true),
      (now + day, now + day + 9, now + day, true),
      (now + day + 500, now, now, true),
      (now + day - 1, now + day - 2, now + day - 1, false),
    ] as [(Int64?, Int64, Int64, Bool)])
  func farAheadIsCutDown(held: Int64?, n: Int64, kept: Int64, taken: Bool) async throws {
    if let held {
      _ = try await keys.acceptPeerKey(
        groupId: "g1", did: Self.ana, key: Data(repeating: 1, count: 32), n: held)
    }

    #expect(
      try await repository.applyRingKey(
        GroupRingKeyBody(groupId: "g1", key: Data(repeating: 2, count: 32), n: n), from: Self.ana)
        == taken)
    #expect(try await keys.rows(groupId: "g1").first?.n == kept)
  }

  @Test("at Maximum our key is taken back and none is made, and below it a higher one is")
  func maximumTakesOurKeyBack() async throws {
    let me = "did:peer:2.EzMe"
    let outbox = ControlOutboxRepositoryImpl(
      conversationStore: db.conversations, messageStore: db.messages,
      outboxStore: MessageControlOutboxStore(database: db.database),
      groupMemberStore: db.groupMembers, accountStore: db.account,
      chatDeletes: db.chatDeleteOutbox, transaction: GRDBTransactionRunner(database: db.database),
      wire: ScriptedControlWire(), removePacked: { _ in },
      clock: ManualClock(wallMillis: Self.now), log: RecordingLogSink().log(.chat))
    outbox.setGroupRingKeys(keys)
    let maximum = OSAllocatedUnfairLock(initialState: false)
    let (levels, level) = AsyncStream.makeStream(of: Bool.self)
    let (ready, sessions) = AsyncStream.makeStream(of: SessionReady.self)
    let advertised = OSAllocatedUnfairLock(initialState: [String]())
    let repository = GroupRingKeyRepository(
      store: keys, groupMembers: db.groupMembers, mailboxes: MailboxStore(database: db.database),
      devices: nil, outbox: { outbox }, sessionsReady: { ready },
      readvertise: { id in advertised.withLock { $0.append(id) } },
      clock: ManualClock(wallMillis: Self.now), isMaximum: { maximum.withLock { $0 } },
      levels: { levels })
    try await db.insert(
      conversationRecord(
        id: "g2", type: .group, name: "Work",
        participants: [
          participant(me, "Me", isCurrentUser: true, role: .owner),
          participant(Self.ana, "Ana", isCurrentUser: false),
        ]))
    try await db.groupMembers.insertMember(
      GroupMemberRecord(groupId: "g2", groupDid: me, displayName: "Me", isSelf: true, addedAt: 1))
    try await db.groupMembers.insertMember(
      GroupMemberRecord(groupId: "g2", groupDid: Self.ana, displayName: "Ana", addedAt: 1))
    func own() async throws -> GroupRingKeyRecord? {
      try await keys.rows(groupId: "g2").first { $0.did == me }
    }
    await repository.reconcile("g2")
    #expect(try await own()?.key != nil)

    maximum.withLock { $0 = true }
    repository.start()
    level.yield(true)
    try await until { try await own()?.key == nil }
    try await until { advertised.withLock { $0.filter { $0 == "g2" }.count } == 2 }
    await repository.reconcile("g2")
    #expect(try await own()?.key == nil)
    // The first key here is numbered a day past the hour and one
    let first = Self.hour + GroupCallLimits.ringKeyMaxAheadMs + 1
    #expect(try await own()?.n == first)

    maximum.withLock { $0 = false }
    level.yield(false)
    try await until { try await own()?.n == first + 1 }
    level.finish()
    sessions.finish()
  }

  @Test("a reconcile of one group leaves the day's raise to a group that has waited longer")
  func raiseGoesToTheGroupThatWaitedLonger() async throws {
    let groups = [("g2", "did:peer:2.EzMe"), ("g3", "did:peer:2.EzOtherMe")]
    for (group, me) in groups {
      try await db.insert(
        conversationRecord(
          id: group, type: .group, name: "Work",
          participants: [
            participant(me, "Me", isCurrentUser: true, role: .owner),
            participant(Self.ana, "Ana", isCurrentUser: false),
          ]))
      try await db.groupMembers.insertMember(
        GroupMemberRecord(groupId: group, groupDid: me, displayName: "Me", isSelf: true, addedAt: 1)
      )
      try await db.groupMembers.insertMember(
        GroupMemberRecord(groupId: group, groupDid: Self.ana, displayName: "Ana", addedAt: 1))
      _ = try await db.deviceStore.apply(
        DeviceListRecord(rootDid: me, own: true, version: 1, tag: "t", blob: Data()),
        devices: [
          DeviceRecord(rootDid: me, deviceDid: me + "-tablet", ik: Data(repeating: 1, count: 32))
        ], now: 1)
    }
    let clock = ManualClock(wallMillis: Self.now)
    let outbox = ControlOutboxRepositoryImpl(
      conversationStore: db.conversations, messageStore: db.messages,
      outboxStore: MessageControlOutboxStore(database: db.database),
      groupMemberStore: db.groupMembers, accountStore: db.account,
      chatDeletes: db.chatDeleteOutbox, transaction: GRDBTransactionRunner(database: db.database),
      wire: ScriptedControlWire(), devices: db.devices, removePacked: { _ in }, clock: clock,
      log: RecordingLogSink().log(.chat), draw: { $0.upperBound })
    outbox.setGroupRingKeys(keys)
    let repository = GroupRingKeyRepository(
      store: keys, groupMembers: db.groupMembers, mailboxes: MailboxStore(database: db.database),
      devices: nil, outbox: { outbox }, sessionsReady: { AsyncStream { $0.finish() } },
      readvertise: { _ in }, clock: clock)
    func number(_ group: String) async throws -> Int64? {
      let me = try #require(groups.first { $0.0 == group }).1
      return try await keys.rows(groupId: group).first { $0.did == me }?.n
    }
    // g2 is looked at first, so its time comes first
    await repository.reconcile("g2")
    clock.advance(by: .seconds(60 * 60))
    await repository.reconcile("g3")
    let longer = try #require(try await number("g2"))
    let shorter = try #require(try await number("g3"))
    clock.advance(by: .seconds(6 * 24 * 60 * 60))

    await repository.reconcile("g3")
    #expect(try await number("g3") == shorter)
    await repository.reconcile("g2")
    #expect(try #require(try await number("g2")) > longer)
  }

  @Test("a key made as the level went to Maximum is taken back at once")
  func maximumDuringAReconcile() async throws {
    let me = "did:peer:2.EzMe"
    let outbox = ControlOutboxRepositoryImpl(
      conversationStore: db.conversations, messageStore: db.messages,
      outboxStore: MessageControlOutboxStore(database: db.database),
      groupMemberStore: db.groupMembers, accountStore: db.account,
      chatDeletes: db.chatDeleteOutbox, transaction: GRDBTransactionRunner(database: db.database),
      wire: ScriptedControlWire(), removePacked: { _ in },
      clock: ManualClock(wallMillis: Self.now), log: RecordingLogSink().log(.chat))
    outbox.setGroupRingKeys(keys)
    // Below Maximum when the reconcile asks first, at it afterwards
    let asked = OSAllocatedUnfairLock(initialState: 0)
    let repository = GroupRingKeyRepository(
      store: keys, groupMembers: db.groupMembers, mailboxes: MailboxStore(database: db.database),
      devices: nil, outbox: { outbox }, sessionsReady: { AsyncStream { $0.finish() } },
      readvertise: { _ in }, clock: ManualClock(wallMillis: Self.now),
      isMaximum: {
        asked.withLock {
          $0 += 1
          return $0 > 1
        }
      })
    try await db.insert(
      conversationRecord(
        id: "g2", type: .group, name: "Work",
        participants: [
          participant(me, "Me", isCurrentUser: true, role: .owner),
          participant(Self.ana, "Ana", isCurrentUser: false),
        ]))
    try await db.groupMembers.insertMember(
      GroupMemberRecord(groupId: "g2", groupDid: me, displayName: "Me", isSelf: true, addedAt: 1))
    try await db.groupMembers.insertMember(
      GroupMemberRecord(groupId: "g2", groupDid: Self.ana, displayName: "Ana", addedAt: 1))

    await repository.reconcile("g2")

    let own = try #require(try await keys.rows(groupId: "g2").first { $0.did == me })
    #expect(own.key == nil)
  }

  private func until(_ holds: () async throws -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(10)
    while try await !holds(), ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(10))
    }
    #expect(try await holds())
  }

  @Test("a key from a DID that is no member of the group is dropped")
  func nonMemberKeyIsDropped() async throws {
    let body = GroupRingKeyBody(groupId: "g1", key: Data(repeating: 2, count: 32), n: 1)

    #expect(try await repository.applyRingKey(body, from: Self.gone) == false)
    #expect(try await keys.rows(groupId: "g1").isEmpty)
  }

  struct RingStep: Sendable, CustomTestStringConvertible {
    let name: String
    let before: Bool?
    let fact: RingFacts
    let changed: Bool

    var testDescription: String { name }
  }

  private static func fact(
    mutedUntil: Int64? = nil, hidden: Bool = false, blocked: Bool = false, group: Bool = false,
    members: Int = 0
  ) -> RingFacts {
    RingFacts(
      conversationId: "c", isGroup: group, mutedUntil: mutedUntil, hidden: hidden,
      blocked: blocked, members: members)
  }

  static let steps: [RingStep] = [
    RingStep(name: "first sight", before: nil, fact: fact(), changed: false),
    RingStep(name: "mute set", before: true, fact: fact(mutedUntil: now + 60_000), changed: true),
    RingStep(name: "mute cleared", before: false, fact: fact(), changed: true),
    RingStep(name: "mute ran out", before: false, fact: fact(mutedUntil: now), changed: true),
    RingStep(name: "hidden", before: true, fact: fact(hidden: true), changed: true),
    RingStep(name: "unhidden", before: false, fact: fact(), changed: true),
    RingStep(name: "blocked", before: true, fact: fact(blocked: true), changed: true),
    RingStep(
      name: "group grew to nine", before: true, fact: fact(group: true, members: 9), changed: true),
    RingStep(
      name: "group back to eight", before: false, fact: fact(group: true, members: 8),
      changed: true),
    RingStep(name: "nothing changed", before: true, fact: fact(), changed: false),
  ]

  @Test("a chat whose ring changes is advertised again", arguments: steps)
  func ringChangeReadvertises(_ step: RingStep) {
    let before = step.before.map { ["c": $0] } ?? [:]

    let pass = GroupRingKeyRepository.ringChanges(before: before, facts: [step.fact], now: Self.now)

    #expect(pass.changed == (step.changed ? ["c"] : []))
  }

  @Test("the soonest timed mute still running is the next look, never a mute for always")
  func nextExpiryIsTheSoonestTimedMute() {
    let facts = [
      Self.fact(mutedUntil: Self.now + 5_000), Self.fact(mutedUntil: Self.now + 1_000),
      Self.fact(mutedUntil: .max), Self.fact(mutedUntil: Self.now - 1),
    ]

    let pass = GroupRingKeyRepository.ringChanges(before: [:], facts: facts, now: Self.now)

    #expect(pass.nextExpiry == Self.now + 1_000)
  }

  @Test("a session made in the room owes the seat our ring key again")
  func heldSessionOwesTheRingKey() async throws {
    let me = "did:peer:2.EzMe"
    let outboxStore = MessageControlOutboxStore(database: db.database)
    let outbox = ControlOutboxRepositoryImpl(
      conversationStore: db.conversations, messageStore: db.messages, outboxStore: outboxStore,
      groupMemberStore: db.groupMembers, accountStore: db.account,
      chatDeletes: db.chatDeleteOutbox, transaction: GRDBTransactionRunner(database: db.database),
      wire: ScriptedControlWire(), removePacked: { _ in },
      clock: ManualClock(wallMillis: Self.now), log: RecordingLogSink().log(.chat))
    outbox.setGroupRingKeys(keys)
    let (ready, sessions) = AsyncStream.makeStream(of: SessionReady.self)
    let repository = GroupRingKeyRepository(
      store: keys, groupMembers: db.groupMembers, mailboxes: MailboxStore(database: db.database),
      devices: nil, outbox: { outbox }, sessionsReady: { ready }, readvertise: { _ in },
      clock: ManualClock(wallMillis: Self.now))
    try await db.insert(
      conversationRecord(
        id: "g2", type: .group, name: "Work",
        participants: [
          participant(me, "Me", isCurrentUser: true, role: .owner),
          participant(Self.ana, "Ana", isCurrentUser: false),
        ]))
    try await db.groupMembers.insertMember(
      GroupMemberRecord(groupId: "g2", groupDid: me, displayName: "Me", isSelf: true, addedAt: 1))
    try await db.groupMembers.insertMember(
      GroupMemberRecord(groupId: "g2", groupDid: Self.ana, displayName: "Ana", addedAt: 1))
    func owed() async throws -> Int64? {
      try await keys.rows(groupId: "g2").first { $0.did == Self.ana }?.sentN
    }
    func waitUntilSent() async throws {
      let deadline = ContinuousClock.now + .seconds(10)
      while try await owed() == nil, ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(10))
      }
      #expect(try await owed() != nil)
    }
    repository.start()
    try await waitUntilSent()
    // As the write that made the session did
    #expect(try await keys.clearSent(did: Self.ana))

    sessions.yield(SessionReady(ourDid: me, peerDid: Self.ana, wasHeld: true))

    try await waitUntilSent()
    sessions.finish()
  }
}
