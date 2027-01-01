import Foundation
import Testing

@testable import NyxData
@testable import NyxPersistence

/// `DeviceGroupCallSeats`: whose seat is whose in a group call, from the device lists.
@Suite(.timeLimit(.minutes(1)))
struct DeviceGroupCallSeatsTests {
  private static let root = "did:peer:2.EzMe"
  private static let ana = "did:peer:2.EzAna"

  private let storage: TestDatabase
  private let seats: DeviceGroupCallSeats

  init() throws {
    storage = try TestDatabase()
    seats = DeviceGroupCallSeats(directory: storage.devices, store: storage.deviceStore)
  }

  private func apply(_ root: String, own: Bool, thisDevice: Bool = false, devices: [String])
    async throws
  {
    let rows = devices.map {
      DeviceRecord(
        rootDid: root, deviceDid: $0, ik: Data(repeating: 1, count: 32),
        thisDevice: thisDevice)
    }
    _ = try await storage.deviceStore.apply(
      DeviceListRecord(rootDid: root, own: own, version: 1, tag: "t", blob: Data()),
      devices: rows, now: 1)
  }

  private func linkedToAMain() async throws {
    try await storage.deviceStore.putOwnDevice(
      OwnDeviceRecord(
        id: "main", name: "phone", platform: "android", main: true, linkOurDid: "m-ours",
        linkPeerDid: "m-peer"))
  }

  @Test(
    "the main device sits under the root, a linked one under its device DID, and none before it")
  func ours() async throws {
    #expect(await seats.ours(root: Self.root) == Self.root)

    try await linkedToAMain()
    #expect(await seats.ours(root: Self.root) == nil)

    try await apply(Self.root, own: true, thisDevice: true, devices: ["did:peer:2.EzDesk"])
    #expect(await seats.ours(root: Self.root) == "did:peer:2.EzDesk")

    // A DID no call is taken from is no seat
    let refusing = DeviceGroupCallSeats(
      directory: storage.devices, store: storage.deviceStore, mayCall: { _ in false })
    #expect(await refusing.ours(root: Self.root) == nil)
    #expect(await refusing.standing(root: Self.root) == "did:peer:2.EzDesk")
  }

  @Test("the members' seats are their roots and listed devices, our own are apart")
  func ofAndSiblings() async throws {
    try await apply(Self.ana, own: false, devices: ["did:peer:2.EzAna2"])
    try await apply(Self.root, own: true, devices: ["did:peer:2.EzDesk"])

    #expect(
      await seats.of(roots: [Self.ana]) == [
        Self.ana: Self.ana, "did:peer:2.EzAna2": Self.ana,
      ])
    #expect(await seats.siblings(root: Self.root, ours: Self.root) == ["did:peer:2.EzDesk"])
    #expect(await seats.siblings(root: Self.root, ours: "did:peer:2.EzDesk") == [Self.root])
  }

  @Test("the keys pinned for our seat come again when one changes")
  func changes() async throws {
    func pin(_ ik: UInt8) async throws {
      try await storage.ratchet.putPeer(
        RatchetPeerRecord(
          ourDid: Self.root, peerDid: Self.ana, peerIk: Data(repeating: ik, count: 32),
          lastInitTime: 0, initSentAt: 0))
    }
    try await pin(1)
    var changes = seats.changes(ours: Self.root).makeAsyncIterator()

    #expect(await changes.next() == [Self.ana: Data(repeating: 1, count: 32)])
    try await pin(2)
    #expect(await changes.next() == [Self.ana: Data(repeating: 2, count: 32)])
  }
}
