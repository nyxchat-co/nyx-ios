import Foundation
import NyxFixtures
import Testing

@testable import NyxBlobCrypto

/// The port of nyx-android's `BlobVerifierTest`: the receiver checks of
/// `docs/protocols/attachments.md`, "Blob format `nyx-blob-1`" made as the bytes of a download
/// land, in pieces of any size, and resumed by feeding what an earlier attempt stored.
///
/// It must agree with `BlobCipher.decrypt` on every shared vector, positive and negative, whatever
/// the pieces the object arrives in.
struct BlobVerifierTests {
  private let cipher = BlobCipher()
  private let key = NyxBlobReference.labelled("BlobVerifierTest key")

  /// The ways an object arrives: whole, a byte at a time, cut across the header and the chunks, at
  /// random.
  private static let splits: [(name: String, split: @Sendable (Int) -> [Int])] = [
    ("whole", { length in [length] }),
    (
      "bytewise",
      { length in
        Array(repeating: 1, count: min(length, 300)) + (length > 300 ? [length - 300] : [])
      }
    ),
    ("across boundaries", { length in pieces(length, [71, 2, 65_550, 3, 65_552, 1]) }),
    (
      "random",
      { length in
        pieces(
          length,
          (0..<64).map { index in
            var random = SeededRandom(seed: length + index)
            return random.int(in: 1..<40_000)
          }
        )
      }
    ),
  ]

  @Test("should accept every positive vector whatever the pieces it arrives in")
  func acceptsPositiveVectors() throws {
    for testCase in try BlobFixture.shared.get().positive {
      let objectBytes = try NyxBlobReference.encrypt(
        key: testCase.key,
        salt: testCase.salt,
        content: testCase.content(),
        paddedSize: testCase.paddedSize
      )
      for (name, split) in Self.splits {
        // When
        let verifier = try BlobVerifier(
          key: testCase.key,
          size: Int64(testCase.size),
          paddedSize: Int64(testCase.paddedSize),
          digest: testCase.digest
        )
        try feed(verifier, objectBytes, split(objectBytes.count))
        try verifier.finish()

        // Then
        #expect(verifier.received == Int64(testCase.ciphertextSize), "\(testCase) \(name)")
      }
    }
  }

  @Test("should reject every negative vector with the error decrypt names, whatever the pieces")
  func rejectsNegativeVectors() throws {
    let fixture = try BlobFixture.shared.get()
    for testCase in fixture.negative {
      // Given
      let base = try fixture.positive(named: testCase.base)
      let objectBytes = try fixture.build(
        testCase,
        baseObject: NyxBlobReference.encrypt(
          key: base.key,
          salt: base.salt,
          content: base.content(),
          paddedSize: base.paddedSize
        )
      )

      for (name, split) in Self.splits {
        // When
        let error = try #require(throws: BlobFormatError.self, "\(testCase) \(name) verified") {
          let verifier = try BlobVerifier(
            key: testCase.key,
            size: testCase.size,
            paddedSize: testCase.paddedSize,
            digest: testCase.digest
          )
          try feed(verifier, objectBytes, split(objectBytes.count))
          try verifier.finish()
        }

        // Then
        #expect(error.reason.code == testCase.expectedError, "\(testCase) \(name) error")
        #expect(error.chunkIndex == testCase.expectedChunk, "\(testCase) \(name) chunk")
      }
    }
  }

  @Test("should refuse the byte that would pass the object length before taking it")
  func refusesByteBeyondObject() throws {
    // Given - a valid object and one more byte
    var random = SeededRandom(seed: 1)
    let sealed = try seal(random.bytes(70_000))
    let verifier = try BlobVerifier(
      key: key,
      size: 70_000,
      paddedSize: sealed.paddedSize,
      digest: sealed.digest
    )
    try verifier.update(sealed.objectBytes)

    // When
    let error = try #require(throws: BlobFormatError.self) { try verifier.update(Data([0])) }

    // Then - aborted at once, and nothing past the object was counted
    #expect(error.reason == .trailingData)
    #expect(verifier.received == Int64(sealed.objectBytes.count))
  }

  @Test("should refuse a piece that would pass the object length even when it starts inside it")
  func refusesPieceRunningPastObject() throws {
    // Given
    var random = SeededRandom(seed: 2)
    let sealed = try seal(random.bytes(10))
    let longer = sealed.objectBytes + Data(count: 5)
    let verifier = try BlobVerifier(
      key: key,
      size: 10,
      paddedSize: sealed.paddedSize,
      digest: sealed.digest
    )

    // When / Then
    let error = try #require(throws: BlobFormatError.self) { try verifier.update(longer) }
    #expect(error.reason == .trailingData)
    #expect(verifier.received == 0)
  }

  @Test("should check the header and the commitment before the first chunk arrives")
  func checksHeaderBeforeFirstChunk() throws {
    // Given - the right object under the wrong key
    var random = SeededRandom(seed: 3)
    let sealed = try seal(random.bytes(100))
    let verifier = try BlobVerifier(
      key: NyxBlobReference.labelled("another key"),
      size: 100,
      paddedSize: sealed.paddedSize,
      digest: sealed.digest
    )

    // When - only the header has landed
    let error = try #require(throws: BlobFormatError.self) {
      try verifier.update(sealed.objectBytes.prefix(NyxBlob.headerSize))
    }

    // Then
    #expect(error.reason == .commitmentMismatch)
  }

  @Test("should open each chunk as its last byte lands, before the rest of the object")
  func opensEachChunkAsItLands() throws {
    // Given - three chunks, the second one tampered with
    var random = SeededRandom(seed: 4)
    let sealed = try seal(random.bytes(150_000))
    let secondChunk = Int(try NyxBlob.chunkOffset(1))
    let tampered = sealed.objectBytes.flippingBit(secondChunk + 10)
    let verifier = try BlobVerifier(
      key: key,
      size: 150_000,
      paddedSize: sealed.paddedSize,
      digest: sealed.digest
    )

    // When - the first chunk is complete, then the second
    try verifier.update(tampered[0..<secondChunk])
    let error = try #require(throws: BlobFormatError.self) {
      try verifier.update(tampered[secondChunk..<secondChunk + NyxBlob.ciphertextChunkSize])
    }

    // Then - the failure is the second chunk's, found before the third arrived
    #expect(error.reason == .chunkAuthentication)
    #expect(error.chunkIndex == 1)
  }

  @Test("should resume from a stored prefix fed to a new verifier")
  func resumesFromStoredPrefix() throws {
    // Given - an earlier attempt stored part of the object, cut inside a chunk
    var random = SeededRandom(seed: 5)
    let content = random.bytes(200_000)
    let sealed = try seal(content)
    let cut = 100_003

    // When - a new attempt feeds what is stored, then the rest from the network
    let verifier = try BlobVerifier(
      key: key,
      size: Int64(content.count),
      paddedSize: sealed.paddedSize,
      digest: sealed.digest
    )
    try verifier.update(sealed.objectBytes[..<cut])
    try verifier.update(sealed.objectBytes[cut...])
    try verifier.finish()

    // Then
    #expect(verifier.received == Int64(sealed.objectBytes.count))
  }

  @Test("should leave the digest and the padding to the end, as decrypt does")
  func leavesDigestToTheEnd() throws {
    // Given - every chunk authentic, the descriptor's digest wrong
    var random = SeededRandom(seed: 6)
    let sealed = try seal(random.bytes(1_000))
    let verifier = try BlobVerifier(
      key: key,
      size: 1_000,
      paddedSize: sealed.paddedSize,
      digest: Data(count: 32)
    )

    // When - every byte lands without complaint
    try verifier.update(sealed.objectBytes)

    // Then - only the end says so
    let error = try #require(throws: BlobFormatError.self) { try verifier.finish() }
    #expect(error.reason == .digestMismatch)
  }

  @Test("should refuse an object that ends short at the end")
  func refusesShortObjectAtTheEnd() throws {
    // Given
    var random = SeededRandom(seed: 7)
    let sealed = try seal(random.bytes(1_000))
    let verifier = try BlobVerifier(
      key: key,
      size: 1_000,
      paddedSize: sealed.paddedSize,
      digest: sealed.digest
    )
    try verifier.update(sealed.objectBytes.dropLast())

    // When / Then
    let error = try #require(throws: BlobFormatError.self) { try verifier.finish() }
    #expect(error.reason == .truncated)
  }

  @Test("should refuse non-zero padding at the end")
  func refusesNonZeroPaddingAtTheEnd() throws {
    // Given - content of 1 000 bytes sealed whole, then described as 900, so its last 100 are
    // padding
    let content = Data(repeating: 7, count: 1_000)
    let sealed = try seal(content)
    let verifier = try BlobVerifier(
      key: key,
      size: 900,
      paddedSize: sealed.paddedSize,
      digest: sealed.digest
    )
    try verifier.update(sealed.objectBytes)

    // When / Then
    let error = try #require(throws: BlobFormatError.self) { try verifier.finish() }
    #expect(error.reason == .nonZeroPadding)
  }

  @Test("should stay failed once a check failed")
  func staysFailed() throws {
    // Given
    var random = SeededRandom(seed: 8)
    let sealed = try seal(random.bytes(100))
    let verifier = try BlobVerifier(
      key: NyxBlobReference.labelled("another key"),
      size: 100,
      paddedSize: sealed.paddedSize,
      digest: sealed.digest
    )
    #expect(throws: BlobFormatError.self) { try verifier.update(sealed.objectBytes) }

    // When / Then - nothing it is handed later can make it pass
    #expect(throws: BlobFormatError(.commitmentMismatch)) { try verifier.update(Data(count: 1)) }
    #expect(throws: BlobFormatError(.commitmentMismatch)) { try verifier.finish() }
  }

  @Test("should refuse descriptor values the format cannot hold")
  func refusesInvalidDescriptorValues() {
    let invalid = BlobFormatError(.invalidParameters)
    #expect(throws: invalid) {
      try BlobVerifier(key: key, size: 2, paddedSize: 1, digest: Data(count: 32))
    }
    #expect(throws: invalid) {
      try BlobVerifier(key: Data(count: 31), size: 1, paddedSize: 1, digest: Data(count: 32))
    }
    #expect(throws: invalid) {
      try BlobVerifier(key: key, size: 1, paddedSize: 1, digest: Data(count: 31))
    }
    #expect(throws: invalid) {
      try BlobVerifier(
        key: key,
        size: 0,
        paddedSize: NyxBlob.maxPaddedSize + 1,
        digest: Data(count: 32)
      )
    }
  }

  @Test("should agree with decrypt on the content it vouches for")
  func agreesWithDecrypt() throws {
    // Given
    var random = SeededRandom(seed: 9)
    let content = random.bytes(131_073)
    let sealed = try seal(content)

    // When
    let verifier = try BlobVerifier(
      key: key,
      size: Int64(content.count),
      paddedSize: sealed.paddedSize,
      digest: sealed.digest
    )
    try feed(verifier, sealed.objectBytes, Self.pieces(sealed.objectBytes.count, [1_000, 70_000]))
    try verifier.finish()
    let decrypted = DataByteSink()
    try cipher.decrypt(
      input: DataByteSource(sealed.objectBytes),
      output: decrypted,
      key: key,
      size: Int64(content.count),
      paddedSize: sealed.paddedSize,
      digest: sealed.digest
    )

    // Then
    #expect(decrypted.data == content)
  }

  // MARK: - Helpers

  private struct Sealed {
    let objectBytes: Data
    let paddedSize: Int64
    let digest: Data
  }

  private func seal(_ content: Data) throws -> Sealed {
    let output = DataByteSink()
    let result = try cipher.encrypt(
      content: DataByteSource(content),
      output: output,
      key: key,
      size: Int64(content.count)
    )
    return Sealed(objectBytes: output.data, paddedSize: result.paddedSize, digest: result.digest)
  }

  private func feed(_ verifier: BlobVerifier, _ bytes: Data, _ sizes: [Int]) throws {
    var offset = 0
    for size in sizes {
      let length = min(size, bytes.count - offset)
      if length <= 0 { break }
      try verifier.update(bytes[offset..<offset + length])
      offset += length
    }
    if offset < bytes.count { try verifier.update(bytes[offset...]) }
  }

  /// `sizes` in turn, repeated, until `length` bytes are covered.
  private static func pieces(_ length: Int, _ sizes: [Int]) -> [Int] {
    var out: [Int] = []
    var covered = 0
    var index = 0
    while covered < length {
      let size = min(sizes[index % sizes.count], length - covered)
      out.append(size)
      covered += size
      index += 1
    }
    return out
  }
}
