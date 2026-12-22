import Foundation
import NyxFoundation
import Testing

@testable import NyxProtocol

/// The `did-rebind` body: the new mailbox DID and its whole bundle, the ML-KEM key included.
struct DidRebindBodyTests {
  static let did = "did:peer:2.Ez6LSmailboxnew"
  static let ik = JSONValue.string(Base64Url.encode(Data(repeating: 1, count: 32)))
  static let otk = JSONValue.string(Base64Url.encode(Data(repeating: 2, count: 32)))
  static let bundle = PeerBundle(
    ik: Data(repeating: 1, count: 32), otk: Data(repeating: 2, count: 32),
    kem: Data(repeating: 3, count: 1184), caps: 0)

  @Test("a rebind with a whole bundle reads back what the sender encoded")
  func roundTrip() throws {
    let body = DidRebindBody.encoded(did: Self.did, bundle: Self.bundle)

    let read = try #require(DidRebindBody.decode(.object(body)))

    #expect(read.did == Self.did)
    #expect(read.bundle == Self.bundle)
  }

  @Test(
    "a bundle without the post-quantum key, or with a broken one, reads as none",
    arguments: [
      ["ik": DidRebindBodyTests.ik, "otk": DidRebindBodyTests.otk, "caps": 0],
      ["ik": DidRebindBodyTests.ik, "otk": DidRebindBodyTests.otk, "kem": "AwMD", "caps": 0],
    ] as [JSONValue])
  func refusesAClassicalBundle(rk: JSONValue) throws {
    let body = JSONObject([DidRebindBody.fieldDid: .string(Self.did), DidRebindBody.fieldRk: rk])

    #expect(try #require(DidRebindBody.decode(.object(body))).bundle == nil)
  }

  @Test("a rebind carries the device list under the new DID, and one with none reads none")
  func carriesDevices() throws {
    let list = Data([1, 2, 3, 4])

    let with = try #require(
      DidRebindBody.decode(
        .object(DidRebindBody.encoded(did: Self.did, bundle: Self.bundle, devices: list))))
    let without = try #require(
      DidRebindBody.decode(.object(DidRebindBody.encoded(did: Self.did, bundle: Self.bundle))))

    #expect(with.devices == list)
    #expect(without.devices == nil)
  }

  @Test("a rebind with no DID reads no DID")
  func readsNoDid() throws {
    var body = DidRebindBody.encoded(did: Self.did, bundle: Self.bundle)
    body[DidRebindBody.fieldDid] = ""

    #expect(try #require(DidRebindBody.decode(.object(body))).did == nil)
  }
}
