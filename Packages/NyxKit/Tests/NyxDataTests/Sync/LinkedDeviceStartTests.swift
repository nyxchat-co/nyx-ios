import Foundation
import NyxDomain
import NyxFoundation
import NyxLogicTestSupport
import NyxNavia
import NyxPersistence
import NyxProtocol
import NyxTestSupport
import Testing
import os

@testable import NyxData

/// How a session with a linked device of a peer starts (navia's `docs/protocol.md`, 7.6): from the
/// spare bundle the device parked, with no `init`; the spare we park with a peer's root; a DID
/// rebind that reaches the devices that hold a session; and the main device's relay of what a stale
/// sender missed.
@Suite(.timeLimit(.minutes(2)))
struct LinkedDeviceStartTests {
  private static let bobRoot = "did:peer:2.EzBob"
  private static let phoneDid = "did:peer:2.EzBobPhone"
  let clock = ManualClock(wallMillis: 1_800_000_000_000)

  private func peers() throws -> (alice: RatchetPeer, phone: RatchetPeer) {
    (
      try RatchetPeer(did: "did:peer:2.EzAlice", clock: clock, seed: 1),
      try RatchetPeer(did: Self.phoneDid, clock: clock, seed: 3)
    )
  }

  private func sealer(for peer: RatchetPeer) -> RatchetSealer {
    RatchetSealer(
      service: { peer.service }, devices: { peer.storage.devices }, firstWriteHeld: { _ in false },
      introductions: nil, clock: clock)
  }

  /// The phone's identity key pinned at Alice, and its bundle parked with her as a spare.
  private func parkedSpare(_ alice: RatchetPeer, _ phone: RatchetPeer, pinned: Bool = true)
    async throws
  {
    let bundle = try await phone.service.mintBundle(ourDid: phone.did)
    if pinned {
      try await alice.storage.ratchet.putPeer(
        RatchetPeerRecord(
          ourDid: alice.did, peerDid: phone.did, peerIk: bundle.ik, lastInitTime: 0, initSentAt: 0))
    }
    try await alice.storage.deviceStore.putSpareIn(
      SpareInRecord(
        peerDid: phone.did, ourDid: alice.did, otk: Base64Url.encode(bundle.otk),
        kem: Base64Url.encode(bundle.kem), caps: Int64(bundle.caps), receivedAt: 1))
  }

  @Test("a device with a spare is reached from it: no init leaves, and the spare is spent")
  func spareStartsTheSession() async throws {
    let (alice, phone) = try peers()
    try await parkedSpare(alice, phone)

    let outer = try await sealer(for: alice).seal(
      RatchetOutbound(id: "m-1", type: RatchetPeer.chatType, body: "hello"), from: alice.did,
      to: phone.did)

    #expect(alice.initSender.all.isEmpty)
    #expect(try await alice.service.hasSession(ourDid: alice.did, peerDid: phone.did))
    let spent = try await alice.storage.deviceStore.takeSpareIn(
      peerDid: phone.did, ourDid: alice.did)
    #expect(spent == nil)
    let ct = try #require(RatchetWire.ct(ofOuterBody: outer.body))
    #expect(try await phone.receive(ct, from: alice).row?.messageId == "m-1")
  }

  @Test("a spare whose device has no pinned key is not used, and the peer is asked for a session")
  func spareWithoutPinnedKey() async throws {
    let (alice, phone) = try peers()
    try await parkedSpare(alice, phone, pinned: false)

    await #expect(throws: RatchetNoSessionError.self) {
      _ = try await sealer(for: alice).seal(
        RatchetOutbound(id: "m-1", type: RatchetPeer.chatType, body: "hello"), from: alice.did,
        to: phone.did)
    }

    #expect(alice.initSender.all.map(\.peerDid) == [phone.did])
  }

  // MARK: - SpareParker

  private func parker(_ alice: RatchetPeer) -> (SpareParker, MessageControlOutboxStore) {
    let outbox = ControlOutboxRepositoryImpl(
      conversationStore: alice.storage.conversations, messageStore: alice.storage.messages,
      outboxStore: MessageControlOutboxStore(database: alice.storage.database),
      groupMemberStore: alice.storage.groupMembers, accountStore: alice.storage.account,
      chatDeletes: alice.storage.chatDeleteOutbox,
      transaction: GRDBTransactionRunner(database: alice.storage.database),
      wire: ScriptedControlWire(), devices: alice.storage.devices, removePacked: { _ in },
      clock: clock, log: RecordingLogSink().log(.chat))
    return (
      SpareParker(
        store: alice.storage.deviceStore, ratchet: { alice.service }, outbox: { outbox },
        clock: clock),
      MessageControlOutboxStore(database: alice.storage.database)
    )
  }

  private func givenChat(_ alice: RatchetPeer) async throws {
    try await alice.storage.insert(
      conversationRecord(
        id: "chat-1",
        participants: [
          participant(alice.did, "Me", isCurrentUser: true, role: .owner),
          participant(Self.bobRoot, "Bob", isCurrentUser: false),
        ], timestamp: 1_000))
  }

  @Test("a first spare is parked with the root of a chat once, behind a quiet row")
  func parksOnce() async throws {
    let (alice, _) = try peers()
    try await givenChat(alice)
    let (parker, outbox) = parker(alice)

    try await parker.parkIfNone(ourDid: alice.did, peerDid: Self.bobRoot)
    let first = try #require(
      try await alice.storage.deviceStore.spareOut(ourDid: alice.did, peerDid: Self.bobRoot))
    try await parker.parkIfNone(ourDid: alice.did, peerDid: Self.bobRoot)

    let second = try await alice.storage.deviceStore.spareOut(
      ourDid: alice.did, peerDid: Self.bobRoot)
    #expect(second?.otk == first.otk)
    let rows = try await outbox.getAll()
    #expect(rows.map(\.kind) == [ControlOutboxKind.spare.rawValue])
    #expect(rows.map(\.recipientDid) == [Self.bobRoot])
  }

  @Test("no spare is parked with a device of a peer, nor for a chat nobody owes it in")
  func parksNothingElse() async throws {
    let (alice, _) = try peers()
    try await givenChat(alice)
    try await alice.storage.listDevices(Self.bobRoot, [Self.phoneDid])
    let (parker, outbox) = parker(alice)

    try await parker.parkIfNone(ourDid: alice.did, peerDid: Self.phoneDid)
    try await parker.parkIfNone(ourDid: alice.did, peerDid: "did:peer:2.EzNobody")

    let store = alice.storage.deviceStore
    #expect(try await store.spareOut(ourDid: alice.did, peerDid: Self.phoneDid) == nil)
    #expect(try await store.spareOut(ourDid: alice.did, peerDid: "did:peer:2.EzNobody") == nil)
    #expect(try await outbox.getAll().isEmpty)
  }

  // MARK: - Rebind

  @Test("a DID rebind reaches a linked device that holds a session, and no other")
  func rebindReachesDevicesWithASession() async throws {
    let storage = try TestDatabase()
    let channel = RecordingMailboxChannel()
    try await storage.insert(
      conversationRecord(
        id: "chat-1",
        participants: [
          participant("did:peer:2.EzOurOne", "", isCurrentUser: true),
          participant(Self.bobRoot, "Bob", isCurrentUser: false),
        ]))
    let answered = OSAllocatedUnfairLock(initialState: Set<String>())
    let time = OSAllocatedUnfairLock(initialState: Int64(1_000_000))
    let migrator = MailboxMigrator(
      anonymity: FixedAnonymity(isOn: true), store: MailboxStore(database: storage.database),
      times: .passed(),
      conversationStore: storage.conversations,
      receiveDids: MintingReceiveDids(store: MailboxStore(database: storage.database)),
      naviaRepository: FakeNaviaRepository(), channel: channel,
      hasSession: { did, peer in peer == "linked-1" || answered.withLock { $0.contains(did) } },
      closeDid: { _ in true },
      linkedDevices: { _ in ["linked-1", "linked-2"] },
      linkPair: .none(), firstWrites: .none(storage), groupMemberStore: storage.groupMembers,
      messageStore: storage.messages,
      groupLeaveOutboxStore: GroupLeaveOutboxStore(database: storage.database),
      transaction: GRDBTransactionRunner(database: storage.database),
      settleAdmin: { _ in },
      serviceEndpoint: { "https://mediator.example" }, mediatorDID: "did:peer:2.EzMediator",
      now: { time.withLock { $0 } }, sleep: { _ in }, unit: { 1 - exp(-1.0) })

    await migrator.run()
    let rotation = try #require(channel.rotations.first)
    #expect(channel.rotations.map(\.to) == [Self.bobRoot])

    // The linked devices hear of the move once the contact answered it, a gap later
    answered.withLock { _ = $0.insert(rotation.mailboxDid) }
    time.withLock { $0 += AppConstants.Mailbox.rotationGapMax.wholeMilliseconds + 1 }
    await migrator.run()

    #expect(channel.rotations.map(\.to) == [Self.bobRoot, "linked-1"])
  }

  // MARK: - Stale list relay

  @Test("the main device relays a message that named a stale list, and owes the sender the list")
  func staleListRelay() async throws {
    let fixture = try await RelayFixture()

    try await fixture.check(dl: "stale", type: DIDCommType.basicMessage.rawValue)

    let rows = try await fixture.queued
    #expect(rows.map(\.kind) == ["recv"])
    #expect(fixture.owed.withLock { $0 } == ["chat-1 \(RelayFixture.peer) true"])
  }

  @Test("a relayed message keeps the time its sender wrote, and the list is owed to the device")
  func relayKeepsTheSendersTimeAndAnswersTheDevice() async throws {
    let fixture = try await RelayFixture()

    try await fixture.check(
      dl: "stale", type: DIDCommType.basicMessage.rawValue, innerCreated: 777,
      via: "did:peer:2.EzPhone")

    let rows = try await fixture.queued
    let item = try #require(try JSONObject(parsing: rows[0].body))
    #expect(item.optJSONObject("inner")?.optLong("created_time") == 777)
    #expect(item.optLong("received_at") == RelayFixture.arrived)
    #expect(fixture.owed.withLock { $0 } == ["chat-1 did:peer:2.EzPhone true"])
  }

  struct Arrival: Sendable {
    let receivedAt: Int64
    var sentAt: Int64?
    let filedAt: Int64
  }

  static let arrivals = [
    Arrival(receivedAt: RelayFixture.arrived, filedAt: RelayFixture.arrived),
    Arrival(receivedAt: RelayFixture.now + 60_000, filedAt: RelayFixture.now),
    Arrival(
      receivedAt: RelayFixture.arrived, sentAt: RelayFixture.arrived - 3_600_000,
      filedAt: RelayFixture.arrived - 3_600_000),
  ]

  @Test("a relayed message goes with the time this device files it at", arguments: arrivals)
  func relayCarriesTheFiledTime(row: Arrival) async throws {
    let fixture = try await RelayFixture()

    try await fixture.check(
      dl: "stale", type: DIDCommType.basicMessage.rawValue, receivedAt: row.receivedAt,
      sentAt: row.sentAt)

    let rows = try await fixture.queued
    let item = try #require(try JSONObject(parsing: rows[0].body))
    #expect(item.optLong("received_at") == row.filedAt)
  }

  @Test("a message that named the current list, a receipt and a linked device relay nothing")
  func staleListRelaysNothing() async throws {
    let fixture = try await RelayFixture()

    try await fixture.check(dl: "tag1", type: DIDCommType.basicMessage.rawValue)
    try await fixture.check(dl: "stale", type: DIDCommType.delivered.rawValue)
    try await fixture.check(dl: nil, type: DIDCommType.basicMessage.rawValue, asLinked: true)

    #expect(try await fixture.queued.isEmpty)
    #expect(fixture.owed.withLock { $0 }.isEmpty)
  }

  struct Unfiled: Sendable, CustomTestStringConvertible {
    let testDescription: String
    var hasList = true
    var dl: String? = "tag1"
    /// Whether the sender is owed the list: only where there is one it did not name.
    var owed = 0
  }

  static let unfiled: [Unfiled] = [
    Unfiled(testDescription: "the current list"),
    Unfiled(testDescription: "no list yet", hasList: false, dl: nil),
    Unfiled(testDescription: "a stale list", dl: "stale", owed: 1),
  ]

  @Test(
    "a linked device with no DID under the root is relayed to, whatever list the sender named",
    arguments: unfiled)
  func relaysToADeviceWithoutADid(row: Unfiled) async throws {
    let fixture = try await RelayFixture(filed: false, hasList: row.hasList)

    try await fixture.check(dl: row.dl, type: DIDCommType.basicMessage.rawValue)

    #expect(try await fixture.queued.map(\.kind) == ["recv"])
    #expect(fixture.owed.withLock { $0.count } == row.owed)
  }

  @Test("with the current list only the device that has no DID is relayed to")
  func relaysToTheOtherDeviceOnly() async throws {
    let fixture = try await RelayFixture()
    try await fixture.db.deviceStore.putOwnDevice(
      OwnDeviceRecord(
        id: "d3", name: "laptop", platform: "ios", main: false, linkOurDid: "l3-ours",
        linkPeerDid: "l3-peer"))

    try await fixture.check(dl: "tag1", type: DIDCommType.basicMessage.rawValue)

    #expect(try await fixture.queued.isEmpty)
    #expect(try await fixture.store.pending(deviceId: "d3").map(\.kind) == ["recv"])
    #expect(fixture.owed.withLock { $0 }.isEmpty)
  }

  @Test("a device filed with a DID our list does not name yet is still relayed to")
  func relaysToADeviceTheListDoesNotName() async throws {
    let fixture = try await RelayFixture(listNamesTheTablet: false)

    try await fixture.check(dl: "tag1", type: DIDCommType.basicMessage.rawValue)

    #expect(try await fixture.queued.map(\.kind) == ["recv"])
  }

  struct Hidden: Sendable, CustomTestStringConvertible {
    let testDescription: String
    var group = false
    var dl = "tag1"
    var maximum = false
    /// The kinds queued for the tablet, which has a DID, and for the laptop, which has none.
    var tablet: [String] = []
    var laptop: [String] = []
  }

  static let hidden: [Hidden] = [
    Hidden(testDescription: "the current list"),
    Hidden(testDescription: "a hidden group", group: true),
    Hidden(
      testDescription: "a stale list", dl: "stale", tablet: ["recv"], laptop: ["recv"]),
    Hidden(
      testDescription: "a stale list at Maximum", dl: "stale", maximum: true, tablet: ["recv"]),
    Hidden(
      testDescription: "a stale list to a hidden group at Maximum", group: true, dl: "stale",
      maximum: true, tablet: ["recv"]),
  ]

  @Test("a hidden chat is relayed for a stale list only, as before", arguments: hidden)
  func hiddenChats(row: Hidden) async throws {
    let fixture = try await RelayFixture(isHidden: true, group: row.group, maximum: row.maximum)
    try await fixture.db.deviceStore.putOwnDevice(
      OwnDeviceRecord(
        id: "d3", name: "laptop", platform: "ios", main: false, linkOurDid: "l3-ours",
        linkPeerDid: "l3-peer"))

    try await fixture.check(dl: row.dl, type: DIDCommType.basicMessage.rawValue)

    #expect(try await fixture.queued.map(\.kind) == row.tablet)
    #expect(try await fixture.store.pending(deviceId: "d3").map(\.kind) == row.laptop)
    #expect(fixture.owed.withLock { $0.count } == (row.dl == "stale" ? 1 : 0))
  }

  struct Start: Sendable, CustomTestStringConvertible {
    let testDescription: String
    var dl: String? = "stale"
    var newCalls = [true]
    var isAlone = false
    var asLinked = false
    let relayed: Int
    let owed: Int
    let released: Int
  }

  static let starts: [Start] = [
    Start(testDescription: "a new call", relayed: 1, owed: 1, released: 1),
    Start(testDescription: "no other device left", isAlone: true, relayed: 0, owed: 1, released: 1),
    Start(
      testDescription: "a call known already", newCalls: [false], relayed: 1, owed: 1,
      released: 0),
    Start(
      testDescription: "two calls on one stale list", newCalls: [true, true], relayed: 2,
      owed: 2, released: 1),
    Start(testDescription: "the current list", dl: "tag1", relayed: 0, owed: 0, released: 0),
    Start(testDescription: "on a linked device", asLinked: true, relayed: 0, owed: 0, released: 0),
  ]

  @Test(
    "a call start with a stale list reaches our devices, and the list goes back at once",
    arguments: starts)
  func staleCallStart(row: Start) async throws {
    let fixture = try await RelayFixture(isAlone: row.isAlone)

    for newCall in row.newCalls {
      try await fixture.check(
        dl: row.dl, type: DIDCommType.gcallStart.rawValue, asLinked: row.asLinked,
        newCall: newCall)
    }

    let rows = row.isAlone ? [] : try await fixture.queued
    #expect(rows.count == row.relayed)
    #expect(fixture.owed.withLock { $0.count } == row.owed)
    #expect(fixture.released.withLock { $0.count } == row.released)
  }

  struct Live: Sendable, CustomTestStringConvertible {
    let testDescription: String
    /// How long before now the mediator took each message, by our clock; nil when none is named.
    var ages: [Int64?]
    var maximum = false
    let released: Int
  }

  static let liveMessages: [Live] = [
    Live(testDescription: "a live message", ages: [1_000], released: 1),
    Live(testDescription: "two on one stale list", ages: [1_000, 1_000], released: 1),
    Live(testDescription: "the mediator's clock a little ahead", ages: [-10_000], released: 1),
    Live(testDescription: "one that waited", ages: [10_001], released: 0),
    Live(testDescription: "clocks that disagree", ages: [-10_001], released: 0),
    Live(testDescription: "no time named", ages: [nil], released: 0),
    Live(testDescription: "at Maximum", ages: [1_000], maximum: true, released: 0),
  ]

  @Test(
    "a live message with a stale list releases the list once, and no other does",
    arguments: liveMessages)
  func staleLiveMessage(row: Live) async throws {
    let fixture = try await RelayFixture(maximum: row.maximum)

    for age in row.ages {
      try await fixture.check(
        dl: "stale", type: DIDCommType.basicMessage.rawValue,
        receivedAt: age.map { RelayFixture.now - $0 })
    }

    #expect(fixture.owed.withLock { $0.count } == row.ages.count)
    #expect(fixture.released.withLock { $0.count } == row.released)
  }

  @Test("with the only device removed, a live message with the old list still gets ours")
  func staleLiveMessageWithNoDeviceLeft() async throws {
    let fixture = try await RelayFixture(isAlone: true)

    try await fixture.check(
      dl: "stale", type: DIDCommType.basicMessage.rawValue, receivedAt: RelayFixture.now)

    #expect(fixture.owed.withLock { $0 } == ["chat-1 \(RelayFixture.peer) true"])
    #expect(fixture.released.withLock { $0 } == ["chat-1 \(RelayFixture.peer)"])
  }

  @Test("a list that could not leave does not use up its release, and the lock keeps none spent")
  func releaseSpentOnlyByWhatLeft() async throws {
    let fixture = try await RelayFixture()
    func live() async throws {
      try await fixture.check(
        dl: "stale", type: DIDCommType.basicMessage.rawValue, receivedAt: RelayFixture.now)
    }

    fixture.leaves.withLock { $0 = false }
    try await live()
    fixture.leaves.withLock { $0 = true }
    try await live()
    try await live()
    #expect(fixture.released.withLock { $0.count } == 2, "the one that left spends it")

    await fixture.relay.onLocked()
    try await live()
    #expect(fixture.released.withLock { $0.count } == 3)
  }
}

/// The main device of an account with one linked device, unless it is made alone, a chat with a
/// peer, the list of our root at tag `tag1` unless there is none, and the linked device's DID under
/// it unless it is not filed yet.
private struct RelayFixture {
  static let ours = "did:peer:2.EzOurs"
  static let peer = "did:peer:2.EzPeer"
  static let now: Int64 = 1_700_000_100_000
  static let arrived: Int64 = 1_700_000_000_000
  /// Our list as signed, naming the tablet's DID.
  static let listBlob = FakeDeviceVerifier.blob(
    root: ours, version: 1, devices: ["did:peer:2.EzTablet"])

  let db: TestDatabase
  let store: SyncStore
  let relay: StaleListRelay
  let owed = OSAllocatedUnfairLock(initialState: [String]())
  let released = OSAllocatedUnfairLock(initialState: [String]())
  /// Whether a released list leaves.
  let leaves = OSAllocatedUnfairLock(initialState: true)

  init(
    isAlone: Bool = false, filed: Bool = true, hasList: Bool = true,
    listNamesTheTablet: Bool = true, isHidden: Bool = false, group: Bool = false,
    maximum: Bool = false
  ) async throws {
    db = try TestDatabase()
    store = SyncStore(database: db.database)
    let clock = ManualClock(wallMillis: Self.now)
    let outbox = SyncOutbox(
      store: store, devices: db.deviceStore, conversations: db.conversations,
      contacts: db.contacts, wire: ScriptedControlWire(), draw: { $0.lowerBound },
      routes: LinkedBacklogTests.Routes(maximum: maximum), clock: clock)
    let owed = owed
    let released = released
    let leaves = leaves
    relay = StaleListRelay(
      devices: db.deviceStore, conversations: db.conversations, groupMembers: db.groupMembers,
      outbox: outbox,
      oweList: { conversation, recipient, list in
        let own = list.list == RelayFixture.listBlob
        owed.withLock { $0.append("\(conversation) \(recipient) \(own)") }
      },
      release: { conversation, recipient in
        released.withLock { $0.append("\(conversation) \(recipient)") }
        return leaves.withLock { $0 }
      }, clock: clock)
    if group {
      try await db.insert(
        conversationRecord(id: "chat-1", type: .group, participants: [], isHidden: isHidden))
      for (did, isSelf) in [(Self.ours, true), (Self.peer, false)] {
        try await db.groupMembers.insertMember(
          GroupMemberRecord(
            groupId: "chat-1", groupDid: did, displayName: "", isSelf: isSelf, addedAt: 1))
      }
    } else {
      try await db.insert(
        conversationRecord(
          id: "chat-1",
          participants: [
            participant(Self.ours, "Me", isCurrentUser: true),
            participant(Self.peer, "Ana", isCurrentUser: false),
          ], isHidden: isHidden))
    }
    if hasList {
      _ = try await db.deviceStore.apply(
        DeviceListRecord(
          rootDid: Self.ours, own: true, version: 1, tag: "tag1",
          blob: listNamesTheTablet ? Self.listBlob : Data([1, 2])),
        devices: [], now: 1)
    }
    if isAlone { return }
    try await db.deviceStore.putOwnDevice(
      OwnDeviceRecord(
        id: "d2", name: "tablet", platform: "ios", main: false, linkOurDid: "l-ours",
        linkPeerDid: "l-peer"))
    if !filed { return }
    try await db.deviceStore.putThisDevice(
      DeviceRecord(
        rootDid: Self.ours, deviceDid: "did:peer:2.EzTablet", ik: Data(repeating: 1, count: 32),
        ownerDeviceId: "d2"))
  }

  var queued: [SyncOutboxRecord] {
    get async throws { try await store.pending(deviceId: "d2") }
  }

  /// Hands the relay a message of the peer that named list `dl`, as it arrives on this device;
  /// with `asLinked`, on a device that is linked (the account's main device is another one).
  func check(
    dl: String?, type: String, asLinked: Bool = false, innerCreated: Int64? = nil,
    via: String? = nil, newCall: Bool = false, receivedAt: Int64? = arrived, sentAt: Int64? = nil
  ) async throws {
    if asLinked {
      try await db.deviceStore.putOwnDevice(
        OwnDeviceRecord(
          id: "main", name: "phone", platform: "android", main: true, linkOurDid: "m-ours",
          linkPeerDid: "m-peer"))
    }
    var document = InboundMessageJson.build(
      id: "m-1", type: type, from: Self.peer, to: [Self.ours], body: "hi",
      receivedAt: receivedAt ?? Self.arrived,
      channel: InboundChannel.ratchet, via: via, dl: dl, innerCreated: innerCreated)
    if receivedAt == nil { _ = document.remove(InboundReceivedAt.fieldReceivedAt) }
    if let sentAt { document.put(InboundReceivedAt.fieldSentAt, sentAt) }
    try await relay.check(messageJson: InboundMessageJson.render(document), newCall: newCall)
  }
}
