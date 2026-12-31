import Foundation
import GRDB
import NyxDomain
import NyxFoundation
import NyxPersistence
import NyxProtocol
import NyxTestSupport
import Testing
import os

@testable import NyxData
@testable import NyxPersistence

/// `ControlOutboxRepositoryImpl` over a real database and a scripted wire: nyx-android's
/// `ControlOutboxRepositoryImplTest`. The row is a dirty flag, the frame is built at flush time
/// from the chat's stored timer, and a row goes only when the mediator ACKed it while it was still
/// the one the pass read.
@Suite(.timeLimit(.minutes(1)))
struct ControlOutboxRepositoryImplTests {
  private static let chat = "chat-1"
  private static let ours = "did:peer:2.EzOurs"
  private static let peer = "did:peer:2.EzPeer"
  private static let now: Int64 = 1_700_000_000_000

  private let db: TestDatabase
  private let wire = ScriptedControlWire()
  private let clock = ManualClock(wallMillis: ControlOutboxRepositoryImplTests.now)
  private let logSink = RecordingLogSink()
  private let repository: ControlOutboxRepositoryImpl

  init() async throws {
    db = try TestDatabase()
    repository = ControlOutboxRepositoryImpl(
      conversationStore: db.conversations, messageStore: db.messages,
      outboxStore: MessageControlOutboxStore(database: db.database),
      groupMemberStore: db.groupMembers, accountStore: db.account, chatDeletes: db.chatDeleteOutbox,
      transaction: GRDBTransactionRunner(database: db.database), wire: wire,
      removePacked: { _ in }, clock: clock, log: logSink.log(.chat))
    try await givenChat()
  }

  private func givenChat(
    type: ConversationType = .direct, status: ConversationStatus = .active
  ) async throws {
    try await db.insert(
      conversationRecord(
        id: Self.chat, type: type, status: status,
        participants: [
          participant(Self.ours, "Me", isCurrentUser: true, role: .owner),
          participant(Self.peer, "Ana", isCurrentUser: false),
        ], timestamp: 1_000))
  }

  private var rows: [MessageControlOutboxRecord] {
    get async throws { try await MessageControlOutboxStore(database: db.database).getAll() }
  }

  private func systemLines() async throws -> [MessageRecord] {
    try await db.database.read { db in
      try MessageRecord.fetchAll(db, sql: "SELECT * FROM messages WHERE type = 'SYSTEM'")
    }
  }

  // MARK: Setting

  @Test("a changed lifetime stores the setting, a system line, and owes the peer a frame")
  func changed() async throws {
    #expect(try await repository.setChatTimer(conversationId: Self.chat, secs: 3_600) == .changed)

    let chat = try await db.conversations.getConversationById(Self.chat)
    #expect(chat?.disappearSecs == 3_600)
    #expect(chat?.disappearRev == 1)
    #expect(try await systemLines().count == 1)
    let owed = try await rows
    #expect(owed.map(\.recipientDid) == [Self.peer])
    #expect(owed.map(\.kind) == ["TIMER"])
  }

  @Test("the same lifetime again changes nothing")
  func unchanged() async throws {
    _ = try await repository.setChatTimer(conversationId: Self.chat, secs: 3_600)

    #expect(try await repository.setChatTimer(conversationId: Self.chat, secs: 3_600) == .unchanged)

    #expect(try await systemLines().count == 1)
    #expect(try await db.conversations.getConversationById(Self.chat)?.disappearRev == 1)
  }

  @Test("each change moves the revision on, and the row is owed once with the last value")
  func revisionMovesOn() async throws {
    _ = try await repository.setChatTimer(conversationId: Self.chat, secs: 3_600)
    _ = try await repository.setChatTimer(conversationId: Self.chat, secs: 0)

    #expect(try await db.conversations.getConversationById(Self.chat)?.disappearRev == 2)
    #expect(try await rows.count == 1)
    #expect(try await systemLines().count == 2)
  }

  @Test("a lifetime out of range, an unknown chat, a closed chat and a whistle are refused")
  func refused() async throws {
    #expect(try await repository.setChatTimer(conversationId: Self.chat, secs: 29) == .refused)
    #expect(
      try await repository.setChatTimer(conversationId: Self.chat, secs: 2_419_201) == .refused)
    #expect(try await repository.setChatTimer(conversationId: "nobody", secs: 60) == .refused)

    #expect(try await rows.isEmpty)
    #expect(try await systemLines().isEmpty)
  }

  @Test("a closed chat takes no timer")
  func closedChat() async throws {
    try await db.execute("UPDATE conversations SET status = 'CLOSED'")

    #expect(try await repository.setChatTimer(conversationId: Self.chat, secs: 60) == .refused)
  }

  @Test("a whistle thread takes no timer")
  func whistleThread() async throws {
    try await db.execute("UPDATE conversations SET type = 'WHISTLE'")

    #expect(try await repository.setChatTimer(conversationId: Self.chat, secs: 60) == .refused)
    #expect(try await rows.isEmpty)
  }

  @Test("a mailbox whose link came up gets only what is owed from it")
  func flushesOneMailbox() async throws {
    let other = "did:peer:2.EzOtherMailbox"
    try await db.insert(
      conversationRecord(
        id: "chat-2", type: .direct, status: .active,
        participants: [
          participant(other, "Me", isCurrentUser: true, role: .owner),
          participant("did:peer:2.EzBob", "Bob", isCurrentUser: false),
        ], timestamp: 1_000))
    for chat in [Self.chat, "chat-2"] {
      _ = try await repository.setChatTimer(conversationId: chat, secs: 3_600)
    }
    try await db.chatDeleteOutbox.enqueue(
      ChatDeleteOutboxRecord(ourDid: other, peerDid: "did:peer:2.EzGone", queuedAt: Self.now))

    _ = try await repository.flush(from: Self.ours, authenticatedAt: Self.now)

    #expect(wire.sent.map(\.from) == [Self.ours])
    #expect(try await rows.map(\.conversationId) == ["chat-2"])
  }

  /// Every DID is a mailbox of its own.
  private struct EveryMailbox: IsolatedMailboxes {
    let conversations: [String: String]

    func isIsolated(_ ourDid: String) async -> Bool { true }
    func isolatedDid(ofConversation conversationId: String) async throws -> String? {
      conversations[conversationId]
    }
  }

  @Test("a session that arrived sends what waited on its pair, and nothing of another mailbox")
  func flushesOneSession() async throws {
    let other = "did:peer:2.EzOtherMailbox"
    try await db.insert(
      conversationRecord(
        id: "chat-2", type: .direct, status: .active,
        participants: [
          participant(other, "Me", isCurrentUser: true, role: .owner),
          participant("did:peer:2.EzBob", "Bob", isCurrentUser: false),
        ], timestamp: 1_000))
    let held = ControlOutboxRepositoryImpl(
      conversationStore: db.conversations, messageStore: db.messages,
      outboxStore: MessageControlOutboxStore(database: db.database),
      groupMemberStore: db.groupMembers, accountStore: db.account, chatDeletes: db.chatDeleteOutbox,
      transaction: GRDBTransactionRunner(database: db.database), wire: wire,
      isolated: EveryMailbox(conversations: [Self.chat: Self.ours, "chat-2": other]),
      removePacked: { _ in }, clock: clock, log: logSink.log(.chat))
    // Queued by another instance: what the person just did in a chat would take it at once
    for chat in [Self.chat, "chat-2"] {
      _ = try await repository.setChatTimer(conversationId: chat, secs: 3_600)
    }

    let sync = RecordingSync()
    held.setSyncRecorder(sync)
    _ = try await held.flush()
    #expect(wire.sent.isEmpty)

    _ = try await held.flush(sessionOf: RatchetPair(ourDid: Self.ours, peerDid: Self.peer))
    // What waits for our other device behind this session is told of it too
    #expect(sync.calls.last == "session \(Self.peer)")
    #expect(wire.sent.map(\.from) == [Self.ours])
    #expect(try await rows.map(\.conversationId) == ["chat-2"])
  }

  // MARK: Owing a peer the timer

  @Test("the peer is owed the chat's timer as it stands, without a system line")
  func owesThePeerTheTimerAsItStands() async throws {
    _ = try await repository.setChatTimer(conversationId: Self.chat, secs: 3_600)
    _ = try await repository.flush()
    _ = try await repository.setChatTimer(conversationId: Self.chat, secs: 300)
    wire.answer(.acked)
    _ = try await repository.flush()
    let sentBefore = wire.sent.count
    let linesBefore = try await systemLines().count

    try await repository.owePeerTimer(ourDid: Self.ours, peerDid: Self.peer)
    #expect(try await rows.map(\.recipientDid) == [Self.peer])
    _ = try await repository.flush()

    let frame = try #require(wire.sent.last)
    #expect(wire.sent.count == sentBefore + 1)
    #expect(frame.to == Self.peer)
    #expect(frame.envelope.contains("\"secs\":300"))
    #expect(frame.envelope.contains("\"rev\":2"))
    #expect(try await systemLines().count == linesBefore)
    #expect(try await db.conversations.getConversationById(Self.chat)?.disappearRev == 2)
  }

  @Test("nothing is owed for a chat whose timer was never set, another pair or another peer")
  func owesNothingElse() async throws {
    try await repository.owePeerTimer(ourDid: Self.ours, peerDid: Self.peer)
    #expect(try await rows.isEmpty)

    _ = try await repository.setChatTimer(conversationId: Self.chat, secs: 3_600)
    wire.answer(.acked)
    _ = try await repository.flush()
    try await repository.owePeerTimer(ourDid: "did:peer:2.EzOther", peerDid: Self.peer)
    try await repository.owePeerTimer(ourDid: Self.ours, peerDid: "did:peer:2.EzStranger")

    #expect(try await rows.isEmpty)
  }

  @Test("a closed chat, a whistle thread and a group are owed nothing")
  func owesNothingForOtherChats() async throws {
    _ = try await repository.setChatTimer(conversationId: Self.chat, secs: 3_600)
    wire.answer(.acked)
    _ = try await repository.flush()

    for (column, value) in [("status", "CLOSED"), ("type", "WHISTLE"), ("type", "GROUP")] {
      try await db.execute("UPDATE conversations SET \(column) = '\(value)'")
      try await repository.owePeerTimer(ourDid: Self.ours, peerDid: Self.peer)
      #expect(try await rows.isEmpty, "\(column) \(value)")
      try await db.execute("UPDATE conversations SET status = 'ACTIVE', type = 'DIRECT'")
    }
  }

  @Test("a timer already owed stays one row, later than the one it replaces")
  func owedTwiceIsOneRow() async throws {
    _ = try await repository.setChatTimer(conversationId: Self.chat, secs: 3_600)
    let first = try await rows.map(\.queuedAt)

    try await repository.owePeerTimer(ourDid: Self.ours, peerDid: Self.peer)

    let after = try await rows
    #expect(after.count == 1)
    #expect(after[0].queuedAt > first[0])
  }

  // MARK: Flush

  @Test("an ACKed frame removes the row, and is built from the stored timer")
  func ackedRemovesTheRow() async throws {
    _ = try await repository.setChatTimer(conversationId: Self.chat, secs: 3_600)
    wire.answer(.acked)

    let summary = try await repository.flush()

    #expect(summary == ControlFlushSummary(sent: 1, dropped: 0, owed: 0))
    #expect(try await rows.isEmpty)
    let sent = wire.sent
    #expect(sent.count == 1)
    #expect(sent.first?.from == Self.ours)
    #expect(sent.first?.to == Self.peer)
    #expect(sent.first?.envelope.contains("3600") == true)
  }

  @Test("a pair with no session keeps the row and spends no attempt")
  func noSessionKeepsTheRow() async throws {
    _ = try await repository.setChatTimer(conversationId: Self.chat, secs: 3_600)
    wire.answer(.noSession)
    for _ in 0..<8 { _ = try await repository.flush() }

    #expect(wire.sent.count == 8)
    #expect(try await rows.count == 1)

    wire.answer(.acked)
    #expect(try await repository.flush().sent == 1)
  }

  @Test("a refused frame drops the row")
  func refusedDropsTheRow() async throws {
    _ = try await repository.setChatTimer(conversationId: Self.chat, secs: 3_600)
    wire.answer(.refused)

    #expect(try await repository.flush() == ControlFlushSummary(sent: 0, dropped: 1, owed: 0))
    #expect(try await rows.isEmpty)
  }

  @Test("an unconfirmed frame keeps the row, for five sends in this process")
  func unconfirmedIsBounded() async throws {
    _ = try await repository.setChatTimer(conversationId: Self.chat, secs: 3_600)
    wire.answer(.unconfirmed)

    for _ in 0..<9 { _ = try await repository.flush() }

    #expect(wire.sent.count == ControlOutboxRepositoryImpl.maxAttempts)
    #expect(try await rows.count == 1)
  }

  @Test("a held send ends the pass and keeps the row")
  func heldEndsThePass() async throws {
    _ = try await repository.setChatTimer(conversationId: Self.chat, secs: 3_600)
    wire.answer(.held)

    let summary = try await repository.flush()

    #expect(summary.sent == 0)
    #expect(summary.owed == 1)
    #expect(try await rows.count == 1)
  }

  @Test("a row older than 31 days is dropped without a send")
  func agedRowIsDropped() async throws {
    _ = try await repository.setChatTimer(conversationId: Self.chat, secs: 3_600)
    clock.advance(by: .seconds(31 * 24 * 60 * 60 + 1))

    #expect(try await repository.flush() == ControlFlushSummary(sent: 0, dropped: 1, owed: 0))
    #expect(wire.sent.isEmpty)
  }

  @Test("a row whose chat is gone, or whose recipient left, is dropped without a send")
  func moot() async throws {
    _ = try await repository.setChatTimer(conversationId: Self.chat, secs: 3_600)
    try await db.execute("UPDATE conversations SET status = 'CLOSED'")

    #expect(try await repository.flush().dropped == 1)
    #expect(wire.sent.isEmpty)
  }

  @Test("a change queued while a frame is in flight stays owed")
  func changeInFlightStaysOwed() async throws {
    _ = try await repository.setChatTimer(conversationId: Self.chat, secs: 3_600)
    wire.onSend { [repository] in
      // The user changes the lifetime while the first frame is on its way
      _ = try? await repository.setChatTimer(conversationId: Self.chat, secs: 7_200)
    }
    wire.answer(.acked)

    let summary = try await repository.flush()

    #expect(summary.sent == 1)
    #expect(summary.owed == 1)
    #expect(try await rows.count == 1)
    #expect(try await db.conversations.getConversationById(Self.chat)?.disappearSecs == 7_200)
  }

  // MARK: Contact-confirm

  private static let proof = (1...UInt8(ContactFingerprint.proofBytes)).map { $0 }

  private func queueConfirm(
    conversationId: String = ControlOutboxRepositoryImplTests.chat,
    recipient: String = ControlOutboxRepositoryImplTests.peer,
    payload: String? = Base64Url.encode(ControlOutboxRepositoryImplTests.proof)
  ) async throws {
    try await MessageControlOutboxStore(database: db.database).enqueue(
      MessageControlOutboxRecord(
        kind: ControlOutboxKind.confirm.rawValue, conversationId: conversationId,
        recipientDid: recipient, queuedAt: Self.now, payload: payload))
  }

  @Test(
    "a queued contact-confirm goes from our DID to the peer, the receiver reads its proof, and the row goes on ACK"
  )
  func sendsAConfirm() async throws {
    try await queueConfirm()

    #expect(try await repository.flush() == ControlFlushSummary(sent: 1, dropped: 0, owed: 0))

    let sent = try #require(wire.sent.first)
    #expect(sent.from == Self.ours)
    #expect(sent.to == Self.peer)
    let frame = try JSONObject(parsing: sent.envelope)
    #expect(frame.optString("type") == DIDCommType.contactConfirm.rawValue)
    #expect(ContactConfirmBody.decode(frame.opt("body"))?.proof == Self.proof)
    #expect(try await rows.isEmpty)
  }

  @Test(
    "an unconfirmed contact-confirm stays owed and goes again under a new id, beside a timer of the same chat"
  )
  func resendsAConfirm() async throws {
    try await queueConfirm()
    wire.answer(.unconfirmed)
    _ = try await repository.flush()
    #expect(try await rows.count == 1)

    _ = try await repository.setChatTimer(conversationId: Self.chat, secs: 3_600)
    wire.answer(.acked)
    #expect(try await repository.flush().sent == 2)

    let ids = try wire.sent.map { try JSONObject(parsing: $0.envelope).optString("id") }
    #expect(ids.count == 3)
    #expect(Set(ids).count == 3)
    #expect(try await rows.isEmpty)
  }

  @Test(
    "a contact-confirm with a proof that does not read, a group chat, or a recipient who left is dropped unsent"
  )
  func dropsAMootConfirm() async throws {
    try await db.insert(
      conversationRecord(
        id: "group", type: .group,
        participants: [
          participant(Self.ours, "Me", isCurrentUser: true, role: .owner),
          participant("did:peer:2.EzMember", "Bo", isCurrentUser: false),
        ]))
    try await queueConfirm(payload: "not-a-proof")
    try await queueConfirm(conversationId: "group", recipient: "did:peer:2.EzMember")
    try await queueConfirm(recipient: "did:peer:2.EzSomeoneElse")

    #expect(try await repository.flush().dropped == 3)
    #expect(wire.sent.isEmpty)
    #expect(try await rows.isEmpty)
  }

  @Test("a send that is cancelled spends nothing of the budget")
  func cancelledSendSpendsNothing() async throws {
    _ = try await repository.setChatTimer(conversationId: Self.chat, secs: 3_600)
    wire.failWith(CancellationError())
    for _ in 0..<7 { _ = try? await repository.flush() }
    wire.failWith(nil)
    wire.answer(.acked)

    #expect(try await repository.flush().sent == 1)
  }

  // MARK: Message-delete

  private func queueDelete(
    _ wireId: String, recipient: String = ControlOutboxRepositoryImplTests.peer,
    sender: String = ControlOutboxRepositoryImplTests.ours, queuedAt: Int64 = now
  ) async throws {
    try await MessageControlOutboxStore(database: db.database).enqueue(
      MessageControlOutboxRecord(
        kind: ControlOutboxKind.delete.rawValue, conversationId: Self.chat,
        targetSenderDid: sender, targetWireId: wireId, recipientDid: recipient,
        queuedAt: queuedAt))
  }

  @Test("the deletes a peer is owed go in one frame the receiver reads, and the rows go on ACK")
  func sendsADelete() async throws {
    for id in ["m1", "m2", "m3"] { try await queueDelete(id) }

    #expect(try await repository.flush() == ControlFlushSummary(sent: 1, dropped: 0, owed: 0))

    let sent = try #require(wire.sent.first)
    #expect(wire.sent.count == 1)
    #expect(sent.from == Self.ours)
    #expect(sent.to == Self.peer)
    let frame = try JSONObject(parsing: sent.envelope)
    #expect(frame.optString("type") == DIDCommType.messageDelete.rawValue)
    #expect(MessageDeleteBody.decode(frame.opt("body"))?.ids == ["m1", "m2", "m3"])
    #expect(try await rows.isEmpty)
  }

  @Test("more than 100 deletes owed to one peer go in frames of 100")
  func chunksTheDeletes() async throws {
    for index in 0..<250 { try await queueDelete("m\(index)", queuedAt: Self.now + Int64(index)) }

    let summary = try await repository.flush()

    #expect(summary == ControlFlushSummary(sent: 3, dropped: 0, owed: 0))
    let sizes = try wire.sent.map {
      try MessageDeleteBody.decode(JSONObject(parsing: $0.envelope).opt("body"))?.ids.count
    }
    #expect(sizes == [100, 100, 50])
  }

  @Test("an offline or unconfirmed delete stays owed, and a held send ends the pass")
  func deleteStaysOwed() async throws {
    try await queueDelete("m1")

    for result in [WireResult.noSession, .unconfirmed, .held] {
      wire.answer(result)
      let summary = try await repository.flush()
      #expect(summary.sent == 0, "\(result)")
      #expect(summary.owed == 1, "\(result)")
    }
    #expect(try await rows.count == 1)
  }

  @Test("a refused delete is dropped, with every id of its frame")
  func refusedDelete() async throws {
    try await queueDelete("m1")
    try await queueDelete("m2")
    wire.answer(.refused)

    #expect(try await repository.flush() == ControlFlushSummary(sent: 0, dropped: 2, owed: 0))
    #expect(try await rows.isEmpty)
  }

  @Test(
    "a delete for a recipient who is not in the chat, a DID we are not, or a closed chat is dropped unsent"
  )
  func mootDeletes() async throws {
    try await queueDelete("stranger", recipient: "did:peer:2.EzSomeoneElse")
    try await queueDelete("old-did", sender: "did:peer:2.EzOldDid")
    #expect(try await repository.flush().dropped == 2)

    try await queueDelete("m1")
    try await db.execute("UPDATE conversations SET status = 'CLOSED'")
    #expect(try await repository.flush().dropped == 1)

    #expect(wire.sent.isEmpty)
    #expect(try await rows.isEmpty)
  }

  @Test("a delete goes before a timer owed to the same peer")
  func deletesGoFirst() async throws {
    _ = try await repository.setChatTimer(conversationId: Self.chat, secs: 3_600)
    try await queueDelete("m1")

    _ = try await repository.flush()

    let types = try wire.sent.map { try JSONObject(parsing: $0.envelope).optString("type") }
    #expect(types == [DIDCommType.messageDelete.rawValue, DIDCommType.chatTimer.rawValue])
  }

  @Test("a delete queued again while its frame is in flight stays owed")
  func deleteQueuedInFlight() async throws {
    try await queueDelete("m1")
    wire.onSend { [self] in try? await queueDelete("m1", queuedAt: Self.now + 5) }

    let summary = try await repository.flush()

    #expect(summary.sent == 1)
    #expect(summary.owed == 1)
    #expect(try await rows.map(\.queuedAt) == [Self.now + 5])
  }
}

/// A `ControlWire` that records what it was given and answers as it is told.
final class ScriptedControlWire: ControlWire {
  struct Sent: Sendable, Equatable {
    var envelope: String
    var from: String
    var to: String
  }

  private struct State: Sendable {
    var sent: [Sent] = []
    var answer: WireResult = .acked
    var unpaid: Set<String> = []
    var failure: (any Error)?
    var hook: (@Sendable () async -> Void)?
  }

  private let state = OSAllocatedUnfairLock(initialState: State())

  var sent: [Sent] { state.withLock { $0.sent } }

  func reset() { state.withLock { $0.sent = [] } }

  func answer(_ result: WireResult) { state.withLock { $0.answer = result } }

  /// Every frame to one of `recipients` is answered `.unpaid`, whatever the others get.
  func leaveUnpaid(_ recipients: Set<String>) { state.withLock { $0.unpaid = recipients } }

  func failWith(_ error: (any Error)?) { state.withLock { $0.failure = error } }

  func onSend(_ hook: @escaping @Sendable () async -> Void) {
    state.withLock { $0.hook = hook }
  }

  func send(envelope: String, from: String, to: String) async throws -> WireResult {
    let (answer, failure, hook) = state.withLock { state in
      state.sent.append(Sent(envelope: envelope, from: from, to: to))
      let hook = state.hook
      state.hook = nil
      return (state.unpaid.contains(to) ? WireResult.unpaid : state.answer, state.failure, hook)
    }
    await hook?()
    if let failure { throw failure }
    return answer
  }
}
