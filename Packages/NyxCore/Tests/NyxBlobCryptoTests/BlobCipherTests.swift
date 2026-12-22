import Foundation
import NyxFixtures
import Testing

@testable import NyxBlobCrypto

/// The port of nyx-android's `BlobCipherTest`: round trips across the chunk boundaries, random
/// access, and every way an object can be tampered with (`docs/protocols/attachments.md`, "Blob
/// format `nyx-blob-1`"), case for case.
///
/// The tamper cases each hand the receiver a descriptor that matches the tampered object wherever
/// that is possible (its digest, and its sizes where the case changes the length), so exactly one
/// check can fail and the test names it. The objects a host could never build (chunks sealed
/// under the wrong final flag, non-zero padding) come from `NyxBlobReference`.
struct BlobCipherTests {
  let cipher = BlobCipher()
  let key = NyxBlobReference.labelled("BlobCipherTest key")
  let salt = NyxBlobReference.labelled("BlobCipherTest salt")

  // MARK: - Round trips

  @Test("should round trip every size across the chunk boundaries")
  func roundTripsAcrossChunkBoundaries() throws {
    for size in [0, 1, 65_535, 65_536, 65_537, 131_072, 3 * 1_048_576 + 17] {
      // Given
      var random = SeededRandom(seed: size)
      let content = random.bytes(size)

      // When
      let sealed = try encrypt(content)
      let opened = try decrypt(sealed.objectBytes, Int64(size), sealed.paddedSize, sealed.digest)

      // Then
      #expect(opened == content, "size \(size)")
      #expect(
        Int64(sealed.objectBytes.count)
          == (try NyxBlob.ciphertextSize(paddedSize: BlobBuckets.pad(Int64(size)))),
        "size \(size)"
      )
    }
  }

  @Test("should pad to the size class of the size when no padded size is given")
  func padsToSizeClassByDefault() throws {
    // Given
    var random = SeededRandom(seed: 1)
    let content = random.bytes(482_113)

    // When
    let output = DataByteSink()
    let result = try cipher.encrypt(
      content: DataByteSource(content),
      output: output,
      key: key,
      size: Int64(content.count)
    )

    // Then 72 + 524 288 + 16 per chunk, eight chunks
    #expect(result.paddedSize == 524_288)
    #expect(result.ciphertextSize == 524_488)
    #expect(output.data.count == 524_488)
    #expect(result.size == 482_113)
  }

  @Test("should seal an empty content as one empty final chunk")
  func sealsEmptyContent() throws {
    // When a padded size of 0, which a receiver accepts although a sender now pads to 64 KiB at least
    let sealed = try encrypt(Data(), paddedSize: 0)

    // Then the object is the header and one bare 16-byte tag
    #expect(sealed.objectBytes.count == 88)
    #expect(try decrypt(sealed.objectBytes, 0, 0, sealed.digest) == Data())
  }

  @Test("should seal an empty content padded to the floor as one chunk of 64 KiB")
  func sealsEmptyContentAtTheFloor() throws {
    // When
    let sealed = try encrypt(Data())

    // Then the smallest object a sender makes
    #expect(sealed.paddedSize == 65_536)
    #expect(sealed.objectBytes.count == 65_624)
    #expect(try decrypt(sealed.objectBytes, 0, sealed.paddedSize, sealed.digest) == Data())
  }

  @Test("should add no empty chunk when the padded size is a multiple of 64 KiB")
  func addsNoEmptyChunk() throws {
    // When
    var random = SeededRandom(seed: 2)
    let sealed = try encrypt(random.bytes(131_072), paddedSize: 131_072)

    // Then two full chunks and nothing after them
    #expect(try NyxBlob.chunkCount(paddedSize: 131_072) == 2)
    #expect(sealed.objectBytes.count == 72 + 2 * 65_552)
  }

  @Test("should produce exactly the reference object for random sizes and paddings")
  func matchesReference() throws {
    var random = SeededRandom(seed: 453)
    for _ in 0..<40 {
      // Given
      let size = random.int(in: 0..<300_000)
      let paddedSize = size + random.int(in: 0..<140_000)
      let content = random.bytes(size)

      // When
      let sealed = try encrypt(content, paddedSize: Int64(paddedSize))

      // Then
      let reference = try NyxBlobReference.encrypt(
        key: key,
        salt: salt,
        content: content,
        paddedSize: paddedSize
      )
      #expect(sealed.objectBytes == reference, "size \(size) padded \(paddedSize)")
      #expect(
        try decrypt(sealed.objectBytes, Int64(size), Int64(paddedSize), sealed.digest) == content
      )
    }
  }

  @Test("should hold the organisation image size class whatever the content size")
  func holdsOrganisationImageSizeClass() throws {
    // Given
    var random = SeededRandom(seed: 5)
    let content = random.bytes(700_001)

    // When
    let sealed = try encrypt(content, paddedSize: 2_097_152)

    // Then every organisation image is one length on the wire
    #expect(sealed.objectBytes.count == 72 + 2_097_152 + 16 * 32)
    #expect(
      try decrypt(sealed.objectBytes, Int64(content.count), 2_097_152, sealed.digest) == content
    )
  }

  @Test("should use a fresh salt for every encryption under the same key")
  func usesFreshSalt() throws {
    // Given
    var random = SeededRandom(seed: 6)
    let content = random.bytes(1_000)

    // When
    let first = DataByteSink()
    _ = try cipher.encrypt(content: DataByteSource(content), output: first, key: key, size: 1_000)
    let second = DataByteSink()
    _ = try cipher.encrypt(content: DataByteSource(content), output: second, key: key, size: 1_000)

    // Then the salts, and so the commitments and ciphertexts, differ
    #expect(first.data[8..<40] != second.data[8..<40])
    #expect(first.data != second.data)
  }

  @Test("should mint a fresh 32-byte key every time")
  func mintsFreshKey() {
    let first = cipher.newKey()
    let second = cipher.newKey()

    #expect(first.count == 32)
    #expect(second.count == 32)
    #expect(first != second)
  }

  @Test("should decrypt a stream that hands over one byte at a time")
  func decryptsByteByByte() throws {
    // Given
    var random = SeededRandom(seed: 7)
    let content = random.bytes(70_000)
    let sealed = try encrypt(content)

    // When
    let output = DataByteSink()
    try cipher.decrypt(
      input: OneByteAtATime(DataByteSource(sealed.objectBytes)),
      output: output,
      key: key,
      size: 70_000,
      paddedSize: sealed.paddedSize,
      digest: sealed.digest
    )

    // Then
    #expect(output.data == content)
  }

  // MARK: - Encrypting: the declared size is enforced

  @Test("should refuse content shorter than the declared size")
  func refusesShortContent() {
    #expect(throws: ContentSizeMismatchError()) {
      try cipher.encrypt(
        content: DataByteSource(Data(count: 99)),
        output: DataByteSink(),
        key: key,
        size: 100,
        paddedSize: 128,
        salt: salt
      )
    }
  }

  @Test("should refuse content longer than the declared size")
  func refusesLongContent() {
    #expect(throws: ContentSizeMismatchError()) {
      try cipher.encrypt(
        content: DataByteSource(Data(count: 101)),
        output: DataByteSink(),
        key: key,
        size: 100,
        paddedSize: 128,
        salt: salt
      )
    }
    #expect(throws: ContentSizeMismatchError()) {
      try cipher.encrypt(
        content: DataByteSource(Data(count: 1)),
        output: DataByteSink(),
        key: key,
        size: 0,
        paddedSize: 0,
        salt: salt
      )
    }
  }

  @Test("should refuse sizes and keys the format cannot hold when encrypting")
  func refusesInvalidArgumentsWhenEncrypting() {
    func encrypt(key: Data, size: Int64, paddedSize: Int64, salt: Data? = nil) throws {
      let empty = DataByteSource(Data())
      if let salt {
        _ = try cipher.encrypt(
          content: empty,
          output: DataByteSink(),
          key: key,
          size: size,
          paddedSize: paddedSize,
          salt: salt
        )
      } else {
        _ = try cipher.encrypt(
          content: empty,
          output: DataByteSink(),
          key: key,
          size: size,
          paddedSize: paddedSize
        )
      }
    }
    #expect(throws: BlobArgumentError.sizes) { try encrypt(key: key, size: 10, paddedSize: 9) }
    #expect(throws: BlobArgumentError.sizes) {
      try encrypt(key: key, size: 0, paddedSize: 104_857_601)
    }
    #expect(throws: BlobArgumentError.sizes) { try encrypt(key: key, size: -1, paddedSize: 0) }
    #expect(throws: BlobArgumentError.keySize) {
      try encrypt(key: key.prefix(31), size: 0, paddedSize: 0)
    }
    #expect(throws: BlobArgumentError.saltSize) {
      try encrypt(key: key, size: 0, paddedSize: 0, salt: salt.prefix(16))
    }
  }

  // MARK: - Random access

  @Test("should decrypt a middle chunk on its own")
  func decryptsMiddleChunk() throws {
    // Given a five-chunk object
    var random = SeededRandom(seed: 8)
    let content = random.bytes(300_000)
    let sealed = try encrypt(content)
    let reader = try cipher.openChunkReader(
      source: DataRandomAccess(sealed.objectBytes),
      key: key,
      size: 300_000,
      paddedSize: sealed.paddedSize
    )

    // When
    let middle = try reader.readChunk(2)

    // Then
    #expect(reader.chunkCount == 5)
    #expect(middle == content[131_072..<196_608])
    #expect(try reader.chunkIndex(of: 200_000) == 3)
    #expect(try reader.chunkIndex(of: 65_535) == 0)
    #expect(try reader.chunkIndex(of: 65_536) == 1)
  }

  @Test("should give the same bytes by random access as by sequential decryption")
  func randomAccessMatchesSequential() throws {
    // Given content that ends inside chunk 1 and padding that runs on through chunk 3
    var random = SeededRandom(seed: 9)
    let content = random.bytes(100_000)
    let sealed = try encrypt(content, paddedSize: 250_000)
    let reader = try cipher.openChunkReader(
      source: DataRandomAccess(sealed.objectBytes),
      key: key,
      size: 100_000,
      paddedSize: 250_000
    )

    // When the chunks are read out of order
    var chunks: [Int: Data] = [:]
    for index in [3, 0, 2, 1] {
      chunks[index] = try reader.readChunk(index)
    }

    // Then content only, cut at size, with nothing for the padding-only chunks
    #expect(chunks[0] == content[0..<65_536])
    #expect(chunks[1] == content[65_536..<100_000])
    #expect(chunks[2]?.count == 0)
    #expect(chunks[3]?.count == 0)
    let joined = (0...3).reduce(into: Data()) { joined, index in joined += chunks[index] ?? Data() }
    #expect(try decrypt(sealed.objectBytes, 100_000, 250_000, sealed.digest) == joined)
  }

  @Test("should refuse a tampered chunk by random access and still open the others")
  func refusesTamperedChunkByRandomAccess() throws {
    // Given chunk 2 with one ciphertext bit flipped
    var random = SeededRandom(seed: 10)
    let sealed = try encrypt(random.bytes(300_000))
    let tampered = sealed.objectBytes.flippingBit(72 + 2 * 65_552 + 1_000)
    let reader = try cipher.openChunkReader(
      source: DataRandomAccess(tampered),
      key: key,
      size: 300_000,
      paddedSize: sealed.paddedSize
    )

    // When / Then
    let error = try #require(throws: BlobFormatError.self) { try reader.readChunk(2) }
    #expect(error.reason == .chunkAuthentication)
    #expect(error.chunkIndex == 2)
    #expect(try reader.readChunk(1).count == 65_536)
  }

  @Test("should check the header and the commitment when a reader opens")
  func checksHeaderWhenReaderOpens() throws {
    // Given
    var random = SeededRandom(seed: 11)
    let sealed = try encrypt(random.bytes(1_000))
    let otherKey = NyxBlobReference.labelled("another key")

    // When / Then
    let wrongKey = try #require(throws: BlobFormatError.self) {
      try cipher.openChunkReader(
        source: DataRandomAccess(sealed.objectBytes),
        key: otherKey,
        size: 1_000,
        paddedSize: sealed.paddedSize
      )
    }
    #expect(wrongKey.reason == .commitmentMismatch)

    let badVersion = try #require(throws: BlobFormatError.self) {
      try cipher.openChunkReader(
        source: DataRandomAccess(sealed.objectBytes.settingByte(4, to: 0x02)),
        key: key,
        size: 1_000,
        paddedSize: sealed.paddedSize
      )
    }
    #expect(badVersion.reason == .unsupportedVersion)
  }

  @Test("should read the chunks already downloaded and report the rest as not there yet")
  func readsDownloadedChunksOnly() throws {
    // Given only the header and chunk 0 of a two-chunk object, as during a download
    var random = SeededRandom(seed: 12)
    let sealed = try encrypt(random.bytes(70_000))
    let partial = sealed.objectBytes.prefix(72 + 65_552)
    let reader = try cipher.openChunkReader(
      source: DataRandomAccess(partial),
      key: key,
      size: 70_000,
      paddedSize: sealed.paddedSize
    )

    // When / Then
    #expect(try reader.readChunk(0).count == 65_536)
    #expect(throws: BlobEndOfDataError()) { try reader.readChunk(1) }
  }

  @Test("should refuse a chunk index outside the object")
  func refusesChunkIndexOutsideObject() throws {
    var random = SeededRandom(seed: 13)
    let sealed = try encrypt(random.bytes(10))
    let reader = try cipher.openChunkReader(
      source: DataRandomAccess(sealed.objectBytes),
      key: key,
      size: 10,
      paddedSize: sealed.paddedSize
    )

    #expect(throws: BlobArgumentError.chunkIndex) { try reader.readChunk(1) }
    #expect(throws: BlobArgumentError.chunkIndex) { try reader.readChunk(-1) }
    #expect(throws: BlobArgumentError.offset) { try reader.chunkIndex(of: 10) }
  }

  // MARK: - Tampering: the header

  @Test("should name the header field behind every flipped header byte")
  func namesFlippedHeaderField() throws {
    // Given
    var random = SeededRandom(seed: 14)
    let sealed = try encrypt(random.bytes(1_000))

    for offset in 0..<72 {
      // When one bit of this header byte is flipped, with a digest that matches the result
      let tampered = sealed.objectBytes.flippingBit(offset)
      let error = try decryptFailure(
        tampered,
        1_000,
        sealed.paddedSize,
        NyxBlobReference.sha256(tampered)
      )

      // Then
      let expected: BlobFormatError.Reason =
        switch offset {
        case 0...3: .badMagic
        case 4: .unsupportedVersion
        case 5: .unsupportedChunkSize
        case 6, 7: .reservedNotZero
        default: .commitmentMismatch  // 8-39 the salt, 40-71 the commitment
        }
      #expect(error.reason == expected, "header byte \(offset)")
    }
  }

  @Test("should refuse the right object opened with the wrong key")
  func refusesWrongKey() throws {
    // Given
    var random = SeededRandom(seed: 15)
    let sealed = try encrypt(random.bytes(1_000))

    // When
    let error = try decryptFailure(
      sealed.objectBytes,
      1_000,
      sealed.paddedSize,
      sealed.digest,
      key: NyxBlobReference.labelled("wrong key")
    )

    // Then the commitment refuses it before any chunk is opened
    #expect(error.reason == .commitmentMismatch)
  }

  @Test("should write no plaintext when the header fails")
  func writesNothingWhenHeaderFails() throws {
    // Given
    var random = SeededRandom(seed: 16)
    let sealed = try encrypt(random.bytes(1_000))
    let output = DataByteSink()

    // When
    #expect(throws: BlobFormatError.self) {
      try cipher.decrypt(
        input: DataByteSource(sealed.objectBytes.flippingBit(50)),
        output: output,
        key: key,
        size: 1_000,
        paddedSize: sealed.paddedSize,
        digest: sealed.digest
      )
    }

    // Then
    #expect(output.data.isEmpty)
  }

  // MARK: - Tampering: the length

  @Test("should refuse a truncated last chunk")
  func refusesTruncatedLastChunk() throws {
    // Given
    var random = SeededRandom(seed: 17)
    let sealed = try encrypt(random.bytes(70_000))

    // When / Then the length check catches it while the descriptor still says ct_size
    let error = try decryptFailure(
      sealed.objectBytes.dropLast(),
      70_000,
      sealed.paddedSize,
      sealed.digest
    )
    #expect(error.reason == .truncated)
  }

  @Test("should refuse a truncated last chunk even when the descriptor matches its length")
  func refusesTruncatedLastChunkWithMatchingDescriptor() throws {
    // Given a descriptor whose padded size and digest describe the shortened object
    var random = SeededRandom(seed: 18)
    let sealed = try encrypt(random.bytes(70_000))
    let shortened = Data(sealed.objectBytes.dropLast())

    // When
    let error = try decryptFailure(
      shortened,
      70_000,
      sealed.paddedSize - 1,
      NyxBlobReference.sha256(shortened)
    )

    // Then the last chunk's tag no longer checks out
    #expect(error.reason == .chunkAuthentication)
    #expect(error.chunkIndex == 1)
  }

  @Test("should refuse an object cut short inside the header")
  func refusesObjectCutInsideHeader() throws {
    let sealed = try encrypt(Data(), paddedSize: 0)

    #expect(try decryptFailure(Data(), 0, 0, sealed.digest).reason == .truncated)
    #expect(
      try decryptFailure(sealed.objectBytes.prefix(71), 0, 0, sealed.digest).reason == .truncated
    )
    #expect(
      try decryptFailure(sealed.objectBytes.prefix(72), 0, 0, sealed.digest).reason == .truncated
    )
  }

  @Test("should refuse extra trailing bytes")
  func refusesTrailingBytes() throws {
    // Given
    var random = SeededRandom(seed: 19)
    let sealed = try encrypt(random.bytes(1_000))

    // When
    let error = try decryptFailure(
      sealed.objectBytes + [0],
      1_000,
      sealed.paddedSize,
      sealed.digest
    )

    // Then
    #expect(error.reason == .trailingData)
  }

  @Test("should stop reading one byte past the object length")
  func stopsOneBytePastObject() throws {
    // Given an object followed by an endless stream
    var random = SeededRandom(seed: 20)
    let sealed = try encrypt(random.bytes(1_000))
    let stream = CountingSource(EndlessAfter(sealed.objectBytes))

    // When
    let error = try #require(throws: BlobFormatError.self) {
      try cipher.decrypt(
        input: stream,
        output: DataByteSink(),
        key: key,
        size: 1_000,
        paddedSize: sealed.paddedSize,
        digest: sealed.digest
      )
    }

    // Then it read at most one byte beyond ct_size before refusing
    #expect(error.reason == .trailingData)
    #expect(stream.count <= sealed.objectBytes.count + 1)
  }
}
