import Foundation
import GRDB
import NyxDomain
import NyxPersistence
import NyxProtocol
import NyxTestSupport
import Testing
import os

@testable import NyxData
@testable import NyxFoundation
@testable import NyxPersistence

/// `SyncOutbox`: what the person does here is queued for each other device of the account, and goes
/// on the link pair.
@Suite(.timeLimit(.minutes(1)))
struct SyncOutboxTests {
  private static let conversation = "did:peer:2.chat"
  private static let inner =
    #"{"id":"m1","type":"https://didcomm.org/basicmessage/2.0/message","body":{"content":"hi"},"created_time":5}"#

  private let storage: TestDatabase
  private let wire = ScriptedControlWire()
  private let store: SyncStore
  private let outbox: SyncOutbox

  init() throws {
    storage = try TestDatabase()
    store = SyncStore(database: storage.database)
    outbox = SyncOutbox(
      store: store, devices: storage.deviceStore, conversations: storage.conversations,
      contacts: ContactStore(database: storage.database), wire: wire, draw: { $0.lowerBound },
      clock: ManualClock(wallMillis: 1_000))
  }

  private func seedChat() async throws {
    try await storage.conversations.insertConversation(
      ConversationRecord(
        id: Self.conversation, displayName: "Ana", participants: "[]", unreadCount: 0,
        isPinned: false, timestamp: 1, type: "DIRECT", status: "ACTIVE", orgId: nil, logoUrl: nil))
  }

  private func link(_ id: String, main: Bool = false) async throws {
    try await storage.deviceStore.putOwnDevice(
      OwnDeviceRecord(
        id: id, name: id, platform: "ios", main: main, linkOurDid: "our-\(id)",
        linkPeerDid: "peer-\(id)"))
  }

  @Test("a pass drops the times kept for the ring key of a group that is gone")
  func ringKeyTimesGoAtAPass() async throws {
    try await link("d2")
    try await storage.database.write { db in
      try db.execute(sql: "INSERT INTO sync_revs (key, rev) VALUES ('ring-key:gone', 1)")
    }

    await outbox.flush()

    let kept = try await storage.database.read { db in
      try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM sync_revs WHERE key = 'ring-key:gone'")
    }
    #expect(kept == 0)
  }

  @Test("two marks at once leave one queued read, which names the messages of both")
  func readsMarkedTogether() async throws {
    try await seedChat()
    try await link("d2")
    let outbox = SyncOutbox(
      store: store, devices: storage.deviceStore, conversations: storage.conversations,
      contacts: ContactStore(database: storage.database), wire: wire, draw: { $0.lowerBound },
      clock: ManualClock(wallMillis: 1_000), sleeper: TestClock())
    let lookup =
      "SELECT * FROM sync_outbox WHERE device_id = :device AND kind = :kind "
      + "AND conversation_id IS :conversation ORDER BY id LIMIT 1"
    let marks = OSAllocatedUnfairLock(initialState: [Task<Void, Never>]())

    // The writer is held while both look for the queued read, where they look ahead of writing
    try await GRDBTransactionRunner(database: storage.database)({
      for (until, id) in [(Int64(10), "first"), (20, "second")] {
        let mark = Task.detached {
          await outbox.read(conversationId: Self.conversation, until: until, wireIds: [id])
        }
        marks.withLock { $0.append(mark) }
      }
      _ = await waitUntil(timeout: .milliseconds(500)) { storage.statements.count(lookup) >= 2 }
    })
    for mark in marks.withLock({ $0 }) { await mark.value }

    let queued = try await store.pending(deviceId: "d2")
    #expect(queued.count == 1)
    let body = try #require(queued.first?.body)
    #expect(body.contains("first") && body.contains("second"))
  }

  @Test("a change made while an earlier one is being queued is the one that waits, under its rev")
  func quickChanges() async throws {
    try await seedChat()
    try await link("d2")
    let routes = HeldRoutes()
    let outbox = SyncOutbox(
      store: store, devices: storage.deviceStore, conversations: storage.conversations,
      contacts: ContactStore(database: storage.database), wire: wire, draw: { $0.lowerBound },
      routes: routes, clock: ManualClock(wallMillis: 1_000), sleeper: TestClock())

    let first = Task { await outbox.conversationChanged(Self.conversation) }
    #expect(await waitUntil { routes.isHeld })
    try await storage.conversations.setPinned(ids: [Self.conversation], pinned: true)
    let secondEnded = OSAllocatedUnfairLock(initialState: false)
    let second = Task {
      await outbox.conversationChanged(Self.conversation)
      secondEnded.withLock { $0 = true }
    }
    // The second has either waited for its turn or overtaken the first
    #expect(
      await waitUntil { secondEnded.withLock { $0 } || outbox.numbering.waiterCount == 1 })
    routes.release()
    await first.value
    await second.value

    let row = try #require(try await store.pending(deviceId: "d2").first)
    guard case .conv(let state)? = SyncItem.decode(try JSONObject(parsing: row.body)) else {
      Issue.record("No conv item is queued")
      return
    }
    #expect(state.pinned)
    #expect(try await store.rev("conv:\(Self.conversation)") == state.rev)
  }

  @Test("a rename told after a later one queues the name in force")
  func lateRename() async throws {
    try await link("d2")
    try await AccountStore(database: storage.database).setDisplayName("Later")

    await outbox.settingsChanged(name: "Earlier", level: nil)

    #expect(try await queuedName() == "Later")
  }

  @Test("a name from another device waits for a save being queued, and rewrites it")
  func remoteName() async throws {
    try await link("d2")
    let account = AccountStore(database: storage.database)
    try await account.setDisplayName("Ours")
    let routes = HeldRoutes()
    let outbox = SyncOutbox(
      store: store, devices: storage.deviceStore, conversations: storage.conversations,
      contacts: ContactStore(database: storage.database), wire: wire, draw: { $0.lowerBound },
      routes: routes, clock: ManualClock(wallMillis: 1_000), sleeper: TestClock())

    let ours = Task { await outbox.settingsChanged(name: "Ours", level: nil) }
    #expect(await waitUntil { routes.isHeld })
    let taken = OSAllocatedUnfairLock(initialState: false)
    let transaction = GRDBTransactionRunner(database: storage.database)
    let theirs = Task {
      try await outbox.takeName("Theirs", in: transaction) {
        try await account.setDisplayName("Theirs")
        return true
      }
      taken.withLock { $0 = true }
    }
    #expect(await waitUntil { taken.withLock { $0 } || outbox.numbering.waiterCount == 1 })
    routes.release()
    await ours.value
    try await theirs.value

    #expect(try await queuedName() == "Theirs")
  }

  @Test(
    "a linked device is told that reports are kept, in every settings item, and a main one is not",
    arguments: [false, true])
  func holdsUnmoved(toMain: Bool) async throws {
    try await link("d2", main: toMain)

    await outbox.settingsChanged(name: "Ana", level: nil)

    let row = try #require(try await store.pending(deviceId: "d2").first)
    #expect(row.body.contains("holds_unmoved") == !toMain)
    #expect(
      await outbox.queueFor(
        deviceId: "d2", items: [.settings(SyncSettingsState(rev: 9, name: "Bo"))], send: .later))
    let queued = try await store.pending(deviceId: "d2")
    #expect(queued.allSatisfy { $0.body.contains("holds_unmoved") == !toMain })
  }

  private func queuedName() async throws -> String? {
    let row = try #require(try await store.pending(deviceId: "d2").first)
    guard case .settings(let state)? = SyncItem.decode(try JSONObject(parsing: row.body)) else {
      return nil
    }
    return state.name
  }

  @Test("a single device queues nothing and sends nothing")
  func singleDevice() async throws {
    try await seedChat()
    await outbox.sent(conversationId: Self.conversation, inner: Self.inner)
    await outbox.flush()

    #expect(try await store.devicesWaiting().isEmpty)
    #expect(wire.sent.isEmpty)
  }

  @Test("a sent message goes to the other device on its link pair as one sync frame")
  func sentGoesOut() async throws {
    try await seedChat()
    try await link("d2")
    await outbox.sent(conversationId: Self.conversation, inner: Self.inner)
    await outbox.flush()

    let frame = try #require(wire.sent.first)
    #expect(wire.sent.count == 1)
    #expect(frame.from == "our-d2" && frame.to == "peer-d2")
    #expect(frame.envelope.contains(#"navia\/1.0\/sync"#))
    #expect(try await store.pending(deviceId: "d2").isEmpty)
  }

  @Test("a sent message says when it left this device")
  func sentSaysWhenItLeft() async throws {
    try await seedChat()
    try await link("d2")
    await outbox.sent(conversationId: Self.conversation, inner: Self.inner, sentAt: 400)

    await outbox.flush()

    let frame = try #require(wire.sent.first)
    let item = SyncBody.decode(try JSONObject(parsing: frame.envelope).opt("body")).first
    guard case .sent(_, _, let sentAt)? = item else {
      Issue.record("not a sent item")
      return
    }
    #expect(sentAt == 400)
  }

  @Test("the main device alone queues the member list its members got")
  func rosterOfTheMainDevice() async throws {
    let envelope =
      #"{"id":"r1","type":"\#(DIDCommType.groupMembers.rawValue)","body":{"group_id":"g"}}"#
    try await link("d2")
    await outbox.rosterSent(groupId: "g", envelope: envelope)
    #expect(wire.sent.isEmpty, "called under a lock")
    #expect(try await store.pending(deviceId: "d2").count == 1)
    await outbox.flush()
    #expect(wire.sent.first?.envelope.contains("group-members") == true)

    try await link("d2", main: true)
    await outbox.rosterSent(groupId: "g", envelope: envelope)
    #expect(try await store.pending(deviceId: "d2").isEmpty)
  }

  private func seedNote() async throws {
    try await storage.conversations.insertConversation(
      ConversationMapper.toEntity(.noteToSelf(id: "note-1", updatedAt: 1)))
  }

  @Test("a note is queued under the note's sync id, whatever is done to it here")
  func noteSyncId() async throws {
    wire.answer(.unconfirmed)
    try await seedNote()
    try await link("d2")
    await outbox.sent(conversationId: "note-1", inner: Self.inner)
    await outbox.localDelete(conversationId: "note-1", wireIds: ["m1"])
    await outbox.read(conversationId: "note-1", until: 5, wireIds: [])
    await outbox.conversationChanged("note-1")

    let rows = try await store.pending(deviceId: "d2")
    #expect(rows.map(\.kind).sorted() == ["conv", "local-delete", "read", "sent"])
    #expect(rows.allSatisfy { $0.conversationId == Conversation.noteToSelfSyncId })
  }

  @Test("a note filed from another device is not queued back")
  func noteNotEchoed() async throws {
    try await seedNote()
    try await link("d2")
    await SyncOutbox.$applyingRemote.withValue(true) {
      await outbox.sent(conversationId: "note-1", inner: Self.inner)
    }

    #expect(try await store.pending(deviceId: "d2").isEmpty)
  }

  @Test("the same message is told once, however many times it settles")
  func sentOnce() async throws {
    try await seedChat()
    try await link("d2")
    await outbox.sent(conversationId: Self.conversation, inner: Self.inner)
    await outbox.sent(conversationId: Self.conversation, inner: Self.inner)

    #expect(try await store.pending(deviceId: "d2").count == 1)
  }

  @Test(
    "the main device alone passes on what another device did, with the id and time it came with")
  func heardActions() async throws {
    let heard = HeardAction(id: "g1", at: 500)
    try await link("d2")
    try await link("d3")
    try await outbox.groupLeft(groupId: Self.conversation, erase: true, heard: heard)

    #expect(wire.sent.isEmpty, "called in a transaction")
    for id in ["d2", "d3"] {
      let row = try #require(try await store.pending(deviceId: id).first)
      guard case .sent(_, let inner, _)? = SyncItem.decode(try JSONObject(parsing: row.body)) else {
        Issue.record("not a sent item")
        return
      }
      #expect(inner.optString("id", fallback: "") == "g1" && inner.optLong("created_time") == 500)
    }

    try await link("d2", main: true)
    try await outbox.memberRemoved(groupId: Self.conversation, memberDid: "m1", heard: heard)
    #expect(try await store.pending(deviceId: "d3").count == 1)
  }

  @Test("a read marker waits for the next frame, and a newer one replaces it")
  func readWaits() async throws {
    try await seedChat()
    try await link("d2")
    await outbox.read(conversationId: Self.conversation, until: 10, wireIds: [])
    await outbox.read(conversationId: Self.conversation, until: 20, wireIds: [])

    #expect(wire.sent.isEmpty)
    let rows = try await store.pending(deviceId: "d2")
    #expect(rows.count == 1)

    await outbox.flush()
    #expect(wire.sent.count == 1)
  }

  @Test("a read joined with a queued one has the later time and the ids of both")
  func readsJoin() async throws {
    try await seedChat()
    try await link("d2")
    func queued() async throws -> SyncItem? {
      let row = try #require(try await store.pending(deviceId: "d2").first)
      return SyncItem.decode(try JSONObject(parsing: row.body))
    }
    await outbox.read(conversationId: Self.conversation, until: 20, wireIds: ["a", "b"])
    await outbox.read(conversationId: Self.conversation, until: 10, wireIds: ["c", "a"])

    #expect(
      try await queued() == .read(conv: Self.conversation, until: 20, ids: ["c", "a", "b"]))

    // Nothing new to say: the item keeps its place and its bytes
    await outbox.read(conversationId: Self.conversation, until: 5, wireIds: ["b"])
    #expect(
      try await queued() == .read(conv: Self.conversation, until: 20, ids: ["c", "a", "b"]))
  }

  @Test("a mute, a delete for me and a setting wait for a frame of the person")
  func stateWaitsForAFrame() async throws {
    try await seedChat()
    try await link("d2")
    await outbox.conversationChanged(Self.conversation)
    await outbox.localDelete(conversationId: Self.conversation, wireIds: ["m1"])
    await outbox.settingsChanged(name: "Ana", level: nil)
    try await Task.sleep(for: .milliseconds(100))

    #expect(wire.sent.isEmpty)
    #expect(try await store.pending(deviceId: "d2").count == 3)

    outbox.frameWent(to: "did:peer:2.somebody")
    for _ in 0..<100 where wire.sent.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
    #expect(wire.sent.count == 1)
    #expect(try await store.pending(deviceId: "d2").isEmpty)
  }

  @Test("a linked device keeps the raise it tells; the main device keeps none")
  func raiseKept() async throws {
    let maximum = try #require(PrivacyLevel.allCases.firstIndex(of: .maximum))
    try await link("d2")
    await outbox.settingsChanged(name: nil, level: "maximum")
    #expect(try await storage.deviceStore.mainLevel() == nil)

    try await link("d2", main: true)
    await outbox.settingsChanged(name: nil, level: "maximum")
    #expect(try await storage.deviceStore.mainLevel() == maximum)
  }

  @Test("the main device keeps the level it told last; a linked one tells none as the main one")
  func sentLevelKept() async throws {
    let maximum = try #require(PrivacyLevel.allCases.firstIndex(of: .maximum))
    try await link("d2")
    await outbox.settingsChanged(name: "Ana", level: nil)
    #expect(try await storage.deviceStore.sentLevel() == nil)
    await outbox.settingsChanged(name: nil, level: "maximum")
    #expect(try await storage.deviceStore.sentLevel() == maximum)

    try await link("d2", main: true)
    let before = try await store.pending(deviceId: "d2").map(\.body)
    await outbox.tellLevel("standard")
    #expect(try await store.pending(deviceId: "d2").map(\.body) == before)
  }

  @Test("a level picked drops the raise left untaken; one said by itself does not")
  func pickDropsUntaken() async throws {
    // With no device linked too, or the raise would come back with the next one linked
    try await storage.deviceStore.noteUntakenLevel(2)
    await outbox.levelPicked()
    #expect(try await storage.deviceStore.untakenLevel() == nil)

    try await link("d2")
    try await storage.deviceStore.noteUntakenLevel(2)
    await outbox.tellLevel("standard")
    await outbox.settingsChanged(name: "Ana", level: nil)

    #expect(try await storage.deviceStore.untakenLevel() == 2)
  }

  @Test("a message relayed for a stale sender waits for a frame as well")
  func relayWaits() async throws {
    try await seedChat()
    try await link("d2")
    try await outbox.relay(
      conversationId: Self.conversation, from: "did:peer:2.Ezpeer", receivedAt: 3,
      inner: try JSONObject(parsing: Self.inner), to: try await storage.deviceStore.ownDevices())
    try await Task.sleep(for: .milliseconds(100))

    #expect(wire.sent.isEmpty)
    #expect(try await store.pending(deviceId: "d2").count == 1)
  }

  @Test("what a sync item applied here changed is not told back")
  func noEcho() async throws {
    try await seedChat()
    try await link("d2")
    await SyncOutbox.$applyingRemote.withValue(true) {
      await outbox.sent(conversationId: Self.conversation, inner: Self.inner)
      await outbox.read(conversationId: Self.conversation, until: 10, wireIds: [])
      await outbox.localDelete(conversationId: Self.conversation, wireIds: ["m1"])
    }

    #expect(try await store.pending(deviceId: "d2").isEmpty)
  }

  @Test("a frame to the link peer does not start another pass")
  func noRecursion() async throws {
    try await seedChat()
    try await link("d2")
    await outbox.read(conversationId: Self.conversation, until: 10, wireIds: [])
    outbox.frameWent(to: "peer-d2")

    #expect(wire.sent.isEmpty)
  }

  @Test("a held frame stays queued")
  func heldStays() async throws {
    try await seedChat()
    try await link("d2")
    wire.answer(.held)
    await outbox.sent(conversationId: Self.conversation, inner: Self.inner)
    await outbox.flush()

    #expect(try await store.pending(deviceId: "d2").count == 1)
  }
}

/// The link pair's routes, which keep the first that asks for the level waiting until released.
private final class HeldRoutes: SyncRoutes {
  private let state = OSAllocatedUnfairLock(
    initialState: (asked: 0, held: CheckedContinuation<Void, Never>?.none))
  private let linkPair = LinkPairSyncRoutes()

  var isHeld: Bool { state.withLock { $0.held != nil } }

  func release() { state.withLock { $0.held }?.resume() }

  func perConversation() async -> Bool {
    let isFirst = state.withLock {
      $0.asked += 1
      return $0.asked == 1
    }
    if isFirst {
      await withCheckedContinuation { held in state.withLock { $0.held = held } }
    }
    return false
  }

  func pair(of device: OwnDeviceRecord, conversationId: String) async throws -> (
    our: String, peer: String
  )? { nil }

  func conversation(from: String, to: String) async throws -> String? { nil }

  func conversation(ofPeer peerDid: String) async -> String? { nil }

  func isMailbox(_ ourDid: String) async -> Bool { false }

  func isIsolated(_ ourDid: String) async -> Bool { await linkPair.isIsolated(ourDid) }

  func isolatedDid(ofConversation conversationId: String) async throws -> String? { nil }
}
