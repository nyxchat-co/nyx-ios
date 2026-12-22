import CryptoKit
import Foundation
import NyxDomain
import NyxFoundation
import NyxTestSupport
import Testing

@testable import NyxSecurity

/// The PIN's KEK: Argon2id over the PIN, a MAC under the device's PIN key over that, and an HKDF
/// over both. Ported from nyx-android's `PinKekTest`, all but the low-RAM half of
/// `the cost is the shipped one, and lower on a low-RAM device`: the cost does not drop on a
/// device with little memory, as the defence is the MAC key and not the cost (`PinKek`'s doc).
///
/// The known-answer tests check the composition against KEKs computed outside the app, with
/// OpenSSL's Argon2id, HMAC-SHA256 and HKDF-SHA256 (`KekVectors`); the same vectors run over the
/// real Argon2 in `KekEndToEndTests`.
@Suite(.timeLimit(.minutes(1)))
struct PinKekTests {
  private let argon2 = FakeArgon2Kdf()
  private let macKey = InMemoryPinMacKey()
  private static let pin = "123456"

  private var kek: PinKek { PinKek(argon2: argon2, macKey: macKey) }

  private func header(
    salt: [UInt8] = [UInt8](repeating: 1, count: 16), memoryKib: UInt32 = 65_536
  ) -> VaultHeader {
    VaultHeader(flags: 0, memoryKib: memoryKib, iterations: 3, parallelism: 1, pinSalt: salt)
  }

  private func derive(
    pin: String = pin, header: VaultHeader? = nil, createKey: Bool = true, kek: PinKek? = nil
  ) async throws -> [UInt8]? {
    try await deriveBoth(pin: pin, header: header, createKey: createKey, kek: kek)?.pin
  }

  /// The PIN KEK and the duress KEK, as bytes.
  private func deriveBoth(
    pin: String = pin, header: VaultHeader? = nil, createKey: Bool = true, kek: PinKek? = nil
  ) async throws -> (pin: [UInt8], duress: [UInt8])? {
    let keks = try await (kek ?? self.kek).derive(
      pin: pin, header: header ?? self.header(), createKey: createKey)
    defer { keks?.wipe() }
    return keks.map { ($0.pin.bytes, $0.duress.bytes) }
  }

  @Test("the duress KEK differs from the PIN KEK, is 32 bytes and is deterministic")
  func duressKek() async throws {
    let first = try #require(try await deriveBoth())
    let second = try #require(try await deriveBoth())

    #expect(first.duress.count == 32)
    #expect(first.duress != first.pin)
    #expect(first.duress == second.duress)
    #expect(try await deriveBoth(pin: "654321")?.duress != first.duress)
  }

  @Test("both KEKs come from one Argon2 run and one MAC of it")
  func oneRunTwoKeks() async throws {
    _ = try await deriveBoth()

    #expect(argon2.calls.count == 1)
    #expect(macKey.inputs.count == 1)
  }

  @Test("the duress KEK is HKDF-SHA256 of the same input with the info nyx-duress-v1")
  func duressInfo() async throws {
    let answer = (0..<32).map { UInt8(0x40 + $0) }
    argon2.answer(answer)
    let derived = try #require(try await deriveBoth())
    let h = try #require(macKey.expectedMac(answer))
    let ikm = SymmetricKey(data: answer + h)
    let salt = [UInt8](repeating: 1, count: 16)

    func expected(_ info: String) -> [UInt8] {
      HKDF<SHA256>.deriveKey(
        inputKeyMaterial: ikm, salt: salt, info: Array(info.utf8), outputByteCount: 32
      ).withUnsafeBytes { Array($0) }
    }
    #expect(derived.pin == expected("nyx-kek-v1"))
    #expect(derived.duress == expected("nyx-duress-v1"))
  }

  @Test("both KEKs are wiped by the caller, and nothing else of the derivation is left")
  func bothWiped() async throws {
    let keks = try #require(
      try await kek.derive(pin: Self.pin, header: header(), createKey: true))
    #expect(!isWiped(keks.pin) && !isWiped(keks.duress))

    keks.wipe()

    #expect(isWiped(keks.pin) && isWiped(keks.duress))
    for secret in argon2.secrets + argon2.outputs { #expect(isWiped(secret)) }
  }

  @Test("destroying the key drops the PIN key, so no KEK can be derived again")
  func destroyKey() async throws {
    _ = try await derive()
    try kek.destroyKey()

    #expect(macKey.destroyed == 1)
    #expect(try await derive(createKey: false) == nil)
  }

  @Test("the same PIN, salt and key give the same KEK")
  func deterministic() async throws {
    let first = try await derive()
    let second = try await derive()

    #expect(first?.count == 32)
    #expect(first == second)
  }

  @Test("a different PIN, salt, cost or PIN key gives a different KEK")
  func differentInputs() async throws {
    let base = try await derive()

    #expect(try await derive(pin: "654321") != base)
    #expect(try await derive(header: header(salt: [UInt8](repeating: 2, count: 16))) != base)
    #expect(try await derive(header: header(memoryKib: 32_768)) != base)

    // A copied vault on another device has another PIN key
    let other = PinKek(argon2: argon2, macKey: InMemoryPinMacKey())
    #expect(try await derive(kek: other) != base)
  }

  @Test("a missing PIN key is nil on unlock and is never generated")
  func missingKey() async throws {
    #expect(!macKey.hasKey)

    let result = try await derive(createKey: false)

    #expect(result == nil)
    #expect(macKey.keysGenerated == 0)
  }

  @Test("creating derives the key when there is none")
  func creatingMakesTheKey() async throws {
    _ = try await derive(createKey: true)

    #expect(macKey.keysGenerated == 1)
    #expect(try await derive(createKey: false) != nil)
  }

  @Test("a failing Keychain is an error, never a KEK")
  func failingKeychain() async throws {
    _ = try macKey.macCreatingKey(SecretBytes(copying: [1]))
    macKey.keychainFails = true

    await #expect(throws: KeychainError.self) { _ = try await derive(createKey: false) }
  }

  @Test("every intermediate buffer is wiped")
  func buffersWiped() async throws {
    // When
    _ = try await derive()

    // Then - the PIN bytes handed to Argon2, its output, and the MAC input are all wiped
    #expect(argon2.secrets.count == 1)
    #expect(argon2.secrets.allSatisfy(isWiped), "PIN bytes left in memory")
    #expect(argon2.outputs.allSatisfy(isWiped), "Argon2 output left in memory")
    #expect(macKey.inputs.allSatisfy(isWiped), "MAC input left in memory")
  }

  @Test("an Argon2 failure reaches the caller and leaves nothing behind")
  func argon2Failure() async throws {
    argon2.fail(with: TestFailure("no native library"))

    await #expect(throws: TestFailure("no native library")) { _ = try await derive() }

    #expect(argon2.secrets.allSatisfy(isWiped))
    #expect(macKey.inputs.isEmpty)
  }

  @Test("the cost is the shipped one")
  func shippedCost() {
    #expect(PinKek.defaultParams.memoryKib == 65_536)
    #expect(PinKek.defaultParams.iterations == 3)
    #expect(PinKek.defaultParams.parallelism == 1)
  }

  @Test("Argon2 gets the cost from the header")
  func costFromTheHeader() async throws {
    _ = try await derive(header: header(memoryKib: 16_384))

    #expect(argon2.params == [Argon2Params(memoryKib: 16_384, iterations: 3, parallelism: 1)])
  }

  // MARK: Not on Android

  @Test("the PIN is normalised to NFKC before it reaches Argon2")
  func normalisedPin() async throws {
    _ = try await derive(pin: "①②③④⑤⑥")

    #expect(argon2.calls.map(\.secret) == [Array("123456".utf8)])
  }

  @Test("Argon2 gets the header's salt")
  func saltFromTheHeader() async throws {
    let salt = (0..<16).map { UInt8($0) }

    _ = try await derive(header: header(salt: salt))

    #expect(argon2.calls.map(\.salt) == [salt])
  }

  @Test(
    "gives the KEK computed outside the app, from the key Argon2 answers and the PIN key",
    arguments: KekVectors.all)
  func literalVector(vector: KekVectors.Vector) async throws {
    // Given - Argon2 answers its known `a`, and the PIN key is the vector's key
    argon2.answer(vector.a)
    let kek = PinKek(argon2: argon2, macKey: FixedPinMacKey(key: KekVectors.macKey))

    // When
    let derived = try await derive(
      pin: vector.pin, header: vector.header, createKey: false, kek: kek)

    // Then - the MAC and the HKDF of the vector, byte for byte
    #expect(derived == vector.kek)
    #expect(argon2.calls.map(\.params) == [vector.header.argon2])
    #expect(argon2.calls.map(\.salt) == [KekVectors.salt])
  }
}

/// KEKs computed outside the app: Argon2id with OpenSSL for `a`, then `h = HMAC-SHA256(macKey, a)`
/// and `KEK = HKDF-SHA256(ikm = a || h, salt, info "nyx-kek-v1", 32)`.
enum KekVectors {
  struct Vector: Sendable, CustomTestStringConvertible {
    let pin: String
    let memoryKib: UInt32
    let iterations: UInt8
    let a: [UInt8]
    let h: [UInt8]
    let kek: [UInt8]

    var header: VaultHeader {
      VaultHeader(
        flags: 0, memoryKib: memoryKib, iterations: iterations, parallelism: 1,
        pinSalt: KekVectors.salt)
    }

    var testDescription: String { "\(pin) at m=\(memoryKib) t=\(iterations)" }
  }

  /// The salt, bytes 0 to 15.
  static let salt = (0..<16).map { UInt8($0) }

  /// The PIN key, bytes 0x20 to 0x3f.
  static let macKey = (0..<32).map { UInt8(0x20 + $0) }

  static let all = [
    Vector(
      pin: "123456", memoryKib: 65_536, iterations: 3,
      a: hex("9b0a9f24be07d83998f657d86a216621de37af21b9d3133fab03035e94fd58ec"),
      h: hex("d0c6b66c3bb8ef9f9e6c92a9aee31fe249529cf89d645f74965df054e4c452db"),
      kek: hex("09ba73f69d1da1717027f4da9b2f3a8a9b77205c4fddf2e36ef2162bb1afd618")),
    // The NFKC form of the circled digits is the plain PIN's, so it has the plain PIN's KEK
    Vector(
      pin: "①②③④⑤⑥", memoryKib: 65_536, iterations: 3,
      a: hex("9b0a9f24be07d83998f657d86a216621de37af21b9d3133fab03035e94fd58ec"),
      h: hex("d0c6b66c3bb8ef9f9e6c92a9aee31fe249529cf89d645f74965df054e4c452db"),
      kek: hex("09ba73f69d1da1717027f4da9b2f3a8a9b77205c4fddf2e36ef2162bb1afd618")),
  ]

  static func hex(_ text: String) -> [UInt8] {
    stride(from: 0, to: text.count, by: 2).map { offset in
      let start = text.index(text.startIndex, offsetBy: offset)
      return UInt8(text[start..<text.index(start, offsetBy: 2)], radix: 16) ?? 0
    }
  }
}

/// A `PinMacKey` with a key of the test's choosing, for the known-answer tests.
struct FixedPinMacKey: PinMacKey {
  let key: [UInt8]

  func macCreatingKey(_ data: SecretBytes) throws -> SecretBytes { mac(data) }

  func macWithExistingKey(_ data: SecretBytes) throws -> SecretBytes? { mac(data) }

  func destroyKey() throws {}

  private func mac(_ data: SecretBytes) -> SecretBytes {
    data.withUnsafeBytes {
      SecretBytes(copying: HMAC<SHA256>.authenticationCode(for: $0, using: SymmetricKey(data: key)))
    }
  }
}

/// Whether every byte of `secret` is zero.
func isWiped(_ secret: SecretBytes) -> Bool {
  secret.withUnsafeBytes { $0.allSatisfy { $0 == 0 } }
}
