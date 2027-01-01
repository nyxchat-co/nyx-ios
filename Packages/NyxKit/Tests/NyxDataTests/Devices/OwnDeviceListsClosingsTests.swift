import Foundation
import NyxDomain
import NyxFoundation
import NyxProtocol
import Testing

@testable import NyxData
@testable import NyxPersistence

/// The closings of a linked device's DIDs at the book of lists: what is filed without one, and
/// where a closing goes when its root moves.
@Suite(.timeLimit(.minutes(1)))
struct OwnDeviceListsClosingsTests {
  private static let root = "did:peer:2.EzRootFirst"
  private static let moved = "did:peer:2.EzRootSecond"
  private static let ana = "did:peer:2.EzAna"

  private let db: TestDatabase
  private let store: ClosingStore

  init() throws {
    db = try TestDatabase()
    store = ClosingStore(database: db.database)
  }

  private func tablet(
    mailboxes: @escaping OwnDeviceLists.IsMailbox = { _ in false }
  ) async throws -> LinkedTablet {
    let device = OwnDeviceRecord(
      id: "d1", name: "Tablet", platform: "ios", main: false, linkOurDid: "l-ours",
      linkPeerDid: "l-peer")
    try await db.deviceStore.putOwnDevice(device)
    try await db.insert(
      conversationRecord(
        id: "c1",
        participants: [
          participant(Self.root, "Me", isCurrentUser: true),
          participant(Self.ana, "Ana", isCurrentUser: false),
        ]))
    return LinkedTablet(
      db: db, device: device, mailboxes: mailboxes,
      closings: DeviceClosings(
        devices: db.deviceStore, closings: store, closer: FakeCloser(), accountDid: { nil },
        outbox: { preconditionFailure("nothing is asked") }))
  }

  private func keys(_ did: String, closing of: String?) -> DeviceKeys {
    DeviceKeys(
      root: Self.root, did: did, ik: Data(repeating: 9, count: 32), mailbox: false, bundles: [],
      close: of.map(FakeCloser.closing))
  }

  @Test("a device that gave a closing is listed only with a closing for each DID it reports")
  func demanded() async throws {
    let tablet = try await tablet()
    func listed() async throws -> [String] { try await tablet.devices(of: Self.root) }

    // Never gave one: listed as before
    try await tablet.lists.takeKeys(from: tablet.device, keys("did:old", closing: nil))
    // A closing for another DID files nothing
    try await tablet.lists.takeKeys(from: tablet.device, keys("did:wrong", closing: "did:else"))
    #expect(try await listed() == ["did:old"])

    try await tablet.lists.takeKeys(from: tablet.device, keys("did:new", closing: "did:new"))
    try await tablet.lists.takeKeys(from: tablet.device, keys("did:bare", closing: nil))

    #expect(try await listed() == ["did:old", "did:new"])
    let held = try await store.closings(ownDeviceId: "d1")
    #expect(held.map(\.did) == ["did:new"])
    #expect(held.map(\.via) == [Self.root])
  }

  @Test(
    "a closing goes where its root moves, and not where the devices stay behind",
    arguments: [(false, "did:peer:2.EzRootSecond"), (true, "did:peer:2.EzRootFirst")])
  func follows(ontoMailbox: Bool, via: String) async throws {
    let tablet = try await tablet(mailboxes: { ontoMailbox && $0 == Self.moved })
    // The device is removed already: only its closing is left
    try await store.put(
      DeviceClosingRecord(
        did: "did:gone", ownDeviceId: "d0", via: Self.root, sig: Data([1]), account: false,
        link: false))

    try await tablet.lists.moved(old: Self.root, new: Self.moved)

    #expect(try await store.closings(ownDeviceId: "d0").map(\.via) == [via])
  }
}
