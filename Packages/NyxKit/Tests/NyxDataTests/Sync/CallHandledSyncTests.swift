import Foundation
import NyxDomain
import NyxFoundation
import NyxPersistence
import NyxProtocol
import NyxTestSupport
import Testing
import os

@testable import NyxData
@testable import NyxPersistence

/// A call turned down or joined on one device, told to the others: what leaves, when nothing does,
/// and who is heard.
@Suite(.timeLimit(.minutes(1)))
struct CallHandledSyncTests {
  private static let chat = "did:peer:2.EzPeer"
  private static let group = "g1"
  private static let ours = "did:peer:2.EzOurs"
  private static let peer = "did:peer:2.EzPeer"

  private let db: TestDatabase
  private let wire = ScriptedControlWire()
  private let store: SyncStore
  private let outbox: SyncOutbox
  private let applier: SyncApplier
  private let heard = OSAllocatedUnfairLock<[String]>(initialState: [])
  private let usesTor = OSAllocatedUnfairLock(initialState: false)
  private let isSettled = OSAllocatedUnfairLock(initialState: true)

  init() async throws {
    db = try TestDatabase()
    store = SyncStore(database: db.database)
    let clock = ManualClock(wallMillis: 10_000)
    let transaction = GRDBTransactionRunner(database: db.database)
    let control = MessageControlRepositoryImpl(
      messageStore: db.messages, conversationStore: db.conversations,
      groupPendingFrameStore: GroupPendingFrameStore(database: db.database),
      contactStore: db.contacts, groupMemberStore: db.groupMembers, transaction: transaction,
      clock: clock)
    let deletion = MessageDeletionRepositoryImpl(
      messageStore: db.messages, attachmentStore: db.attachments,
      conversationStore: db.conversations, groupMemberStore: db.groupMembers,
      outboxStore: MessageControlOutboxStore(database: db.database),
      outgoingAttachments: FakeOutgoingAttachments(), transaction: transaction, clock: clock,
      waitsForOwnDid: { _ in false }, deleteFiles: { _ in }, clearDecrypted: {},
      removePacked: { _ in }, deleteBlobs: { _ in },
      log: RecordingLogSink().log(.persistence))
    let tor = usesTor
    let settled = isSettled
    outbox = SyncOutbox(
      store: store, devices: db.deviceStore, conversations: db.conversations,
      contacts: db.contacts, wire: wire, draw: { $0.lowerBound }, clock: clock
    )
    .sendingCallWords(
      CallWordGate(
        usesTor: { tor.withLock { $0 } }, isStandardSettled: { settled.withLock { $0 } },
        isMailbox: { $0 == "did:mailbox" }))
    let relay = StaleListRelay(
      devices: db.deviceStore, conversations: db.conversations, groupMembers: db.groupMembers,
      outbox: outbox, oweList: { _, _, _ in }, release: { _, _ in true }, clock: clock)
    let heard = heard
    applier = SyncApplier(
      store: store, devices: db.deviceStore, conversations: db.conversations,
      messages: db.messages, contacts: db.contacts, groupMembers: db.groupMembers,
      transaction: transaction, control: control, deletion: deletion,
      effects: SyncEffects(
        readvertise: { _ in }, inbound: { _ in heard.withLock { $0.append("inbound") } },
        applySettings: { _, _ in }, tellLevel: {}, mainLevelMoved: {}, quietNotice: { _ in },
        callHandled: { conv, word in
          heard.withLock { $0.append("\(conv) \(word.callId) \(word.how.rawValue)") }
        },
        passOnCallWord: { _, conv, ourDid, device in
          heard.withLock { $0.append("pass on \(conv) \(ourDid) \(device)") }
        }),
      relay: relay, clock: clock)
    try await db.insert(
      conversationRecord(
        id: Self.chat,
        participants: [
          participant(Self.ours, "Me", isCurrentUser: true, role: .owner),
          participant(Self.peer, "Ana", isCurrentUser: false),
        ]))
  }

  private func link(_ id: String, main: Bool = false) async throws {
    try await db.deviceStore.putOwnDevice(
      OwnDeviceRecord(
        id: id, name: id, platform: "ios", main: main, linkOurDid: "our-\(id)",
        linkPeerDid: "peer-\(id)"))
  }

  private func tell(
    _ word: CallHandledBody = CallHandledBody(callId: "call-1", how: .declined),
    ourDid: String = ours, ageMs: Int64 = 1_000
  ) async {
    await outbox.callHandled(word, conversationId: Self.chat, ourDid: ourDid, ageMs: ageMs)
  }

  private var sentWords: [(to: String, inner: JSONObject)] {
    wire.sent.flatMap { frame -> [(String, JSONObject)] in
      let body = (try? JSONObject(parsing: frame.envelope))?.opt("body")
      return SyncBody.decode(body).compactMap {
        guard case .sent(_, let inner, _) = $0 else { return nil }
        return (frame.to, inner)
      }
    }
  }

  @Test("a decline and a join each go to every other device, with the body both apps read")
  func goesToTheOtherDevices() async throws {
    try await link("d2")
    try await link("d3")

    await tell()
    await tell(CallHandledBody(groupId: Self.group, callId: "call-2", how: .joined))

    let words = sentWords
    #expect(words.map(\.to).sorted() == ["peer-d2", "peer-d2", "peer-d3", "peer-d3"])
    #expect(
      words.allSatisfy {
        $0.inner.optString("type") == "https://didcomm.org/navia/1.0/gcall-handled"
      })
    let bodies = try words.filter { $0.to == "peer-d2" }.map {
      try JSONObject(parsing: $0.inner.optString("body"))
    }
    #expect(
      bodies == [
        try JSONObject(parsing: #"{"call_id":"call-1","how":"declined"}"#),
        try JSONObject(parsing: #"{"group_id":"g1","call_id":"call-2","how":"joined"}"#),
      ])
    #expect(try await store.devicesWaiting().isEmpty)
  }

  /// One state in which a word does, or does not, leave.
  struct Gate: Sendable, CustomTestStringConvertible {
    let testDescription: String
    var linked = true
    var tor = false
    var ourDid = CallHandledSyncTests.ours
    var ageMs: Int64 = 45_000
    var leaves = false
  }

  @Test(
    "nothing is queued for a single device, a call too old, a level with Tor or a mailbox",
    arguments: [
      Gate(testDescription: "45 s old", leaves: true),
      Gate(testDescription: "46 s old", ageMs: 46_000),
      Gate(testDescription: "one device", linked: false),
      Gate(testDescription: "Tor", tor: true),
      Gate(testDescription: "a mailbox", ourDid: "did:mailbox"),
    ])
  func gates(_ gate: Gate) async throws {
    if gate.linked { try await link("d2") }
    usesTor.withLock { $0 = gate.tor }
    wire.answer(.held)

    await tell(ourDid: gate.ourDid, ageMs: gate.ageMs)
    #expect(try await store.pending(deviceId: "d2").count == (gate.leaves ? 1 : 0))

    // The connection comes up again: what was never queued cannot follow it
    wire.reset()
    wire.answer(.acked)
    await outbox.flush()
    #expect(sentWords.count == (gate.leaves ? 1 : 0))
  }

  @Test("a word that waited for a connection does not leave once Tor is in use")
  func droppedUnderTor() async throws {
    try await link("d2")
    wire.answer(.held)
    await tell()
    await outbox.read(conversationId: Self.chat, until: 5, wireIds: [])

    usesTor.withLock { $0 = true }
    wire.reset()
    wire.answer(.acked)
    await outbox.flush()

    #expect(sentWords.isEmpty)
    #expect(wire.sent.count == 1, "the rest of the queue still goes")
    #expect(try await store.pending(deviceId: "d2").isEmpty)
  }

  @Test("every pass under Tor drops the word, one queued since the pass before included")
  func droppedAtEveryPass() async throws {
    try await link("d2")
    usesTor.withLock { $0 = true }
    await outbox.flush()

    usesTor.withLock { $0 = false }
    wire.answer(.held)
    await tell()
    usesTor.withLock { $0 = true }
    wire.reset()
    wire.answer(.acked)
    await outbox.flush()

    #expect(wire.sent.isEmpty)
    #expect(try await store.pending(deviceId: "d2").isEmpty)
  }

  @Test("a pass that cannot drop the word sends nothing")
  func nothingGoesPastAFailedDrop() async throws {
    try await link("d2")
    wire.answer(.held)
    await tell()
    await outbox.read(conversationId: Self.chat, until: 5, wireIds: [])
    try await db.database.write {
      try $0.execute(
        sql: "CREATE TRIGGER keep BEFORE DELETE ON sync_outbox BEGIN SELECT RAISE(ABORT, 'x'); END")
    }

    usesTor.withLock { $0 = true }
    wire.reset()
    wire.answer(.acked)
    await outbox.flush()

    #expect(wire.sent.isEmpty)
  }

  @Test("the main device passes a linked device's word to its other linked devices alone")
  func passedOn() async throws {
    try await link("d2")
    try await link("d3")
    let inner = SyncInner.inner(
      id: "w1", type: DIDCommType.gcallHandled.rawValue,
      body: #"{"call_id":"call-1","how":"declined"}"#, createdTime: 1)

    await outbox.passOnCallWord(inner, conversationId: Self.chat, ourDid: Self.ours, except: "d2")
    #expect(await eventually { sentWords.map(\.to) == ["peer-d3"] })

    wire.reset()
    usesTor.withLock { $0 = true }
    await outbox.passOnCallWord(inner, conversationId: Self.chat, ourDid: Self.ours, except: "d2")
    #expect(wire.sent.isEmpty)
  }

  private func eventually(_ condition: () -> Bool) async -> Bool {
    for _ in 0..<200 {
      if condition() { return true }
      try? await Task.sleep(for: .milliseconds(10))
    }
    return false
  }

  @Test("no word is queued while the level changes or waits to")
  func levelChanging() async throws {
    try await link("d2")
    try await link("d3")
    isSettled.withLock { $0 = false }
    let inner = SyncInner.inner(
      id: "w1", type: DIDCommType.gcallHandled.rawValue,
      body: #"{"call_id":"call-1","how":"declined"}"#, createdTime: 1)

    await tell()
    await outbox.passOnCallWord(inner, conversationId: Self.chat, ourDid: Self.ours, except: "d2")

    #expect(wire.sent.isEmpty)
    #expect(try await store.devicesWaiting().isEmpty)
  }

  @Test("passing a word on does not wait for it to be sent, and keeps the order")
  func passedOnApart() async throws {
    try await link("d2")
    try await link("d3")
    let (gate, open) = AsyncStream.makeStream(of: Void.self)
    wire.onSend { for await _ in gate {} }
    let inners = ["w1", "w2"].map {
      SyncInner.inner(
        id: $0, type: DIDCommType.gcallHandled.rawValue,
        body: #"{"call_id":"call-1","how":"declined"}"#, createdTime: 1)
    }
    let passed = OSAllocatedUnfairLock(initialState: false)
    let passing = Task { [outbox] in
      for inner in inners {
        await outbox.passOnCallWord(
          inner, conversationId: Self.chat, ourDid: Self.ours, except: "d2")
      }
      passed.withLock { $0 = true }
    }

    #expect(await eventually { passed.withLock { $0 } })

    open.finish()
    await passing.value
    #expect(await eventually { sentWords.count == 2 })
    #expect(sentWords.map { $0.inner.optString("id") } == ["w1", "w2"])
  }

  private func word(_ body: String, conv: String = chat) -> SyncItem {
    .sent(
      conv: conv,
      inner: SyncInner.inner(
        id: "w1", type: DIDCommType.gcallHandled.rawValue, body: body, createdTime: 1))
  }

  private func apply(_ item: SyncItem, from: String) async throws {
    try await applier.applySync(
      messageJson: SyncBody.frameOf([item], from: from, to: "our-d2"))
  }

  @Test("a word is read from a device of ours alone, never from a peer")
  func readFromOurDevicesOnly() async throws {
    try await link("d2", main: true)
    let item = word(#"{"call_id":"call-1","how":"declined"}"#)

    try await apply(item, from: Self.peer)
    #expect(heard.withLock { $0 }.isEmpty)

    try await apply(item, from: "peer-d2")
    #expect(heard.withLock { $0 } == ["\(Self.chat) call-1 declined"])
    // Nor does one a peer's message is relayed in reach the handlers
    #expect(!SyncInner.relayed.contains(DIDCommType.gcallHandled.rawValue))
  }

  @Test("a linked device's word is passed on; one that does not fit its chat is dropped")
  func fromALinkedDevice() async throws {
    try await link("d2")

    try await apply(word(#"{"group_id":"g1","call_id":"c","how":"joined"}"#), from: "peer-d2")
    try await apply(word(#"{"call_id":"c","how":"later"}"#), from: "peer-d2")
    try await apply(word(#"{"call_id":"c","how":"declined"}"#, conv: "nobody"), from: "peer-d2")
    #expect(heard.withLock { $0 }.isEmpty)

    try await apply(word(#"{"call_id":"c","how":"declined"}"#), from: "peer-d2")
    #expect(
      heard.withLock { $0 } == [
        "\(Self.chat) c declined", "pass on \(Self.chat) \(Self.ours) d2",
      ])
  }
}
