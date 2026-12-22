import Foundation
import NyxDomain
import NyxFixtures
import NyxFoundation
import NyxProtocol
import Testing

@testable import NyxNavia

/// `word_code_fixture.json`, the vectors an independent reference wrote, through `InviteSlotCodec`
/// on Navia's real Argon2id: the code, slot id, key and blob must be the reference's, byte for
/// byte. The unit tests of the codec answer the derivation from a table; this is the one place it
/// runs for real, at 64 MiB and three passes.
@Suite(.timeLimit(.minutes(2)))
struct WordCodeVectorsTests {
  private let seal: JSONObject
  private let codec = InviteSlotCodec(argon2: NaviaArgon2Kdf())

  init() throws {
    let fixture = try JSONObject(
      parsing: String(decoding: Fixtures.data("word_code_fixture.json"), as: UTF8.self))
    seal = try #require(fixture.optJSONObject("seal"))
  }

  private func bytes(_ hex: String) -> Data {
    Data(
      stride(from: 0, to: hex.count, by: 2).map {
        UInt8(
          hex[
            hex.index(hex.startIndex, offsetBy: $0)..<hex.index(hex.startIndex, offsetBy: $0 + 2)],
          radix: 16)!
      })
  }

  private func hex(_ data: Data) -> String { data.map { String(format: "%02x", $0) }.joined() }

  @Test("a payload seals to the reference's code, slot id and blob")
  func sealsToTheReference() async throws {
    let payload = Data(seal.optString("payload").utf8)

    let sealed = try #require(try await codec.seal(payload, nonce: bytes(seal.optString("nonce"))))

    #expect(sealed.code == bytes(seal.optString("c")))
    #expect(sealed.id == seal.optString("id"))
    #expect(sealed.blob == seal.optString("blob"))
  }

  @Test("the reference's code locates its slot and opens its blob to the payload")
  func opensTheReference() async throws {
    let code = bytes(seal.optString("c"))

    let keys = try await codec.locate(code)

    #expect(keys.id == seal.optString("id"))
    #expect(hex(keys.key) == seal.optString("key"))
    #expect(
      try await codec.open(code: code, keys: keys, blob: seal.optString("blob"))
        == Data(seal.optString("payload").utf8))
  }
}
