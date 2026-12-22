import Foundation
import NyxFixtures

/// The `nyx-blob-1` vectors shared with nyx-android and the organisation gateway (`blob_fixture.json`,
/// `docs/protocols/attachments.md`, "Blob format `nyx-blob-1`"). The port of nyx-android's test
/// `BlobFixture`.
///
/// `Tests/Fixtures/blob_fixture.json` is nyx-android's `app/src/test/resources/blob_fixture.json`
/// byte for byte, and the gateway commits the same file, so a drift between the implementations
/// fails one of the test suites. `BlobFixtureTests` checks `BlobCipher` against it.
struct BlobFixture: Sendable {
  static let resource = "blob_fixture.json"

  /// The fixture, read once; every test that needs it takes it from here.
  static let shared = Result { try BlobFixture(bytes: Fixtures.data(resource)) }

  struct Positive: Sendable, CustomStringConvertible {
    let name: String
    let key: Data
    let salt: Data
    let size: Int
    let paddedSize: Int
    let chunkCount: Int
    let ciphertextSize: Int
    let plaintext: Data?
    let prk: Data
    let encryptionKey: Data
    let commitment: Data
    let header: Data
    let digest: Data
    let digestB64Url: String
    let keyB64Url: String
    let objectBytes: Data?

    /// The content this case encrypts, from the fixture's generator.
    func content() -> Data { NyxBlobReference.content(size) }

    var description: String { name }
  }

  struct Negative: Sendable, CustomStringConvertible {
    let name: String
    let base: String
    let key: Data
    let size: Int64
    let paddedSize: Int64
    let digest: Data
    let ops: [Op]
    let objectSha256: Data
    let expectedError: String
    let expectedChunk: Int?

    var description: String { name }
  }

  /// One step of the fixture's `mutations` vocabulary, with the members its kind uses.
  struct Op: Decodable, Sendable {
    struct Patch: Decodable, Sendable {
      let offset: Int
      let value: Int
    }

    let op: String
    let length: Int?
    let hex: String?
    let offset: Int?
    let bit: Int?
    let value: Int?
    let first: Int?
    let second: Int?
    let from: Int?
    let to: Int?
    let finalFlags: [Int]?
    let plaintextPatch: Patch?

    enum CodingKeys: String, CodingKey {
      case op, length, hex, offset, bit, value, first, second, from, to
      case finalFlags = "final_flags"
      case plaintextPatch = "plaintext_patch"
    }
  }

  struct UnknownOp: Error, CustomStringConvertible {
    let name: String
    var description: String { "Unknown fixture op \(name)" }
  }

  struct MissingMember: Error, CustomStringConvertible {
    let op: String
    var description: String { "Fixture op \(op) lacks a member it needs" }
  }

  struct NoSuchCase: Error, CustomStringConvertible {
    let name: String
    var description: String { "No positive case \(name)" }
  }

  /// The file exactly as committed.
  let bytes: Data
  let format: String
  let positive: [Positive]
  let negative: [Negative]

  init(bytes: Data) throws {
    let root = try JSONDecoder().decode(Root.self, from: bytes)
    self.bytes = bytes
    format = root.format
    positive = try root.positive.map { raw in
      Positive(
        name: raw.name,
        key: try NyxBlobReference.unhex(raw.keyHex),
        salt: try NyxBlobReference.unhex(raw.saltHex),
        size: raw.size,
        paddedSize: raw.paddedSize,
        chunkCount: raw.chunkCount,
        ciphertextSize: raw.ctSize,
        plaintext: try raw.plaintextHex.map(NyxBlobReference.unhex),
        prk: try NyxBlobReference.unhex(raw.prkHex),
        encryptionKey: try NyxBlobReference.unhex(raw.kEncHex),
        commitment: try NyxBlobReference.unhex(raw.commitmentHex),
        header: try NyxBlobReference.unhex(raw.headerHex),
        digest: try NyxBlobReference.unhex(raw.digestHex),
        digestB64Url: raw.digestB64Url,
        keyB64Url: raw.keyB64Url,
        objectBytes: try raw.objectHex.map(NyxBlobReference.unhex)
      )
    }
    negative = try root.negative.map { raw in
      Negative(
        name: raw.name,
        base: raw.base,
        key: try NyxBlobReference.unhex(raw.keyHex),
        size: raw.size,
        paddedSize: raw.paddedSize,
        digest: try NyxBlobReference.unhex(raw.digestHex),
        ops: raw.ops,
        objectSha256: try NyxBlobReference.unhex(raw.objectSha256Hex),
        expectedError: raw.expectedError,
        expectedChunk: raw.expectedChunk
      )
    }
  }

  func positive(named name: String) throws -> Positive {
    guard let found = positive.first(where: { $0.name == name }) else {
      throw NoSuchCase(name: name)
    }
    return found
  }

  /// The object of `negative`: its base case's object with every op applied in order.
  ///
  /// `baseObject` is the honest object of the base case, which `BlobFixtureTests` has already
  /// checked against the fixture. The ops are the fixture's `mutations` vocabulary.
  func build(_ negative: Negative, baseObject: Data) throws -> Data {
    let base = try positive(named: negative.base)
    var bytes = Data(baseObject)
    for op in negative.ops {
      bytes = try apply(op, to: bytes, base: base)
    }
    return bytes
  }

  func apply(_ op: Op, to input: Data, base: Positive) throws -> Data {
    func member<T>(_ value: T?) throws -> T {
      guard let value else { throw MissingMember(op: op.op) }
      return value
    }
    var bytes = Data(input)
    switch op.op {
    case "truncate":
      return bytes.prefix(try member(op.length))
    case "append":
      return bytes + (try NyxBlobReference.unhex(member(op.hex)))
    case "flip_bit":
      let offset = try member(op.offset)
      bytes[offset] ^= UInt8(1 << (try member(op.bit)))
      return bytes
    case "set_byte":
      bytes[try member(op.offset)] = UInt8(try member(op.value))
      return bytes
    case "swap_chunks":
      let first = chunkRange(try member(op.first))
      let second = chunkRange(try member(op.second))
      bytes.replaceSubrange(first, with: input[second])
      bytes.replaceSubrange(second, with: input[first])
      return bytes
    case "copy_chunk":
      let from = chunkRange(try member(op.from))
      let to = chunkRange(try member(op.to))
      bytes.replaceSubrange(to, with: input[from])
      return bytes
    case "reseal":
      return try NyxBlobReference.encrypt(
        key: base.key,
        salt: base.salt,
        content: base.content(),
        paddedSize: base.paddedSize,
        finalFlags: op.finalFlags,
        plaintextPatch: op.plaintextPatch.map { ($0.offset, $0.value) }
      )
    default:
      throw UnknownOp(name: op.op)
    }
  }

  /// The byte range of a full ciphertext chunk; the ops that move chunks only move full ones.
  private func chunkRange(_ index: Int) -> Range<Int> {
    let start = 72 + index * (NyxBlobReference.chunk + 16)
    return start..<start + NyxBlobReference.chunk + 16
  }

  // The file as JSON. Every member a case lists is required, except those the fixture marks as
  // optional (`plaintext_hex`, `object_hex`, `expected_chunk`).

  private struct Root: Decodable {
    let format: String
    let positive: [RawPositive]
    let negative: [RawNegative]
  }

  private struct RawPositive: Decodable {
    let name: String
    let keyHex: String
    let keyB64Url: String
    let saltHex: String
    let size: Int
    let paddedSize: Int
    let chunkCount: Int
    let ctSize: Int
    let plaintextHex: String?
    let prkHex: String
    let kEncHex: String
    let commitmentHex: String
    let headerHex: String
    let digestHex: String
    let digestB64Url: String
    let objectHex: String?

    enum CodingKeys: String, CodingKey {
      case name, size
      case keyHex = "key_hex"
      case keyB64Url = "key_b64url"
      case saltHex = "salt_hex"
      case paddedSize = "padded_size"
      case chunkCount = "chunk_count"
      case ctSize = "ct_size"
      case plaintextHex = "plaintext_hex"
      case prkHex = "prk_hex"
      case kEncHex = "k_enc_hex"
      case commitmentHex = "commitment_hex"
      case headerHex = "header_hex"
      case digestHex = "digest_hex"
      case digestB64Url = "digest_b64url"
      case objectHex = "object_hex"
    }
  }

  private struct RawNegative: Decodable {
    let name: String
    let base: String
    let keyHex: String
    let size: Int64
    let paddedSize: Int64
    let digestHex: String
    let ops: [Op]
    let objectSha256Hex: String
    let expectedError: String
    let expectedChunk: Int?

    enum CodingKeys: String, CodingKey {
      case name, base, size, ops
      case keyHex = "key_hex"
      case paddedSize = "padded_size"
      case digestHex = "digest_hex"
      case objectSha256Hex = "object_sha256_hex"
      case expectedError = "expected_error"
      case expectedChunk = "expected_chunk"
    }
  }
}
