import Foundation
import NyxDomain
import NyxFoundation
import NyxPersistence
import NyxProtocol
import NyxTestSupport
import Testing

@testable import NyxData
@testable import NyxPersistence

/// The `chat-delete` rows of `ControlOutboxRepositoryImpl`: a row owes one frame to a peer, with no
/// conversation left to read, and leaves by the answer the mediator gave.
@Suite(.timeLimit(.minutes(1)))
struct ControlOutboxChatDeleteTests {
  private static let ours = "did:peer:2.EzOurs"
  private static let peer = "did:peer:2.EzPeer"
  private static let now: Int64 = 1_700_000_000_000

  private let db: TestDatabase
  private let wire = ScriptedControlWire()
  private let clock = ManualClock(wallMillis: ControlOutboxChatDeleteTests.now)
  private let repository: ControlOutboxRepositoryImpl

  init() throws {
    db = try TestDatabase()
    repository = ControlOutboxRepositoryImpl(
      conversationStore: db.conversations, messageStore: db.messages,
      outboxStore: MessageControlOutboxStore(database: db.database),
      groupMemberStore: db.groupMembers, accountStore: db.account, chatDeletes: db.chatDeleteOutbox,
      transaction: GRDBTransactionRunner(database: db.database), wire: wire,
      removePacked: { _ in }, clock: clock, log: RecordingLogSink().log(.chat))
  }

  private func givenRow(queuedAt: Int64 = ControlOutboxChatDeleteTests.now) async throws {
    try await db.chatDeleteOutbox.enqueue(
      ChatDeleteOutboxRecord(ourDid: Self.ours, peerDid: Self.peer, queuedAt: queuedAt))
  }

  /// A contact-confirm owed to the peer of a chat that is still there.
  private func givenConfirm() async throws {
    try await db.insert(
      conversationRecord(
        id: "chat-1",
        participants: [
          participant(Self.ours, "Me", isCurrentUser: true),
          participant(Self.peer, "Ana", isCurrentUser: false),
        ], timestamp: 1_000))
    try await MessageControlOutboxStore(database: db.database).enqueue(
      MessageControlOutboxRecord(
        kind: ControlOutboxKind.confirm.rawValue, conversationId: "chat-1",
        recipientDid: Self.peer, queuedAt: Self.now,
        payload: Base64Url.encode((1...UInt8(ContactFingerprint.proofBytes)).map { $0 })))
  }

  @Test("an ACKed frame is the fixture's chat-delete, from our DID to the peer's, and ends the row")
  func acked() async throws {
    try await givenRow()

    let summary = try await repository.flush()

    let sent = try #require(wire.sent.first)
    #expect(sent.from == Self.ours)
    #expect(sent.to == Self.peer)
    #expect(
      try JSONObject(parsing: sent.envelope).optString("type") == DIDCommType.chatDelete.rawValue)
    #expect(summary.sent == 1)
    #expect(try await db.chatDeleteOutbox.getAll().isEmpty)
  }

  @Test("a refusal drops the row, as repeating does not change it")
  func refusedDropsTheRow() async throws {
    try await givenRow()
    wire.answer(.refused)

    _ = try await repository.flush()

    #expect(try await db.chatDeleteOutbox.getAll().isEmpty)
  }

  @Test("a missing session keeps the row, since that send asked for a session reset")
  func noSessionKeepsTheRow() async throws {
    try await givenRow()
    wire.answer(.noSession)

    _ = try await repository.flush()

    #expect(try await db.chatDeleteOutbox.getAll().count == 1)
  }

  @Test("a held send keeps the row and ends the pass before anything else is sent")
  func heldEndsThePass() async throws {
    try await givenRow()
    try await givenConfirm()
    wire.answer(.held)

    _ = try await repository.flush()

    #expect(try await db.chatDeleteOutbox.getAll().count == 1)
    #expect(wire.sent.count == 1)
    #expect(try await MessageControlOutboxStore(database: db.database).getAll().count == 1)
  }

  @Test("a chat-delete is sent before the rows of the other kinds")
  func chatDeleteGoesFirst() async throws {
    try await givenConfirm()
    try await givenRow()

    _ = try await repository.flush()

    let types = try wire.sent.map { try JSONObject(parsing: $0.envelope).optString("type") }
    #expect(types == [DIDCommType.chatDelete.rawValue, DIDCommType.contactConfirm.rawValue])
  }

  @Test("an unconfirmed send keeps the row for the next pass")
  func unconfirmedStays() async throws {
    try await givenRow()
    wire.answer(.unconfirmed)

    _ = try await repository.flush()

    #expect(try await db.chatDeleteOutbox.getAll().count == 1)
  }

  @Test("a row older than the limit is dropped without a send")
  func staleRowDropped() async throws {
    try await givenRow(queuedAt: Self.now - ControlOutboxRepositoryImpl.maxAgeMs - 1)

    _ = try await repository.flush()

    #expect(wire.sent.isEmpty)
    #expect(try await db.chatDeleteOutbox.getAll().isEmpty)
  }
}
