import NyxDomain
import NyxProtocol
import Testing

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

  private func tablet() async throws -> LinkedTablet {
    try await LinkedTablet.link(to: db, mailboxes: { $0.hasPrefix("did:peer:2.EzMb") })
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

  @Test("between two mailboxes the linked devices follow")
  func followsBetweenMailboxes() async throws {
    try await chat(from: Self.mailbox)
    let tablet = try await tablet()
    try await tablet.report(root: Self.mailbox, peer: Self.ana)

    _ = try await tablet.lists.listFor(old: Self.mailbox, new: Self.otherMailbox)
    try await speak(from: Self.otherMailbox)
    try await tablet.lists.moved(old: Self.mailbox, new: Self.otherMailbox)

    #expect(try await tablet.devices(of: Self.otherMailbox) == [LinkedTablet.did])
    #expect(try await named(Self.otherMailbox) == [LinkedTablet.did])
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
