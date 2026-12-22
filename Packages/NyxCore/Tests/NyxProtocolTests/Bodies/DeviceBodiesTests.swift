import Foundation
import NyxFixtures
import NyxFoundation
import Testing

@testable import NyxProtocol

/// The device frames and the member that names a device list, against the bodies of navia's
/// `docs/protocol.md` (7.6) and the known-answer list of `devices_kat.json`.
struct DeviceBodiesTests {
  static let spare = SpareBundle(
    otk: Data(repeating: 2, count: 32), kem: Data(repeating: 3, count: PeerBundle.kemBytes),
    caps: 0xA5)

  private struct Vectors: Decodable {
    struct Root: Decodable { let did: String }
    struct Device: Decodable { let did: String }
    struct Signed: Decodable {
      let devices: [Device]
      let blobB64url: String
      enum CodingKeys: String, CodingKey {
        case devices
        case blobB64url = "blob_b64url"
      }
    }
    let root: Root
    let list: Signed
  }

  @Test("the root a known-answer list names is the root that signed it")
  func readsTheRootOfTheKnownAnswerList() throws {
    let kat = try JSONDecoder().decode(Vectors.self, from: Fixtures.data("devices_kat.json"))
    let blob = try #require(Base64Url.decode(kat.list.blobB64url))

    #expect(DeviceListBlob.rootDid(of: blob) == kat.root.did)
  }

  @Test("the devices a known-answer list names are read in order, and a cut blob names none")
  func readsTheDevicesOfTheKnownAnswerList() throws {
    let kat = try JSONDecoder().decode(Vectors.self, from: Fixtures.data("devices_kat.json"))
    let blob = try #require(Base64Url.decode(kat.list.blobB64url))

    #expect(DeviceListBlob.devices(of: blob) == kat.list.devices.map(\.did))
    #expect(DeviceListBlob.devices(of: blob.prefix(blob.count - 90)).isEmpty)
  }

  @Test("a blob that is no list, or ends inside the root, names no root")
  func refusesAShortBlob() {
    #expect(DeviceListBlob.rootDid(of: Data("NYXE".utf8)) == nil)
    #expect(
      DeviceListBlob.rootDid(of: Data([0x4E, 0x59, 0x58, 0x44, 1, 0, 0, 0, 1, 0, 9, 0x64])) == nil)
  }

  @Test("a spare reads back what a device parked, and a short ML-KEM key is no spare")
  func spareRoundTrip() throws {
    let body = Self.spare.encoded()
    var short = body
    short.put(PeerBundle.fieldKem, Base64Url.encode(Data(repeating: 3, count: 10)))

    #expect(SpareBundle.decode(body: .object(body)) == Self.spare)
    #expect(SpareBundle.decode(body: .object(short)) == nil)
  }

  @Test("a spare joins the identity key the list pins into a whole bundle")
  func spareBecomesABundle() {
    let ik = Data(repeating: 9, count: 32)

    let bundle = Self.spare.bundle(ik: ik)

    #expect(bundle.ik == ik)
    #expect(bundle.otk == Self.spare.otk)
    #expect(SpareBundle(bundle) == Self.spare)
  }

  @Test("a devices body reads back its list and the bundles that are whole")
  func devicesRoundTrip() throws {
    let body = DevicesBody(
      list: Data([1, 2, 3]), bundles: [.init(owner: "did:peer:2.EzPhone", spare: Self.spare)])
    var encoded = body.encoded()
    var entries = try #require(encoded.optJSONArray(DevicesBody.fieldBundles))
    entries.put(.object(JSONObject([DevicesBody.fieldOwner: .string("did:peer:2.EzBroken")])))
    encoded.put(DevicesBody.fieldBundles, entries)

    #expect(DevicesBody.decode(.object(encoded)) == body)
  }

  @Test("a devices body with no list reads as none")
  func devicesWithoutAList() {
    #expect(DevicesBody.decode(.object(JSONObject())) == nil)
  }
}
