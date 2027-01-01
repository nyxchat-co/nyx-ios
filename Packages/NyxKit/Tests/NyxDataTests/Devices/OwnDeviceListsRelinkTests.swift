import NyxDomain
import NyxFoundation
import NyxProtocol
import Testing
import os

@testable import NyxData
@testable import NyxPersistence

/// What the lists do for devices that stay behind at a move, or leave while one is under way.
@Suite(.timeLimit(.minutes(1)))
struct OwnDeviceListsRelinkTests {
  private static let plain = "did:peer:2.EzRootPlain"
  private static let next = "did:peer:2.EzRootNext"
  private static let mailbox = "did:peer:2.EzMbOne"
  private static let otherMailbox = "did:peer:2.EzMbTwo"
  private static let ana = "did:peer:2.EzAna"

  private let db: TestDatabase

  init() throws {
    db = try TestDatabase()
  }

  private let maximum = OSAllocatedUnfairLock(initialState: false)

  /// The roots and devices of the lists queued for the tablet.
  private func queuedLists(_ tablet: LinkedTablet) async throws -> [String: [String]] {
    var queued: [String: [String]] = [:]
    for row in try await SyncStore(database: db.database).pending(deviceId: tablet.device.id)
    where row.kind == SyncKind.lists.rawValue {
      guard let item = SyncItem.decode(try JSONObject(parsing: row.body)),
        let lists = LinkItems.lists(of: item)
      else { continue }
      for list in lists.lists { queued[list.root] = DeviceListBlob.devices(of: list.blob) }
    }
    return queued
  }

  /// Whether every list queued for the tablet is marked for the sweep of its pair.
  private func waitsForTheSweep(_ tablet: LinkedTablet) async throws -> Bool {
    let rows = try await SyncStore(database: db.database).pending(deviceId: tablet.device.id)
      .filter { $0.kind == SyncKind.lists.rawValue }
    return try rows.count > 0
      && rows.allSatisfy { try JSONObject(parsing: $0.body).has(SyncOutbox.keptForSweep) }
  }

  private struct Unread: Error {}

  /// `onMailbox` is whether the pair of the tablet is one, as a device linked at Maximum has it.
  private func tablet(
    onMailbox: Bool = false, unreadable: Bool = false,
    beforeOwing: @escaping @Sendable () throws -> Void = {}
  ) async throws -> LinkedTablet {
    let maximum = maximum
    return try await LinkedTablet.link(
      to: db,
      mailboxes: { did in
        if unreadable && did == "l-ours" { throw Unread() }
        return did.hasPrefix("did:peer:2.EzMb") || (onMailbox && did == "l-ours")
      }, isMaximum: { maximum.withLock { $0 } }, beforeOwing: beforeOwing)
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

  private func speak(from root: String) async throws {
    try await db.conversations.updateParticipants(
      conversationId: "c1",
      participants: ConversationMapper.serializeParticipants([
        participant(root, "Me", isCurrentUser: true),
        participant(Self.ana, "Ana", isCurrentUser: false),
      ]))
  }

  private func named(_ root: String) async throws -> [String]? {
    try await db.deviceStore.list(root: root).map { DeviceListBlob.devices(of: $0.blob) }
  }

  @Test("a chat that moves onto a mailbox takes no linked device along, then or later")
  func staysBehind() async throws {
    try await chat(from: Self.plain)
    let tablet = try await tablet()
    try await tablet.report(root: Self.plain, peer: Self.ana)

    #expect(try await tablet.lists.listFor(old: Self.plain, new: Self.mailbox) == nil)
    try await speak(from: Self.mailbox)
    try await tablet.lists.moved(old: Self.plain, new: Self.mailbox)
    try await tablet.lists.settle(new: Self.mailbox)
    // The DID it had under the old root, reported late
    try await tablet.report(root: Self.plain, peer: Self.ana)

    #expect(try await tablet.devices(of: Self.mailbox).isEmpty)
    #expect(try await tablet.devices(of: Self.plain).isEmpty)
    #expect(try await named(Self.mailbox) == nil)
    #expect(try await named(Self.plain) == nil)
  }

  @Test("at Maximum a report for a chat that has not moved is kept, and filed under the new root")
  func heldUntilMoved() async throws {
    try await chat(from: Self.plain)
    maximum.withLock { $0 = true }
    let tablet = try await tablet(onMailbox: true)

    try await tablet.report(root: Self.plain, peer: Self.ana, mailbox: true)

    #expect(try await db.deviceStore.device(LinkedTablet.did) == nil)
    #expect(tablet.owed.isEmpty)
    #expect(tablet.sent.isEmpty)
    // Still not moved: it stays kept
    try await tablet.lists.takeHeld()
    #expect(try await db.deviceStore.device(LinkedTablet.did) == nil)

    try await speak(from: Self.mailbox)
    try await tablet.lists.moved(old: Self.plain, new: Self.mailbox)
    try await tablet.lists.sendMoved()

    #expect(try await tablet.devices(of: Self.mailbox) == [LinkedTablet.did])
    #expect(try await named(Self.mailbox) == [LinkedTablet.did])
    #expect(tablet.owed == [Self.ana])
    #expect(try await db.deviceStore.heldKeys().isEmpty)
    // The answer waits for its pair's own link, not sent with the move
    #expect(try await queuedLists(tablet)[Self.mailbox] == [LinkedTablet.did])
    #expect(try await waitsForTheSweep(tablet))
    #expect(tablet.sent.isEmpty)
  }

  @Test(
    "a report of a DID that is no mailbox is not kept: it is filed as it comes, and left behind"
  )
  func plainReportNotHeld() async throws {
    try await chat(from: Self.plain)
    maximum.withLock { $0 = true }
    let tablet = try await tablet(onMailbox: true)

    try await tablet.report(root: Self.plain, peer: Self.ana)

    #expect(try await tablet.devices(of: Self.plain) == [LinkedTablet.did])
    #expect(try await db.deviceStore.heldKeys().isEmpty)

    try await speak(from: Self.mailbox)
    try await tablet.lists.moved(old: Self.plain, new: Self.mailbox)
    try await tablet.lists.sendMoved()

    #expect(try await tablet.devices(of: Self.mailbox).isEmpty)
    #expect(try await named(Self.mailbox) == nil)
  }

  @Test("the devices left behind get the old root's list naming none, sent with nothing")
  func toldTheyAreLeft() async throws {
    try await chat(from: Self.plain)
    let tablet = try await tablet()
    try await tablet.report(root: Self.plain, peer: Self.ana)
    maximum.withLock { $0 = true }
    let sent = tablet.sent.count

    try await speak(from: Self.mailbox)
    try await tablet.lists.moved(old: Self.plain, new: Self.mailbox)
    try await tablet.lists.sendMoved()

    #expect(try await queuedLists(tablet)[Self.plain] == [])
    #expect(try await waitsForTheSweep(tablet))
    #expect(tablet.sent.count == sent)
  }

  @Test("a move whose notice to the devices left behind cannot be queued does not happen to them")
  func noticeAndMoveTogether() async throws {
    try await chat(from: Self.plain)
    let tablet = try await tablet()
    try await tablet.report(root: Self.plain, peer: Self.ana)
    try await db.database.write { database in
      try database.execute(
        sql: """
          CREATE TRIGGER no_notice BEFORE INSERT ON sync_outbox BEGIN SELECT RAISE(ABORT, 'no'); END
          """)
    }
    try await speak(from: Self.mailbox)

    await #expect(throws: (any Error).self) {
      try await tablet.lists.moved(old: Self.plain, new: Self.mailbox)
    }

    #expect(try await tablet.devices(of: Self.plain) == [LinkedTablet.did])
    #expect(try await named(Self.plain) == [LinkedTablet.did])
  }

  @Test("between two mailboxes the linked devices follow")
  func followsBetweenMailboxes() async throws {
    try await chat(from: Self.mailbox)
    let tablet = try await tablet(onMailbox: true)
    try await tablet.report(root: Self.mailbox, peer: Self.ana)

    _ = try await tablet.lists.listFor(old: Self.mailbox, new: Self.otherMailbox)
    try await speak(from: Self.otherMailbox)
    try await tablet.lists.moved(old: Self.mailbox, new: Self.otherMailbox)

    #expect(try await tablet.devices(of: Self.otherMailbox) == [LinkedTablet.did])
    #expect(try await named(Self.otherMailbox) == [LinkedTablet.did])
  }

  @Test(
    "a device whose pair is no mailbox, or cannot be read, files nothing under a mailbox root",
    arguments: [false, true])
  func mailboxRootNotFiled(unreadable: Bool) async throws {
    try await chat(from: Self.mailbox)
    let tablet = try await tablet(unreadable: unreadable)
    try await db.deviceStore.noteMovedRoot(from: Self.plain, to: Self.mailbox)

    try await tablet.report(root: Self.mailbox, peer: Self.ana)
    try await tablet.report(root: Self.plain, peer: Self.ana)

    #expect(try await tablet.devices(of: Self.mailbox).isEmpty)
    #expect(try await named(Self.mailbox) == nil)
    #expect(tablet.owed.isEmpty)
    #expect(tablet.sentTo.isEmpty)
  }

  @Test("the list of a mailbox root goes to no device whose pair is no mailbox")
  func mailboxListSkipsPlainPairs() async throws {
    try await chat(from: Self.mailbox)
    let tablet = try await tablet(onMailbox: true)
    try await db.deviceStore.putOwnDevice(
      OwnDeviceRecord(
        id: "d2", name: "Mac", platform: "desktop", main: false, linkOurDid: "o2",
        linkPeerDid: "p2"))
    try await tablet.report(root: Self.mailbox, peer: Self.ana)
    func toldTheMac() async throws -> Bool {
      let owed = try await SyncStore(database: db.database).pending(deviceId: "d2")
      return !owed.isEmpty || tablet.sentTo.contains("p2")
    }

    _ = try await tablet.lists.listFor(old: Self.mailbox, new: Self.otherMailbox)
    try await speak(from: Self.otherMailbox)
    try await tablet.lists.moved(old: Self.mailbox, new: Self.otherMailbox)
    #expect(try await toldTheMac() == false)

    try await tablet.lists.withdraw(ownDeviceId: tablet.device.id)
    #expect(try await toldTheMac() == false)
  }

  @Test(
    "a device removed while a chat moves is signed off its list, which the contact is owed once")
  func removedWhileMoving() async throws {
    try await chat(from: Self.plain)
    let tablet = try await tablet()
    try await tablet.report(root: Self.plain, peer: Self.ana)
    _ = try await tablet.lists.listFor(old: Self.plain, new: Self.next)
    #expect(try await named(Self.next) == [LinkedTablet.did])

    try await db.deviceStore.retire(LinkedTablet.did, now: 1)
    let again = try await tablet.lists.listFor(old: Self.plain, new: Self.next)
    #expect(again.map { DeviceListBlob.devices(of: $0) } == [])

    try await speak(from: Self.next)
    let owed = tablet.owed.count
    try await tablet.lists.moved(old: Self.plain, new: Self.next)
    try await tablet.lists.settle(new: Self.next)
    try await tablet.lists.settle(new: Self.next)

    #expect(tablet.owed.count == owed + 1)
  }

  @Test(
    "a move whose list was not settled, or not told, is settled by a later session",
    arguments: [false, true])
  func settledLater(owingFailed: Bool) async throws {
    struct Killed: Error {}
    let failing = OSAllocatedUnfairLock(initialState: false)
    try await chat(from: Self.plain)
    let tablet = try await tablet(beforeOwing: {
      if failing.withLock({ $0 }) { throw Killed() }
    })
    // Reported and signed under the old root, and gone before the chat moved
    try await tablet.report(root: Self.plain, peer: Self.ana)
    _ = try await tablet.lists.listFor(old: Self.plain, new: Self.next)
    try await db.deviceStore.retire(LinkedTablet.did, now: 1)
    try await speak(from: Self.next)
    try await tablet.lists.moved(old: Self.plain, new: Self.next)
    let owed = tablet.owed.count

    if owingFailed {
      failing.withLock { $0 = true }
      await #expect(throws: Killed.self) { try await tablet.lists.settle(new: Self.next) }
      failing.withLock { $0 = false }
    }
    try await tablet.lists.settleLeft()
    try await tablet.lists.settleLeft()

    #expect(try await named(Self.next) == [])
    #expect(tablet.owed.count == owed + 1)
  }

  @Test("the list signed anew for a move waits for the sweep of the pair")
  func resignedWaitsForTheSweep() async throws {
    try await chat(from: Self.next)
    let tablet = try await tablet()
    // One reported while the answer to the move was awaited: filed, and no list names it
    try await db.deviceStore.putThisDevice(
      DeviceRecord(
        rootDid: Self.next, deviceDid: LinkedTablet.did, ik: LinkedTablet.spare.otk,
        ownerDeviceId: tablet.device.id))

    try await tablet.lists.settle(new: Self.next)

    #expect(try await named(Self.next) == [LinkedTablet.did])
    #expect(try await waitsForTheSweep(tablet))
  }

  @Test(
    "at Maximum a removal leaves what the other devices are owed for their own turn",
    arguments: [true, false])
  func removalWritesNoOtherPair(atMaximum: Bool) async throws {
    try await chat(from: Self.plain)
    let tablet = try await tablet()
    try await db.deviceStore.putOwnDevice(
      OwnDeviceRecord(
        id: "d2", name: "Mac", platform: "desktop", main: false, linkOurDid: "o2",
        linkPeerDid: "p2"))
    try await tablet.report(root: Self.plain, peer: Self.ana)
    maximum.withLock { $0 = atMaximum }

    try await tablet.lists.withdraw(ownDeviceId: tablet.device.id)

    let owed = try await SyncStore(database: db.database).pending(deviceId: "d2")
    #expect(tablet.sentTo.contains("p2") == !atMaximum)
    #expect(owed.isEmpty == !atMaximum)
  }

  @Test("a removal signs no list of a root no chat has, and signs off what an earlier one left")
  func withdrawal() async throws {
    let gone = "did:peer:2.EzRootGone"
    try await chat(from: Self.plain)
    let tablet = try await tablet()
    try await db.deviceStore.putThisDevice(
      DeviceRecord(
        rootDid: gone, deviceDid: "did:peer:2.EzTabletOld", ik: LinkedTablet.spare.otk,
        ownerDeviceId: tablet.device.id))
    try await tablet.report(root: Self.plain, peer: Self.ana)
    // A removal that ended after it retired the row and before it signed
    try await db.deviceStore.retire(LinkedTablet.did, now: 1)

    let changed = try await tablet.lists.withdraw(ownDeviceId: tablet.device.id)

    #expect(changed == [Self.plain])
    #expect(try await named(Self.plain) == [])
    #expect(try await named(gone) == nil)
  }
}
