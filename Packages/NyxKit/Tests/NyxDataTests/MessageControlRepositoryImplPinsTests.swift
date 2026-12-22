import Foundation
import NyxDomain
import NyxFoundation
import NyxPersistence
import NyxProtocol
import Testing

@testable import NyxData
@testable import NyxPersistence

/// `applyPin` of `MessageControlRepositoryImpl` over a real database: a chat holds three pins, the
/// fourth drops the oldest, a pin runs out at its time, and the newest counter wins.
@Suite(.timeLimit(.minutes(1)))
struct MessageControlRepositoryImplPinsTests {
  private static let chat = "c1"
  private static let peer = "did:peer:2.EzPeer"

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
        id: Self.chat,
        participants: [
          participant("did:peer:2.EzOurs", "Me", isCurrentUser: true, role: .owner),
          participant(Self.peer, "Ana", isCurrentUser: false),
        ], timestamp: 1_000))
    for id in ["m1", "m2", "m3", "m4"] {
      try await harness.db.store(
        message(id, in: Self.chat, from: Self.peer, content: id, status: .delivered))
    }
  }

  private func pin(_ id: String, until: Int64?, at: Int64, by actor: String = peer)
    async throws -> ControlOutcome
  {
    let body = PinBody(targetId: id, targetSender: Self.peer, until: until, at: at)
    return try await repository.applyPin(
      conversationId: Self.chat, actorDid: actor, body: body,
      payload: body.encoded().serialized() ?? "{}")
  }

  private func held() async throws -> [String] {
    try await harness.db.messages.activePins(
      conversationId: Self.chat, now: harness.wallClock.currentTimeMillis
    ).map(\.messageId)
  }

  @Test("a fourth pin drops the oldest, a pin ends at its time, and the newest counter wins")
  func limitExpiryAndOrder() async throws {
    let now = harness.wallClock.currentTimeMillis
    let hour: Int64 = 3_600_000

    #expect(try await pin("m1", until: 0, at: 10) == .applied)
    #expect(try await pin("m2", until: now + hour, at: 11) == .applied)
    #expect(try await pin("m3", until: 0, at: 12) == .applied)
    #expect(try await pin("m4", until: 0, at: 13) == .applied)
    #expect(try await held() == ["m2", "m3", "m4"])

    // an older frame, or one with the counter of the pin held, changes nothing
    #expect(try await pin("m2", until: nil, at: 11) == .ignored)
    #expect(try await pin("m1", until: 0, at: 9) == .ignored)
    #expect(try await held() == ["m2", "m3", "m4"])

    harness.wallClock.advance(by: .seconds(2 * 3_600))
    #expect(try await held() == ["m3", "m4"])

    #expect(try await pin("m3", until: nil, at: 14) == .applied)
    #expect(try await pin("m3", until: 0, at: 13) == .ignored)
    #expect(try await held() == ["m4"])

    // two actors with one counter: the greater DID wins, also after an unpin
    #expect(try await pin("m4", until: nil, at: 15, by: "did:peer:2.EzZz") == .applied)
    #expect(try await pin("m4", until: 0, at: 15) == .ignored)
    #expect(try await held().isEmpty)
  }

  @Test("a pin more than a day ahead of the clock is dropped, one inside the day holds")
  func farFutureCounterIsDropped() async throws {
    let now = harness.wallClock.currentTimeMillis
    #expect(try await pin("m1", until: 0, at: Int64.max) == .ignored)
    #expect(try await pin("m1", until: 0, at: now + PinRules.maxFutureMs + 1) == .ignored)
    #expect(try await held().isEmpty)
    #expect(try await pin("m1", until: 0, at: now + PinRules.maxFutureMs) == .applied)
    #expect(try await held() == ["m1"])
  }

  private func systemLines() async throws -> Int {
    try await harness.db.database.read { db in
      try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM messages WHERE type = 'SYSTEM'") ?? 0
    }
  }

  struct Op: Sendable {
    let id: String
    let until: Int64?
    let at: Int64
  }

  @Test(
    "an explicit unpin that holds writes a line, and a stale, expired, evicted or superseded one none",
    arguments: [
      (
        "explicit unpin applied",
        [Op(id: "m1", until: 0, at: 10), Op(id: "m1", until: nil, at: 11)], 2
      ),
      (
        "stale op",
        [Op(id: "m1", until: 0, at: 10), Op(id: "m1", until: nil, at: 9)], 1
      ),
      (
        "expiry",
        [Op(id: "m1", until: 0, at: 10), Op(id: "m1", until: 1, at: 11)], 1
      ),
      (
        "eviction",
        [
          Op(id: "m1", until: 0, at: 10), Op(id: "m2", until: 0, at: 11),
          Op(id: "m3", until: 0, at: 12), Op(id: "m4", until: 0, at: 13),
          Op(id: "m1", until: nil, at: 20),
        ], 4
      ),
    ] as [(String, [Op], Int)])
  func unpinLine(_ name: String, _ ops: [Op], _ lines: Int) async throws {
    for op in ops { _ = try await pin(op.id, until: op.until, at: op.at) }
    #expect(try await systemLines() == lines, Comment(rawValue: name))
  }

  @Test("no line says a message was pinned when the new pin is the one dropped for the fourth")
  func noLineForAnEvictedPin() async throws {
    for (id, at) in [("m1", Int64(10)), ("m2", 11), ("m3", 12)] {
      #expect(try await pin(id, until: 0, at: at) == .applied)
    }
    #expect(try await systemLines() == 3)

    #expect(try await pin("m4", until: 0, at: 5) == .applied)

    #expect(try await held() == ["m1", "m2", "m3"])
    #expect(try await systemLines() == 3)
  }

  @Test("of two pin frames parked for a message only the newest is applied, and says nothing")
  func parkedPinsApplyOnlyTheNewest() async throws {
    #expect(try await pin("m9", until: 0, at: 7) == .parked)
    #expect(try await pin("m9", until: nil, at: 8) == .parked)

    try await harness.repository.saveIncomingMessage(
      message("m9", in: Self.chat, from: Self.peer, status: .delivered))

    let stored = try #require(
      try await harness.db.messages.findBySenderAndWireId(senderDid: Self.peer, wireId: "m9"))
    #expect(try await held().isEmpty)
    #expect(try await harness.db.messages.getPin(messageId: stored.id)?.at == 8)
    #expect(try await systemLines() == 0)
  }

  @Test("a far-future parked pin neither wins the pick nor takes the real parked pin with it")
  func hostileParkedPinDoesNotShadowTheReal() async throws {
    _ = try await pin("m9", until: 0, at: Int64.max)
    #expect(try await pin("m9", until: nil, at: 8) == .parked)

    try await harness.repository.saveIncomingMessage(
      message("m9", in: Self.chat, from: Self.peer, status: .delivered))

    let stored = try #require(
      try await harness.db.messages.findBySenderAndWireId(senderDid: Self.peer, wireId: "m9"))
    #expect(try await harness.db.messages.getPin(messageId: stored.id)?.at == 8)
  }
}
