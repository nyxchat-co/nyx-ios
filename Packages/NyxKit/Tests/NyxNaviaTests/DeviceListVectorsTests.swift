import Foundation
@preconcurrency import Navia
import NyxDomain
import NyxFixtures
import NyxFoundation
import NyxProtocol
import NyxTestSupport
import Testing

@testable import NyxNavia

/// The known-answer file of the signed device list (`devices_kat.json`, the file navia's own tests
/// replay), through `NaviaManager` over the real bindings: the root's signature is checked against
/// the key in its own DID, so no secret is held.
@Suite(.serialized, .timeLimit(.minutes(2)))
struct DeviceListVectorsTests {
  private struct Root: Decodable { let did: String }

  private struct Device: Decodable {
    let did: String
    let ik: String
  }

  private struct Signed: Decodable {
    let version: UInt32
    let devices: [Device]
    let blobB64url: String
    let tagB64url: String

    enum CodingKeys: String, CodingKey {
      case version, devices
      case blobB64url = "blob_b64url"
      case tagB64url = "tag_b64url"
    }
  }

  private struct Vectors: Decodable {
    let root: Root
    let otherRoot: Root
    let list: Signed

    enum CodingKeys: String, CodingKey {
      case root, list
      case otherRoot = "other_root"
    }
  }

  private let folder = TemporaryFolder("NyxNaviaDeviceListTests")

  private func vectors() throws -> Vectors {
    try JSONDecoder().decode(Vectors.self, from: Fixtures.data("devices_kat.json"))
  }

  private func manager() async throws -> NaviaManager {
    let manager = NaviaManager(
      keyGate: KeyGate.opened(.testKeys(naviaSeed: [UInt8](repeating: 9, count: 32))),
      mediatorOrigin: MediatorOriginConfig(origin: nil),
      storage: NaviaStorage(directory: folder.url))
    try await manager.initialize()
    return manager
  }

  @Test("the list the vector signs verifies under its root, with its version, devices and tag")
  func verifiesTheKnownList() async throws {
    let kat = try vectors()
    let blob = try #require(Base64Url.decode(kat.list.blobB64url))

    let verified = try await (try await manager()).verifyDeviceListIfOpen(
      blob: Data(blob), expectedRoot: kat.root.did)

    #expect(verified.version == kat.list.version)
    #expect(verified.rootDid == kat.root.did)
    #expect(verified.devices.map(\.did) == kat.list.devices.map(\.did))
    #expect(verified.devices.map(\.ik.count) == [32, 32])
    #expect(verified.tag == kat.list.tagB64url)
  }

  @Test("a list is refused under any other root than the one that signed it")
  func refusesAnotherRoot() async throws {
    let kat = try vectors()
    let blob = try #require(Base64Url.decode(kat.list.blobB64url))

    await #expect(throws: DidCommError.self) {
      _ = try await (try await manager()).verifyDeviceListIfOpen(
        blob: Data(blob), expectedRoot: kat.otherRoot.did)
    }
  }

  @Test("a list with a changed byte does not verify")
  func refusesAChangedByte() async throws {
    let kat = try vectors()
    var blob = Data(try #require(Base64Url.decode(kat.list.blobB64url)))
    blob[blob.count - 1] ^= 1

    await #expect(throws: DidCommError.self) {
      _ = try await (try await manager()).verifyDeviceListIfOpen(
        blob: blob, expectedRoot: kat.root.did)
    }
  }
}
