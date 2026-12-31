import Foundation
import NyxPersistence
import Testing

@testable import NyxData

/// Which root a linked device asks for a session from one of its DIDs: none until the root's own
/// signed list names that DID.
@Suite(.timeLimit(.minutes(1)))
struct OwnRootNamingTests {
  private static let root = "did:peer:2.EzRoot"
  private static let ours = "did:peer:2.EzOurDid"

  enum Listed: CaseIterable {
    case noList, withoutUs, withUs, onTheMainDevice
  }

  @Test(
    "the root is named once its list names the DID, on a linked device", arguments: Listed.allCases)
  func named(_ listed: Listed) async throws {
    let db = try TestDatabase()
    try await db.deviceStore.putThisDevice(
      DeviceRecord(
        rootDid: Self.root, deviceDid: Self.ours, ik: Data(repeating: 1, count: 32),
        thisDevice: true))
    if listed != .onTheMainDevice {
      try await db.deviceStore.putOwnDevice(
        OwnDeviceRecord(
          id: "main", name: "phone", platform: "ios", main: true, linkOurDid: "m-ours",
          linkPeerDid: "m-peer"))
    }
    if listed != .noList {
      let named = listed == .withoutUs ? ["did:peer:2.EzOther"] : [Self.ours]
      try await db.deviceStore.putList(
        DeviceListRecord(
          rootDid: Self.root, own: true, version: 1, tag: "t",
          blob: FakeDeviceVerifier.blob(root: Self.root, version: 1, devices: named)))
    }

    let root = try await db.devices.rootNaming(Self.ours)

    #expect(root == (listed == .withUs ? Self.root : nil))
  }
}
