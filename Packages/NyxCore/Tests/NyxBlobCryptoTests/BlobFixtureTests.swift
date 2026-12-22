import Foundation
import NyxFoundation
import Testing

@testable import NyxBlobCrypto

/// The port of nyx-android's `BlobFixtureTest`: `BlobCipher` and `Hkdf` against the
/// shared `nyx-blob-1` vectors (`docs/protocols/attachments.md`, "Blob format `nyx-blob-1`").
///
/// nyx-android's `BlobFixtureGenerator` wrote the vectors with its `NyxBlobReference`, and
/// nyx-android's Kotlin and the gateway's Rust check themselves against the same file, so a pass
/// here means the Swift implementation agrees with both.
struct BlobFixtureTests {
  /// Also recorded in `docs/protocols/attachments.md`, "Blob format `nyx-blob-1`" and
  /// `Tests/Fixtures/PROVENANCE.md`; nyx-android's `BlobFixtureTest` and the organisation gateway pin the
  /// same value.
  static let fixtureSHA256 = "6e5be1715eb7ae2ea295f514fb7e9f3c3aa1655296b725eacc656a4d6fb69b91"

  private let cipher = BlobCipher()

  private func fixture() throws -> BlobFixture { try BlobFixture.shared.get() }

  @Test("should be the committed fixture whose hash attachments md records")
  func isCommittedFixture() throws {
    // nyx-android and the gateway commit this file byte for byte; a change here has to be made
    // there too.
    let fixture = try fixture()
    #expect(NyxBlobReference.hex(NyxBlobReference.sha256(fixture.bytes)) == Self.fixtureSHA256)
    #expect(fixture.format == "nyx-blob-1")
  }

  @Test("should cover every case attachments md lists")
  func coversEveryListedCase() throws {
    let fixture = try fixture()
    let positives = fixture.positive.map(\.size)
    for size in [0, 1, 65_535, 65_536, 65_537, 200_000] {
      #expect(positives.contains(size), "no positive case of size \(size)")
    }
    #expect(fixture.positive.contains { $0.paddedSize == 2_097_152 })

    let expectedErrors = Set(fixture.negative.map(\.expectedError))
    for code in [
      "truncated",
      "chunk_authentication",
      "non_zero_padding",
      "commitment_mismatch",
      "invalid_parameters",
      "unsupported_version",
      "unsupported_chunk_size",
    ] {
      #expect(expectedErrors.contains(code), "no negative case for \(code)")
    }
  }

  @Test("should reproduce every positive vector byte for byte when encrypting")
  func reproducesPositiveVectors() throws {
    for testCase in try fixture().positive {
      // When
      let output = DataByteSink()
      let result = try cipher.encrypt(
        content: DataByteSource(testCase.content()),
        output: output,
        key: testCase.key,
        size: Int64(testCase.size),
        paddedSize: Int64(testCase.paddedSize),
        salt: testCase.salt
      )
      let objectBytes = output.data

      // Then
      let paddedSize = Int64(testCase.paddedSize)
      #expect(objectBytes.count == testCase.ciphertextSize, "\(testCase) ct_size")
      #expect(result.ciphertextSize == Int64(testCase.ciphertextSize), "\(testCase) ct_size")
      #expect(
        try NyxBlob.ciphertextSize(paddedSize: paddedSize) == Int64(testCase.ciphertextSize),
        "\(testCase) ct_size formula"
      )
      #expect(
        try NyxBlob.chunkCount(paddedSize: paddedSize) == testCase.chunkCount,
        "\(testCase) chunk count"
      )
      #expect(objectBytes.prefix(NyxBlob.headerSize) == testCase.header, "\(testCase) header")
      #expect(result.digest == testCase.digest, "\(testCase) digest")
      #expect(NyxBlobReference.sha256(objectBytes) == testCase.digest, "\(testCase) digest")
      #expect(Base64Url.encode(result.digest) == testCase.digestB64Url, "\(testCase) digest b64url")
      #expect(Base64Url.decode(testCase.keyB64Url) == testCase.key, "\(testCase) key b64url")
      if let expected = testCase.objectBytes {
        #expect(objectBytes == expected, "\(testCase) object")
      }
      if let plaintext = testCase.plaintext {
        #expect(plaintext == testCase.content(), "\(testCase) plaintext")
      }
    }
  }

  @Test("should derive the fixture's encryption key and commitment")
  func derivesEncryptionKeyAndCommitment() throws {
    for testCase in try fixture().positive {
      let prk = Hkdf.extract(salt: testCase.salt, ikm: testCase.key)

      #expect(prk == testCase.prk, "\(testCase) PRK")
      #expect(
        try Hkdf.expand(prk: prk, info: Data("nyx-blob-1/enc".utf8), length: 32)
          == testCase.encryptionKey,
        "\(testCase) K_enc"
      )
      #expect(
        try Hkdf.expand(prk: prk, info: Data("nyx-blob-1/commit".utf8), length: 32)
          == testCase.commitment,
        "\(testCase) commitment"
      )
      #expect(testCase.header[40..<72] == testCase.commitment, "\(testCase) commitment in header")
    }
  }

  @Test("should decrypt every positive vector to its content")
  func decryptsPositiveVectors() throws {
    for testCase in try fixture().positive {
      // Given the object exactly as the fixture's generator produced it
      let objectBytes = try NyxBlobReference.encrypt(
        key: testCase.key,
        salt: testCase.salt,
        content: testCase.content(),
        paddedSize: testCase.paddedSize
      )

      // When
      let output = DataByteSink()
      try cipher.decrypt(
        input: DataByteSource(objectBytes),
        output: output,
        key: testCase.key,
        size: Int64(testCase.size),
        paddedSize: Int64(testCase.paddedSize),
        digest: testCase.digest
      )

      // Then
      #expect(output.data == testCase.content(), "\(testCase) content")
    }
  }

  @Test("should reject every negative vector with the error it names")
  func rejectsNegativeVectors() throws {
    let fixture = try fixture()
    #expect(!fixture.negative.isEmpty)
    for testCase in fixture.negative {
      // Given
      let base = try fixture.positive(named: testCase.base)
      let baseObject = try NyxBlobReference.encrypt(
        key: base.key,
        salt: base.salt,
        content: base.content(),
        paddedSize: base.paddedSize
      )
      let objectBytes = try fixture.build(testCase, baseObject: baseObject)
      #expect(
        NyxBlobReference.sha256(objectBytes) == testCase.objectSha256,
        "\(testCase) ops reproduced"
      )

      // When
      let error = try #require(throws: BlobFormatError.self, "\(testCase) decrypted") {
        try cipher.decrypt(
          input: DataByteSource(objectBytes),
          output: DataByteSink(),
          key: testCase.key,
          size: testCase.size,
          paddedSize: testCase.paddedSize,
          digest: testCase.digest
        )
      }

      // Then
      #expect(error.reason.code == testCase.expectedError, "\(testCase) error")
      #expect(error.chunkIndex == testCase.expectedChunk, "\(testCase) chunk")
    }
  }

  @Test("should know every error code the fixture describes")
  func knowsEveryErrorCode() throws {
    // The fixture's `errors` describes each check by its code; each is a `Reason`, and back
    let root = try JSONSerialization.jsonObject(with: fixture().bytes) as? [String: Any]
    let codes = try #require(root?["errors"] as? [String: Any]).keys
    #expect(Set(codes) == Set(BlobFormatError.Reason.allCases.map(\.code)))
  }
}
