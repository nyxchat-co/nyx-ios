import CryptoKit
import Foundation
import NyxFixtures
import NyxFoundation
import NyxProtocol
import Testing

@testable import NyxDomain

/// `WordCode` and `InviteSlotCodec` against `word_code_fixture.json`, whose vectors and parse
/// cases an independent reference wrote and nyx-android reads too.
struct WordCodeTests {
  private let wordCode = WordCode(words: Bip39Wordlist.english)
  private let fixture: JSONObject
  private let seal: JSONObject

  init() throws {
    fixture = try JSONObject(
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

  /// Answers the Argon2id calls the fixture lists with the reference's outputs, and any other call
  /// with a hash of its inputs, so a changed input changes the output as it would with Argon2id.
  private struct FixtureArgon2: Argon2Kdf {
    let table: [String: [UInt8]]

    func derive(secret: SecretBytes, salt: [UInt8], params: Argon2Params) async throws
      -> SecretBytes
    {
      #expect(params == Argon2Params(memoryKib: 65536, iterations: 3, parallelism: 1))
      let key =
        secret.withUnsafeBytes { Array($0).map { String(format: "%02x", $0) }.joined() }
        + "/" + salt.map { String(format: "%02x", $0) }.joined()
      if let out = table[key] { return SecretBytes(copying: out) }
      return SecretBytes(
        copying: Array(SHA256.hash(data: secret.withUnsafeBytes { Data($0) } + salt)))
    }
  }

  private func codec() throws -> InviteSlotCodec {
    let calls = try #require(fixture.optJSONArray("argon2_calls"))
    var table: [String: [UInt8]] = [:]
    for index in 0..<calls.count {
      let call = try #require(calls.optJSONObject(index))
      table[call.optString("secret") + "/" + call.optString("salt")] = [UInt8](
        bytes(call.optString("out")))
    }
    return InviteSlotCodec(argon2: FixtureArgon2(table: table))
  }

  @Test("the word list is the BIP-39 file the fixture was made from")
  func wordlist() throws {
    let file = Data(Bip39Wordlist.fileText.utf8)
    #expect(hex(Data(SHA256.hash(data: file))) == fixture.optString("wordlist_sha256"))
  }

  @Test("a code shows as the fixture's eight words and 18 letters")
  func forms() throws {
    let code = bytes(seal.optString("c"))
    let expected = try #require(seal.optJSONArray("words"))

    #expect(wordCode.words(of: code) == (0..<expected.count).map { expected.optString($0) })
    #expect(wordCode.letters(of: code) == seal.optString("letters"))
  }

  @Test("every typed form reads as the fixture says")
  func parseTable() throws {
    let cases = try #require(fixture.optJSONArray("parse"))
    for index in 0..<cases.count {
      let item = try #require(cases.optJSONObject(index))
      let input = item.optString("input")
      let parsed = wordCode.parse(input)
      switch item.optString("result") {
      case "valid": #expect(parsed == .valid(bytes(item.optString("detail"))), "'\(input)'")
      case "unknown_word":
        #expect(parsed == .unknownWord(position: Int(item.optLong("detail"))), "'\(input)'")
      case "checksum": #expect(parsed == .checksum, "'\(input)'")
      case "length": #expect(parsed == .length, "'\(input)'")
      default: Issue.record("a case the fixture should not have")
      }
    }
  }

  @Test("a payload seals to the fixture's code, slot id and blob, and the blob opens again")
  func sealAndOpen() async throws {
    let codec = try codec()
    let payload = Data(seal.optString("payload").utf8)
    let code = bytes(seal.optString("c"))

    let sealed = try #require(try await codec.seal(payload, nonce: bytes(seal.optString("nonce"))))
    #expect(sealed.code == code)
    #expect(sealed.id == seal.optString("id"))
    #expect(sealed.blob == seal.optString("blob"))
    let keys = try await codec.locate(code)
    #expect(hex(keys.key) == seal.optString("key"))
    #expect(try await codec.open(code: code, keys: keys, blob: sealed.blob) == payload)
  }

  @Test("a blob opens under no other code and with no flipped byte")
  func tampering() async throws {
    let codec = try codec()
    let code = bytes(seal.optString("c"))
    let blob = seal.optString("blob")
    var other = code
    other[0] &+= 1
    var raw = try #require(Base64Url.decode(blob))
    raw[100] ^= 1

    #expect(
      try await codec.open(code: code, keys: try await codec.locate(other), blob: blob) == nil)
    #expect(
      try await codec.open(
        code: code, keys: try await codec.locate(code), blob: Base64Url.encode(raw)) == nil)
  }

  @Test("a payload past 3070 bytes makes no code")
  func tooLong() async throws {
    let codec = try codec()
    #expect(try await codec.seal(Data(count: InviteSlotCodec.maxPayload + 1)) == nil)
  }

  @Test("a paste is read only as far as the input bound")
  func inputIsBounded() {
    let words = "furnace prefer entire title organ flower miracle someone"
    let padded = String(repeating: " ", count: AppConstants.Invite.maxCodeInput) + words

    #expect(wordCode.parse(padded) == .length)
    guard case .valid = wordCode.parse(words) else {
      Issue.record("The words alone should read")
      return
    }
  }

  @Test("a payload is read only with a DID, keys and a key that hashes to kh, and no name")
  func payload() throws {
    let text = seal.optString("payload")
    #expect(InviteCodePayload.parse(Data(text.utf8))?.kem.count == 1184)

    var named = try JSONObject(parsing: text)
    named.put("name", "Sara")
    #expect(InviteCodePayload.parse(Data(try #require(named.serialized()).utf8)) == nil)
    var otherKem = try JSONObject(parsing: text)
    otherKem.put("kem", Base64Url.encode(Data(count: 1184)))
    #expect(InviteCodePayload.parse(Data(try #require(otherKem.serialized()).utf8)) == nil)
    #expect(InviteCodePayload.parse(Data("not json".utf8)) == nil)
  }
}
