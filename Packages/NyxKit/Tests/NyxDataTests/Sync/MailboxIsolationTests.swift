import Foundation
import NyxDomain
import NyxFoundation
import NyxPersistence
import NyxProtocol
import NyxTestSupport
import Testing
import os

@testable import NyxData

/// At Maximum what a chat owes leaves on its mailbox behind a frame of that chat, once its own link
/// is up, or for what the person does in it, and on no other occasion.
@Suite(.timeLimit(.minutes(1)))
struct MailboxIsolationTests {
  private static let ours1 = "did:mb:ours1"
  private static let ours2 = "did:mb:ours2"
  private static let peer1 = "did:peer:2.EzPeer1"
  private static let peer2 = "did:peer:2.EzPeer2"
  private static let link = "did:mb:link"
  private static let start: Int64 = 10_000

  /// The wire of the mailbox links: a send into a link that is down is held, and brings it up
  /// unless the sender said it must not.
  private final class MailboxWire: ControlWire {
    private struct State {
      var down: Set<String> = []
      var sent: [String] = []
      var dialled: [String] = []
    }
    private let state = OSAllocatedUnfairLock(initialState: State())

    var sent: [String] { state.withLock { $0.sent } }
    var dialled: [String] { state.withLock { $0.dialled } }
    func down(_ dids: String...) { state.withLock { $0.down = Set(dids) } }

    func send(envelope: String, from: String, to: String) async throws -> WireResult {
      let mayDial = !NoMailboxDial.active
      return state.withLock { state in
        if state.down.contains(from) {
          if mayDial { state.dialled.append(from) }
          return .held
        }
        state.sent.append(from)
        return .acked
      }
    }
  }

  private struct Routes: SyncRoutes {
    var maximum = true
    var chats = ["c1": MailboxIsolationTests.ours1, "c2": MailboxIsolationTests.ours2]
    var peers = [MailboxIsolationTests.peer1: "c1", MailboxIsolationTests.peer2: "c2"]

    func perConversation() async -> Bool { maximum }
    func isIsolated(_ ourDid: String) async -> Bool { maximum && ourDid.hasPrefix("did:mb:") }
    func isMailbox(_ ourDid: String) async -> Bool { ourDid.hasPrefix("did:mb:") }
    func isolatedDid(ofConversation conversationId: String) async throws -> String? {
      maximum ? chats[conversationId] : nil
    }
    func pair(of device: OwnDeviceRecord, conversationId: String) async throws -> (
      our: String, peer: String
    )? { chats[conversationId].map { ($0, "did:peer:device") } }
    func conversation(from: String, to: String) async throws -> String? { nil }
    func conversation(ofPeer peerDid: String) async -> String? { peers[peerDid] }
  }

  private let db: TestDatabase
  private let wire = MailboxWire()
  private let clock = ManualClock(wallMillis: MailboxIsolationTests.start)
  private let store: SyncStore
  private let rows: MessageControlOutboxStore

  init() throws {
    db = try TestDatabase()
    store = SyncStore(database: db.database)
    rows = MessageControlOutboxStore(database: db.database)
  }

  /// Both outboxes over two chats that each owe their peer the timer and our device a read mark.
  private func owing(_ routes: Routes = Routes()) async throws -> (
    control: ControlOutboxRepositoryImpl, sync: SyncOutbox
  ) {
    let sync = SyncOutbox(
      store: store, devices: db.deviceStore, conversations: db.conversations,
      contacts: db.contacts, wire: wire, draw: { $0.lowerBound }, routes: routes, clock: clock)
    let control = ControlOutboxRepositoryImpl(
      conversationStore: db.conversations, messageStore: db.messages, outboxStore: rows,
      groupMemberStore: db.groupMembers, accountStore: db.account, chatDeletes: db.chatDeleteOutbox,
      transaction: GRDBTransactionRunner(database: db.database), wire: wire, isolated: routes,
      removePacked: { _ in }, clock: clock, log: RecordingLogSink().log(.chat))
    control.setSyncRecorder(sync)
    try await db.deviceStore.putOwnDevice(
      OwnDeviceRecord(
        id: "d1", name: "Laptop", platform: "ios", main: false, linkOurDid: Self.link,
        linkPeerDid: "did:peer:laptop"))
    for (id, ours, peer) in [("c1", Self.ours1, Self.peer1), ("c2", Self.ours2, Self.peer2)] {
      try await db.insert(
        conversationRecord(
          id: id,
          participants: [
            participant(ours, "Me", isCurrentUser: true),
            participant(peer, "Ana", isCurrentUser: false),
          ]))
      _ = try await db.conversations.updateDisappear(
        conversationId: id, secs: 60, rev: 1, expectedSecs: 0, expectedRev: 0)
      try await control.owePeerTimer(ourDid: ours, peerDid: peer)
      await sync.read(conversationId: id, until: 5, wireIds: [])
    }
    return (control, sync)
  }

  private func owedChats() async throws -> [String] {
    try await rows.getAll().map(\.conversationId).sorted()
  }

  private func unsynced() async throws -> [String] {
    try await store.pending(deviceId: "d1").compactMap(\.conversationId).sorted()
  }

  /// The chats with sync rows left, once the passes a send started in the background are done:
  /// waits for them to be `expected`.
  private func unsynced(after expected: [String]) async throws -> [String] {
    for _ in 0..<200 where try await unsynced() != expected {
      try await Task.sleep(for: .milliseconds(10))
    }
    return try await unsynced()
  }

  /// Waits for what a send starts in the background, and a moment longer for what it must not.
  private func settled(_ done: () -> Bool = { false }) async {
    for _ in 0..<200 where !done() { try? await Task.sleep(for: .milliseconds(10)) }
  }

  @Test("the pass of a main connection, or of a new session, writes to no chat mailbox")
  func connectWritesToNone() async throws {
    let (control, _) = try await owing()
    wire.down(Self.ours1, Self.ours2)

    _ = try await control.flushAtConnect()
    _ = try await control.flush()

    #expect(wire.sent.isEmpty)
    #expect(wire.dialled.isEmpty)
    #expect(try await owedChats() == ["c1", "c2"])
    #expect(try await unsynced() == ["c1", "c2"])
  }

  @Test("a frame of one chat releases what that chat owes, and nothing of another")
  func aFrameReleasesItsChat() async throws {
    let (control, sync) = try await owing()

    _ = try await control.releaseBehind(Self.peer1)
    sync.frameWent(to: Self.peer1)
    await settled { wire.sent.count >= 2 }
    try await Task.sleep(for: .milliseconds(100))

    #expect(Set(wire.sent) == [Self.ours1])
    #expect(try await owedChats() == ["c2"])
    #expect(try await unsynced() == ["c2"])
  }

  @Test(
    "a link that authenticates sends what its chat had queued by then, and nothing queued later")
  func linkUpSendsWhatWasQueued() async throws {
    let (control, sync) = try await owing()
    wire.down(Self.ours1)

    _ = try await control.flush(from: Self.ours2, authenticatedAt: Self.start)

    #expect(Set(wire.sent) == [Self.ours2])
    #expect(try await owedChats() == ["c1"])
    #expect(try await unsynced(after: ["c1"]) == ["c1"])

    clock.advance(by: .seconds(1))
    try await control.owePeerTimer(ourDid: Self.ours2, peerDid: Self.peer2)
    await sync.read(conversationId: "c2", until: 9, wireIds: [])
    let before = wire.sent.count
    _ = try await control.flush(from: Self.ours2, authenticatedAt: Self.start)
    _ = try await control.flush()

    #expect(wire.sent.count == before)
    #expect(wire.dialled.isEmpty)
    #expect(try await owedChats() == ["c1", "c2"])
    #expect(try await unsynced() == ["c1", "c2"])
  }

  @Test("a send into a link that is down is held without bringing it up, and the pass goes on")
  func aLinkThatIsDownHoldsItsChatOnly() async throws {
    let (control, sync) = try await owing()
    wire.down(Self.ours1)

    control.release(Self.peer1)
    _ = try await control.releaseBehind(Self.peer2)
    sync.frameWent(to: Self.peer1)
    try await Task.sleep(for: .milliseconds(100))

    #expect(Set(wire.sent) == [Self.ours2])
    #expect(wire.dialled.isEmpty)
    #expect(try await owedChats() == ["c1"])
    #expect(try await unsynced().contains("c1"))
  }

  @Test("what the person does in a chat goes at once and may bring its link up, and no other")
  func aPersonsActionDials() async throws {
    let (control, _) = try await owing()
    wire.down(Self.ours1, Self.ours2)

    _ = try await control.setChatTimer(conversationId: "c1", secs: 120)
    _ = try await control.flush()

    #expect(Set(wire.dialled) == [Self.ours1])
    #expect(wire.sent.isEmpty)

    // The action was one trigger: the next pass of a connection brings nothing up
    _ = try await control.flush()
    #expect(wire.dialled.count == 1)
  }

  @Test("below Maximum the pass of a connection sends everything")
  func belowMaximumSendsAll() async throws {
    let (control, _) = try await owing(Routes(maximum: false))

    _ = try await control.flushAtConnect()

    #expect(wire.sent.filter { $0 == Self.ours1 }.count == 1)
    #expect(wire.sent.filter { $0 == Self.ours2 }.count == 1)
    #expect(try await owedChats().isEmpty)
    #expect(try await unsynced(after: []).isEmpty)
    #expect(wire.sent.contains(Self.link))
  }
}
