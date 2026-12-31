import Foundation
import NyxCallProtocol
import NyxDomain
import NyxFoundation
import NyxPersistence
import NyxTestSupport
import Testing

@testable import NyxData

/// The ring keys members hand us, and the chats whose ring changes
/// (`docs/protocols/group-calls.md`, "Ring wake").
@Suite(.timeLimit(.minutes(1)))
struct GroupRingKeyRepositoryTests {
  static let now: Int64 = 1_700_000_000_000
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
