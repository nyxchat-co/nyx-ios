import Foundation
import NyxFixtures
import Testing

@testable import NyxBlobCrypto

/// The tests of `BlobCipherTests` on tampering: the chunks; tampering: padding and digest; helpers.
extension BlobCipherTests {
  // MARK: - Tampering: the chunks

  @Test("should refuse reordered chunks")
  func refusesReorderedChunks() throws {
    // Given chunks 0 and 1 swapped
    var random = SeededRandom(seed: 21)
    let sealed = try encrypt(random.bytes(200_000))
    let swapped = swapChunks(sealed.objectBytes, 0, 1)

    // When the descriptor's digest still names the original
    let withOriginalDigest = try decryptFailure(swapped, 200_000, sealed.paddedSize, sealed.digest)
    // and when a hostile sender's digest names the swapped object
    let withMatchingDigest = try decryptFailure(
      swapped,
      200_000,
      sealed.paddedSize,
      NyxBlobReference.sha256(swapped)
    )

    // Then chunk 0 fails first either way
    for error in [withOriginalDigest, withMatchingDigest] {
      #expect(error.reason == .chunkAuthentication)
      #expect(error.chunkIndex == 0)
    }
  }

  @Test("should refuse a duplicated chunk")
  func refusesDuplicatedChunk() throws {
    // Given chunk 1 replaced by a copy of chunk 0
    var random = SeededRandom(seed: 22)
    let sealed = try encrypt(random.bytes(200_000))
    var duplicated = sealed.objectBytes
    let chunk0 = 72..<72 + 65_552
    let chunk1 = 72 + 65_552..<72 + 2 * 65_552
    duplicated.replaceSubrange(chunk1, with: sealed.objectBytes[chunk0])

    // When
    let error = try decryptFailure(
      duplicated,
      200_000,
      sealed.paddedSize,
      NyxBlobReference.sha256(duplicated)
    )

    // Then
    #expect(error.reason == .chunkAuthentication)
    #expect(error.chunkIndex == 1)
  }

  @Test("should refuse the final flag on a chunk that is not the last")
  func refusesFinalFlagOnNonFinalChunk() throws {
    // Given a two-chunk object whose first chunk was sealed as final
    var random = SeededRandom(seed: 23)
    let content = random.bytes(70_000)
    let paddedSize = Int(try BlobBuckets.pad(70_000))
    let crafted = try NyxBlobReference.encrypt(
      key: key,
      salt: salt,
      content: content,
      paddedSize: paddedSize,
      finalFlags: [1, 1]
    )

    // When
    let error = try decryptFailure(
      crafted,
      70_000,
      Int64(paddedSize),
      NyxBlobReference.sha256(crafted)
    )

    // Then
    #expect(error.reason == .chunkAuthentication)
    #expect(error.chunkIndex == 0)
  }

  @Test("should refuse a last chunk sealed without the final flag")
  func refusesLastChunkWithoutFinalFlag() throws {
    // Given
    var random = SeededRandom(seed: 24)
    let content = random.bytes(70_000)
    let paddedSize = Int(try BlobBuckets.pad(70_000))
    let crafted = try NyxBlobReference.encrypt(
      key: key,
      salt: salt,
      content: content,
      paddedSize: paddedSize,
      finalFlags: [0, 0]
    )

    // When
    let error = try decryptFailure(
      crafted,
      70_000,
      Int64(paddedSize),
      NyxBlobReference.sha256(crafted)
    )

    // Then
    #expect(error.reason == .chunkAuthentication)
    #expect(error.chunkIndex == 1)
  }

  @Test("should refuse a dropped final chunk even when the descriptor matches its length")
  func refusesDroppedFinalChunk() throws {
    // Given a four-chunk object without its last chunk, and a descriptor that fits three
    var random = SeededRandom(seed: 25)
    let sealed = try encrypt(random.bytes(200_000))
    let dropped = Data(sealed.objectBytes.prefix(72 + 3 * 65_552))

    // When
    let error = try decryptFailure(dropped, 196_608, 196_608, NyxBlobReference.sha256(dropped))

    // Then chunk 2 was sealed as an ordinary chunk and does not open as the final one
    #expect(error.reason == .chunkAuthentication)
    #expect(error.chunkIndex == 2)
  }

  @Test("should refuse a flipped tag bit")
  func refusesFlippedTagBit() throws {
    var random = SeededRandom(seed: 26)
    let sealed = try encrypt(random.bytes(1_000))
    let tampered = sealed.objectBytes.flippingBit(sealed.objectBytes.count - 1)

    let error = try decryptFailure(
      tampered,
      1_000,
      sealed.paddedSize,
      NyxBlobReference.sha256(tampered)
    )

    #expect(error.reason == .chunkAuthentication)
    #expect(error.chunkIndex == 0)
  }

  @Test("should keep the plaintext of the chunks verified before a later chunk fails")
  func keepsPlaintextOfVerifiedChunks() throws {
    // Given chunk 1 of two tampered
    var random = SeededRandom(seed: 27)
    let content = random.bytes(70_000)
    let sealed = try encrypt(content)
    let tampered = sealed.objectBytes.flippingBit(72 + 65_552 + 10)
    let output = DataByteSink()

    // When
    #expect(throws: BlobFormatError.self) {
      try cipher.decrypt(
        input: DataByteSource(tampered),
        output: output,
        key: key,
        size: 70_000,
        paddedSize: sealed.paddedSize,
        digest: sealed.digest
      )
    }

    // Then only chunk 0, which verified, was written: streaming playback may show it
    #expect(output.data == content.prefix(65_536))
  }

  // MARK: - Tampering: padding and digest

  @Test("should refuse a non-zero byte anywhere in the padding")
  func refusesNonZeroPadding() throws {
    // Given content of 1 000 bytes padded to 140 000, which spans three chunks
    var random = SeededRandom(seed: 28)
    let content = random.bytes(1_000)
    for offset in [1_000, 65_535, 65_536, 139_999] {
      // When a sender holding the key seals one padding byte as 0x01, with a matching digest
      let crafted = try NyxBlobReference.encrypt(
        key: key,
        salt: salt,
        content: content,
        paddedSize: 140_000,
        plaintextPatch: (offset, 0x01)
      )
      let error = try decryptFailure(crafted, 1_000, 140_000, NyxBlobReference.sha256(crafted))

      // Then
      #expect(error.reason == .nonZeroPadding, "padding byte \(offset)")
    }
  }

  @Test("should accept a content byte that only looks like padding")
  func acceptsContentByteThatLooksLikePadding() throws {
    // Given the last content byte set to 0x01, with padding after it zero
    var random = SeededRandom(seed: 29)
    var content = random.bytes(1_000)
    content[999] = 0x01
    let sealed = try encrypt(content, paddedSize: 1_024)

    // When / Then
    #expect(try decrypt(sealed.objectBytes, 1_000, 1_024, sealed.digest) == content)
  }

  @Test("should refuse a wrong digest")
  func refusesWrongDigest() throws {
    // Given
    var random = SeededRandom(seed: 30)
    let sealed = try encrypt(random.bytes(1_000))
    var wrongDigest = sealed.digest
    wrongDigest[31] ^= 0x80

    // When
    let error = try decryptFailure(sealed.objectBytes, 1_000, sealed.paddedSize, wrongDigest)

    // Then
    #expect(error.reason == .digestMismatch)
  }

  @Test("should check the digest before the padding")
  func checksDigestBeforePadding() throws {
    // Given non-zero padding and a digest that names the honest object, so both checks fail
    var random = SeededRandom(seed: 31)
    let content = random.bytes(1_000)
    let honest = try NyxBlobReference.encrypt(
      key: key,
      salt: salt,
      content: content,
      paddedSize: 1_024
    )
    let crafted = try NyxBlobReference.encrypt(
      key: key,
      salt: salt,
      content: content,
      paddedSize: 1_024,
      plaintextPatch: (1_023, 0x01)
    )

    // When
    let error = try decryptFailure(crafted, 1_000, 1_024, NyxBlobReference.sha256(honest))

    // Then the order of the attachments protocol decides: step 4 before step 5
    #expect(error.reason == .digestMismatch)
  }

  @Test("should refuse descriptor values the format cannot hold before reading")
  func refusesInvalidDescriptorValues() throws {
    var random = SeededRandom(seed: 32)
    let sealed = try encrypt(random.bytes(1_000))

    let errors = [
      try decryptFailure(sealed.objectBytes, 1_025, 1_024, sealed.digest),
      try decryptFailure(sealed.objectBytes, -1, 1_024, sealed.digest),
      try decryptFailure(sealed.objectBytes, 1_000, 104_857_601, sealed.digest),
      try decryptFailure(sealed.objectBytes, 1_000, 1_024, sealed.digest.prefix(31)),
      try decryptFailure(sealed.objectBytes, 1_000, 1_024, sealed.digest, key: key.prefix(16)),
    ]
    for error in errors {
      #expect(error.reason == .invalidParameters)
    }
  }

  // MARK: - Helpers

  struct Sealed {
    let objectBytes: Data
    let paddedSize: Int64
    let digest: Data
  }

  func encrypt(_ content: Data, paddedSize: Int64? = nil) throws -> Sealed {
    let paddedSize = try paddedSize ?? BlobBuckets.pad(Int64(content.count))
    let output = DataByteSink()
    let result = try cipher.encrypt(
      content: DataByteSource(content),
      output: output,
      key: key,
      size: Int64(content.count),
      paddedSize: paddedSize,
      salt: salt
    )
    #expect(result.digest == NyxBlobReference.sha256(output.data))
    return Sealed(objectBytes: output.data, paddedSize: paddedSize, digest: result.digest)
  }

  func decrypt(
    _ objectBytes: Data,
    _ size: Int64,
    _ paddedSize: Int64,
    _ digest: Data
  ) throws -> Data {
    let output = DataByteSink()
    try cipher.decrypt(
      input: DataByteSource(objectBytes),
      output: output,
      key: key,
      size: size,
      paddedSize: paddedSize,
      digest: digest
    )
    return output.data
  }

  func decryptFailure(
    _ objectBytes: Data,
    _ size: Int64,
    _ paddedSize: Int64,
    _ digest: Data,
    key withKey: Data? = nil
  ) throws -> BlobFormatError {
    try #require(throws: BlobFormatError.self) {
      try cipher.decrypt(
        input: DataByteSource(objectBytes),
        output: DataByteSink(),
        key: withKey ?? key,
        size: size,
        paddedSize: paddedSize,
        digest: digest
      )
    }
  }

  func swapChunks(_ bytes: Data, _ first: Int, _ second: Int) -> Data {
    let full = 65_552
    let firstRange = 72 + first * full..<72 + (first + 1) * full
    let secondRange = 72 + second * full..<72 + (second + 1) * full
    var swapped = bytes
    swapped.replaceSubrange(firstRange, with: bytes[secondRange])
    swapped.replaceSubrange(secondRange, with: bytes[firstRange])
    return swapped
  }
}
