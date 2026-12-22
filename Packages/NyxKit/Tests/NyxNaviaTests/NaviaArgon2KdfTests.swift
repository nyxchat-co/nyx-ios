import Foundation
@preconcurrency import Navia
import NyxDomain
import NyxFixtures
import NyxFoundation
import Testing

@testable import NyxNavia

/// `NaviaArgon2Kdf` over the real Navia binary: the one Argon2id derivation of the app, which the
/// vault's KEK stretches the PIN with. The known answer is Navia's own, from its
/// `backup_export_test.rs` (`correct horse battery staple`, the salt `0...15`, m 65536, t 3, p 1),
/// so a change of the binary, of the binding or of the argument order turns this red. The PIN's
/// two KEK vectors, which go through this derivation, are in `PinKekTests`.
@Suite(.timeLimit(.minutes(1)))
struct NaviaArgon2KdfTests {
  private static let salt = (0..<16).map { UInt8($0) }
  private static let cost = Argon2Params(memoryKib: 65536, iterations: 3, parallelism: 1)
  private static let knownAnswer =
    "0d1a3c6523c8f06e4e0af9c515aa5b5448cfebd6838f2d52c3d8b6ef8ddc3c2e"

  private func derive(
    _ secret: String = "correct horse battery staple", salt: [UInt8] = Self.salt,
    cost: Argon2Params = Self.cost
  ) async throws -> [UInt8] {
    let secret = SecretBytes(copying: Array(secret.utf8))
    defer { secret.wipe() }
    let key = try await NaviaArgon2Kdf().derive(secret: secret, salt: salt, params: cost)
    defer { key.wipe() }
    return key.withUnsafeBytes { Array($0) }
  }

  private func hex(_ bytes: [UInt8]) -> String {
    bytes.map { String(format: "%02x", $0) }.joined()
  }

  @Test("the key is Navia's known answer, 32 bytes")
  func knownAnswer() async throws {
    let key = try await derive()

    #expect(key.count == NaviaArgon2Kdf.keyBytes)
    #expect(hex(key) == Self.knownAnswer)
  }

  /// The fixture's cost and salt are the known answer's: the salt `0...15`, m 65536, t 3, p 1.
  @Test("a recovery phrase derives the key nyx-android's fixture holds for it")
  func recoveryPhraseKeys() async throws {
    struct Fixture: Decodable {
      struct Vector: Decodable {
        let phrase: String
        let key: String
      }
      let vectors: [Vector]
    }
    let fixture = try JSONDecoder().decode(
      Fixture.self, from: Fixtures.data("recovery_phrase_fixture.json"))

    for vector in fixture.vectors {
      #expect(hex(try await derive(vector.phrase)) == vector.key)
    }
  }

  @Test("the PIN's stretch is the one the KEK vectors start from")
  func pinStretch() async throws {
    // `a` of the first vector in `PinKekTests` (OpenSSL's Argon2id), at the PIN's cost
    let key = try await derive("123456")

    #expect(hex(key) == "9b0a9f24be07d83998f657d86a216621de37af21b9d3133fab03035e94fd58ec")
  }

  @Test("the same input gives the same key, and a changed secret, salt or cost another")
  func everyInputMatters() async throws {
    let base = try await derive()

    #expect(try await derive() == base)
    #expect(try await derive("correct horse battery stapl3") != base)
    #expect(try await derive(salt: Self.salt.reversed()) != base)
    #expect(
      try await derive(cost: Argon2Params(memoryKib: 65536, iterations: 4, parallelism: 1)) != base)
    #expect(
      try await derive(cost: Argon2Params(memoryKib: 131_072, iterations: 3, parallelism: 1))
        != base)
  }

  @Test("an empty secret and a short salt are refused by Navia, as Navia's error")
  func refusedInputs() async {
    await #expect {
      try await derive("")
    } throws: {
      $0 is DidCommError
    }
    await #expect {
      try await derive(salt: [UInt8](repeating: 1, count: 15))
    } throws: {
      $0 is DidCommError
    }
  }

  @Test(
    "a cost outside Navia's range is refused, and so is one that does not fit 32 bits",
    arguments: [
      // Below the floor: 64 MiB and three passes
      Argon2Params(memoryKib: 8192, iterations: 1, parallelism: 1),
      Argon2Params(memoryKib: 8192, iterations: 3, parallelism: 1),
      Argon2Params(memoryKib: 32768, iterations: 3, parallelism: 1),
      Argon2Params(memoryKib: 65535, iterations: 3, parallelism: 1),
      Argon2Params(memoryKib: 65536, iterations: 2, parallelism: 1),
      Argon2Params(memoryKib: 65536, iterations: 1, parallelism: 1),
      Argon2Params(memoryKib: 131_072, iterations: 2, parallelism: 1),
      // Above the ceilings, and a lane count out of 1...4
      Argon2Params(memoryKib: 262_145, iterations: 3, parallelism: 1),
      Argon2Params(memoryKib: 65536, iterations: 11, parallelism: 1),
      Argon2Params(memoryKib: 65536, iterations: 3, parallelism: 0),
      Argon2Params(memoryKib: 65536, iterations: 3, parallelism: 5),
      Argon2Params(memoryKib: 1 << 33, iterations: 3, parallelism: 1),
      Argon2Params(memoryKib: -1, iterations: 3, parallelism: 1),
    ])
  func refusedCosts(cost: Argon2Params) async {
    await #expect {
      try await derive(cost: cost)
    } throws: {
      $0 is DidCommError
    }
  }

  @Test("the derivation runs off the main actor, whatever actor asks")
  @MainActor
  func runsOffTheMainActor() async throws {
    // Asked from the main actor, the derivation returns and the main actor is free in between:
    // a task on it runs while the derivation is in flight
    let ran = Task { @MainActor in true }
    let key = try await derive(cost: Argon2Params(memoryKib: 65536, iterations: 3, parallelism: 1))

    #expect(key.count == 32)
    #expect(await ran.value)
  }
}
