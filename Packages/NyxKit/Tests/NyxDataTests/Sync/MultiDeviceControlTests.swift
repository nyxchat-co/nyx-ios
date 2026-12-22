import Foundation
import NyxDomain
import NyxFoundation
import NyxLogicTestSupport
import NyxPersistence
import NyxProtocol
import NyxTestSupport
import Testing
import os

@testable import NyxData

/// A chat whose peer has a linked device, on the control outbox: who a chat's frames go to, the
/// `chat-delete` of a delete for everyone, and the name the other devices of the account are told.
@Suite(.timeLimit(.minutes(1)))
struct MultiDeviceControlTests {
  private static let ours = "did:peer:2.EzOurs"
  private static let peer = "did:peer:2.EzPeer"
  private static let phone = "did:peer:2.EzPeerPhone"
  private static let now: Int64 = 1_700_000_000_000

  private let db: TestDatabase
  private let wire = ScriptedControlWire()
  private let sync = RecordingSync()
  private let repository: ControlOutboxRepositoryImpl

  init() async throws {
    db = try TestDatabase()
    repository = ControlOutboxRepositoryImpl(
      conversationStore: db.conversations, messageStore: db.messages,
      outboxStore: MessageControlOutboxStore(database: db.database),
      groupMemberStore: db.groupMembers, accountStore: db.account, chatDeletes: db.chatDeleteOutbox,
      transaction: GRDBTransactionRunner(database: db.database), wire: wire,
      devices: db.devices, removePacked: { _ in },
      clock: ManualClock(wallMillis: Self.now), log: RecordingLogSink().log(.chat))
    repository.setSyncRecorder(sync)
    try await db.listDevices(Self.peer, [Self.phone])
  }

  private func givenChat() async throws {
    try await db.insert(
      conversationRecord(
        id: "chat-1",
        participants: [
          participant(Self.ours, "Me", isCurrentUser: true, role: .owner),
          participant(Self.peer, "Ana", isCurrentUser: false),
        ], timestamp: 1_000))
  }

  private func givenChatDelete() async throws {
    try await db.chatDeleteOutbox.enqueue(
      ChatDeleteOutboxRecord(ourDid: Self.ours, peerDid: Self.peer, queuedAt: Self.now))
  }

  @Test("a chat's control rows are owed to the peer and to each linked device of it")
  func partyHasTheDevices() async throws {
    try await givenChat()

    _ = try await repository.setChatTimer(conversationId: "chat-1", secs: 3_600)

    let owed = try await MessageControlOutboxStore(database: db.database).getAll()
      .map(\.recipientDid).sorted()
    #expect(owed == [Self.peer, Self.phone].sorted())
  }

  @Test("a chat-delete goes to the peer and each device of it, and ends the row when all took it")
  func chatDeleteReachesEveryDevice() async throws {
    try await givenChatDelete()

    let summary = try await repository.flush()

    #expect(wire.sent.map(\.to) == [Self.peer, Self.phone])
    #expect(wire.sent.allSatisfy { $0.from == Self.ours })
    #expect(summary.sent == 2)
    #expect(try await db.chatDeleteOutbox.getAll().isEmpty)
  }

  @Test("a device with no session yet keeps the row; the one that took it is not sent it again")
  func chatDeleteWaitsForTheDevice() async throws {
    try await givenChatDelete()
    wire.onSend { [wire] in wire.answer(.noSession) }

    _ = try await repository.flush()
    #expect(wire.sent.map(\.to) == [Self.peer, Self.phone])
    #expect(try await db.chatDeleteOutbox.getAll().count == 1)

    wire.reset()
    wire.answer(.acked)
    _ = try await repository.flush()

    #expect(wire.sent.map(\.to) == [Self.phone])
    #expect(try await db.chatDeleteOutbox.getAll().isEmpty)
  }

  @Test("only the pass at connect sends what is owed to the account's other devices")
  func syncLeavesAtConnectOnly() async throws {
    _ = try await repository.flush()
    #expect(sync.calls.isEmpty)

    _ = try await repository.flushAtConnect()
    #expect(sync.calls == ["flush"])
  }

  @Test("a chat-delete for a peer with no linked device is the one frame it was")
  func chatDeleteWithoutDevices() async throws {
    try await db.chatDeleteOutbox.enqueue(
      ChatDeleteOutboxRecord(ourDid: Self.ours, peerDid: "did:peer:2.EzLone", queuedAt: Self.now))

    _ = try await repository.flush()

    #expect(wire.sent.map(\.to) == ["did:peer:2.EzLone"])
  }

  @Test("a new display name is told to the other devices once, and the same name again is not")
  func nameIsTold() async throws {
    try await db.account.setDisplayName("Old")

    #expect(try await repository.setDisplayName("New"))
    #expect(try await repository.setDisplayName("New"))

    #expect(sync.calls == ["settings New -"])
  }
}
