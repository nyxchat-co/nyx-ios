import Foundation
import NyxDomain
import NyxFoundation
import NyxProtocol
import NyxTestSupport
import Testing
import os

@testable import NyxData
@testable import NyxPersistence

/// The main device's book of lists over a test database, with a linked tablet that reports the DID
/// it made under a root.
struct LinkedTablet {
  static let did = "did:peer:2.EzTabletDevice"
  static let spare = SpareBundle(
    otk: Data(repeating: 4, count: 32), kem: Data(repeating: 5, count: 1184), caps: 0)

  let db: TestDatabase
  let device: OwnDeviceRecord
  let lists: OwnDeviceLists
  private let wire: ScriptedControlWire
  private let releasedLog: OSAllocatedUnfairLock<[String]>
  private let owedLog: OSAllocatedUnfairLock<[String]>

  /// The contacts whose `devices` row left at once, and those owed one.
  var released: [String] { releasedLog.withLock { $0 } }
  /// The link DIDs of the devices that were written to.
  var sentTo: [String] { wire.sent.map(\.to) }
  var owed: [String] { owedLog.withLock { $0 } }
  /// The frames that went on the link pair.
  var sent: [String] { wire.sent.map(\.envelope) }

  static func link(
    to db: TestDatabase, mailboxes: @escaping OwnDeviceLists.IsMailbox = { _ in false },
    isMaximum: @escaping @Sendable () -> Bool = { false },
    beforeOwing: @escaping @Sendable () throws -> Void = {}
  ) async throws -> LinkedTablet {
    let device = OwnDeviceRecord(
      id: "d1", name: "Tablet", platform: "ios", main: false, linkOurDid: "l-ours",
      linkPeerDid: "l-peer")
    try await db.deviceStore.putOwnDevice(device)
    return LinkedTablet(
      db: db, device: device, mailboxes: mailboxes, isMaximum: isMaximum, beforeOwing: beforeOwing)
  }

  init(
    db: TestDatabase, device: OwnDeviceRecord, givesRings: Bool = false,
    mailboxes: @escaping OwnDeviceLists.IsMailbox = { _ in false },
    isMaximum: @escaping @Sendable () -> Bool = { false },
    beforeOwing: @escaping @Sendable () throws -> Void = {}
  ) {
    let released = OSAllocatedUnfairLock(initialState: [String]())
    let owed = OSAllocatedUnfairLock(initialState: [String]())
    let wire = ScriptedControlWire()
    self.wire = wire
    self.db = db
    self.device = device
    releasedLog = released
    owedLog = owed
    let roots = OwnRoots(conversations: db.conversations, groupMembers: db.groupMembers)
    let outbox = SyncOutbox(
      store: SyncStore(database: db.database), devices: db.deviceStore,
      conversations: db.conversations, contacts: db.contacts, wire: wire, draw: { $0.lowerBound },
      clock: ManualClock(wallMillis: 10_000))
    let rings = RingTokenSync(
      store: db.deviceStore, directory: db.devices, roots: roots, outbox: outbox,
      isMailbox: mailboxes, derive: { _, _ in Data(count: 32) })
    lists = OwnDeviceLists(
      store: db.deviceStore, roots: roots, signer: NamingListSigner(), outbox: outbox,
      oweList: { _, recipient, _ in
        try beforeOwing()
        owed.withLock { $0.append(recipient) }
      },
      spares: { _, _ in nil }, usedLocally: { _ in false }, forgetDevice: { _ in },
      isMailbox: mailboxes, isMaximum: isMaximum,
      transaction: GRDBTransactionRunner(database: db.database),
      release: { _, recipient in released.withLock { $0.append(recipient) } },
      rings: givesRings ? rings : nil)
  }

  /// Runs `hook` while each frame is on its way.
  func onSend(_ hook: @escaping @Sendable () async -> Void) { wire.onSend(hook) }

  func report(root: String, peer: String, mailbox: Bool = false) async throws {
    try await lists.takeKeys(
      from: device,
      DeviceKeys(
        root: root, did: Self.did, ik: Data(repeating: 9, count: 32), mailbox: mailbox,
        bundles: [DeviceKeyBundle(owner: Self.did, peer: peer, spare: Self.spare)]))
  }

  func devices(of root: String) async throws -> [String] {
    try await db.deviceStore.linkedDevices(of: root).map(\.deviceDid)
  }

  /// Whether the list under `root` names the tablet's DID, and the tablet was sent it or is owed
  /// it.
  func isSentList(of root: String) async throws -> Bool {
    let list = try await db.deviceStore.list(root: root)
    let owed = try await SyncStore(database: db.database).pending(deviceId: device.id)
    return list.map { DeviceListBlob.devices(of: $0.blob) } == [Self.did]
      && (owed.contains { $0.kind == "lists" && $0.body.contains(root) }
        || wire.sent.contains { $0.envelope.contains("lists") && $0.envelope.contains(root) })
  }
}

/// A report of a device DID under a root that has moved since: the main device takes it under the
/// new root.
@Suite(.timeLimit(.minutes(1)))
struct MovedRootTests {
  private static let first = "did:peer:2.EzRootFirst"
  private static let second = "did:peer:2.EzRootSecond"
  private static let third = "did:peer:2.EzRootThird"
  private static let ana = "did:peer:2.EzAna"

  private let db: TestDatabase

  init() throws {
    db = try TestDatabase()
  }

  /// Our chat with Ana, speaking from `root`.
  private func chat(from root: String) async throws {
    try await db.insert(
      conversationRecord(
        id: "c1",
        participants: [
          participant(root, "Me", isCurrentUser: true),
          participant(Self.ana, "Ana", isCurrentUser: false),
        ]))
  }

  @Test("a report follows two moves in a row to the root the chat speaks from")
  func followsAChain() async throws {
    try await chat(from: Self.third)
    let tablet = try await LinkedTablet.link(to: db)
    try await tablet.lists.moved(old: Self.first, new: Self.second)
    try await tablet.lists.moved(old: Self.second, new: Self.third)

    try await tablet.report(root: Self.first, peer: Self.ana)

    #expect(try await tablet.devices(of: Self.third) == [LinkedTablet.did])
    #expect(try await tablet.isSentList(of: Self.third))
    #expect(tablet.owed == [Self.ana])
    #expect(tablet.released.isEmpty)
  }

  @Test("the token of a moved chat is given anew once the move is settled, and not with it")
  func movedChatIsGivenAgain() async throws {
    try await chat(from: Self.second)
    let device = try await LinkedTablet.link(to: db).device
    let tablet = LinkedTablet(db: db, device: device, givesRings: true)
    try await db.deviceStore.noteRingsAgain(deviceId: device.id)
    try await db.deviceStore.markRingGiven(deviceId: device.id, callees: [Self.ana])
    func owed() async throws -> [String] {
      try await db.deviceStore.ringNotGiven(deviceId: device.id, among: [Self.ana])
    }
    func queued() async throws -> [SyncOutboxRecord] {
      try await SyncStore(database: db.database).pending(deviceId: device.id)
        .filter { $0.body.contains(Self.ana) }
    }

    try await tablet.lists.moved(old: Self.first, new: Self.second)
    #expect(try await owed() == [Self.ana])
    #expect(try await queued().isEmpty)

    try await tablet.lists.settle(new: Self.second)
    #expect(try await owed().isEmpty)
    let tokens = try await queued()
    #expect(tokens.count == 1)
    // It came of the move, so it waits as the lists do
    #expect(
      try JSONObject(parsing: try #require(tokens.first).body).has(SyncOutbox.keptForSweep))
  }

  @Test("a later move from the same root replaces the note of an earlier one")
  func laterMoveReplaces() async throws {
    try await db.deviceStore.noteMovedRoot(from: Self.first, to: Self.second)
    try await db.deviceStore.noteMovedRoot(from: Self.first, to: Self.third)

    #expect(try await db.deviceStore.movedRoot(from: Self.first) == Self.third)
  }

  @Test("the notes of a chain stay while its chat does, and go with it")
  func notesGoWithTheirChat() async throws {
    try await chat(from: Self.third)
    try await db.deviceStore.noteMovedRoot(from: Self.first, to: Self.second)
    try await db.deviceStore.noteMovedRoot(from: Self.second, to: Self.third)

    try await db.deviceStore.pruneMovedRoots()
    #expect(try await db.deviceStore.movedRoot(from: Self.first) == Self.second)
    #expect(try await db.deviceStore.movedRoot(from: Self.second) == Self.third)

    try await db.database.write { try $0.execute(sql: "DELETE FROM conversations") }
    try await db.deviceStore.pruneMovedRoots()
    #expect(try await db.deviceStore.movedRoot(from: Self.first) == nil)
    #expect(try await db.deviceStore.movedRoot(from: Self.second) == nil)
  }

  @Test("a report for a root that no move leads from is dropped")
  func unknownRootDropped() async throws {
    try await chat(from: Self.third)
    let tablet = try await LinkedTablet.link(to: db)
    try await tablet.lists.moved(old: Self.first, new: Self.second)

    try await tablet.report(root: Self.first, peer: Self.ana)

    #expect(try await db.deviceStore.device(LinkedTablet.did) == nil)
    #expect(tablet.owed.isEmpty)
  }

  @Test("the notes go when the last linked device leaves, not before")
  func notesGoWithTheLastDevice() async throws {
    _ = try await LinkedTablet.link(to: db)
    try await db.deviceStore.putOwnDevice(
      OwnDeviceRecord(
        id: "d2", name: "Other", platform: "ios", main: false, linkOurDid: "o2",
        linkPeerDid: "p2"))
    try await db.deviceStore.noteMovedRoot(from: Self.first, to: Self.second)

    try await db.deviceStore.deleteOwnDevice(id: "d2")
    #expect(try await db.deviceStore.movedRoot(from: Self.first) == Self.second)
    try await db.deviceStore.deleteOwnDevice(id: "d1")

    #expect(try await db.deviceStore.movedRoot(from: Self.first) == nil)
  }

  @Test("a move on an account with no linked device leaves no note")
  func noNoteWithoutDevices() async throws {
    let lists = LinkedTablet(
      db: db,
      device: OwnDeviceRecord(
        id: "d1", name: "", platform: "ios", main: false, linkOurDid: "o", linkPeerDid: "p")
    ).lists

    try await lists.moved(old: Self.first, new: Self.second)

    #expect(try await db.deviceStore.movedRoot(from: Self.first) == nil)
  }
}
