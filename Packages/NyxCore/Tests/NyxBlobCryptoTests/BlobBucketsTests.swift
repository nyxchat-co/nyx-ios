import Testing

@testable import NyxBlobCrypto

/// The port of nyx-android's `BlobBucketsTest` (`docs/protocols/attachments.md`, "Blob format
/// `nyx-blob-1`"): the ladder of navia-wasm's `blob/buckets.rs`, which the mediator enforces at the
/// upload grant.
struct BlobBucketsTests {
  private let cap = NyxBlob.maxPaddedSize

  @Test(
    "should be the ladder table navia-wasm pins",
    arguments: [
      // The rows of `the_ladder_table_is_the_one_kotlin_and_swift_pin` in navia-wasm's
      // tests/blob.rs; the three change together.
      (0, 65_536), (1, 65_536), (65_535, 65_536), (65_536, 65_536), (65_537, 81_920),
      (81_920, 81_920), (81_921, 98_304), (200_000, 229_376), (1_048_576, 1_048_576),
      (1_048_577, 1_310_720), (2_097_152, 2_097_152), (10_485_760, 10_485_760),
      (10_485_761, 12_582_912), (100_000_000, 100_663_296), (100_663_297, 104_857_600),
      (104_857_600, 104_857_600),
    ] as [(Int64, Int64)]
  )
  func isTheLadderTable(length: Int64, padded: Int64) throws {
    #expect(try BlobBuckets.pad(length) == padded, "pad(\(length))")
  }

  @Test("should match the examples attachments md gives")
  func matchesExamples() throws {
    #expect(try BlobBuckets.pad(65_537) == 81_920)
    #expect(try BlobBuckets.pad(200_000) == 229_376)
    #expect(try BlobBuckets.pad(10_000_000) == 10_485_760)
  }

  @Test("should pad an empty file to the floor, so the smallest object is 65 624 bytes")
  func padsEmptyFileToTheFloor() throws {
    #expect(try BlobBuckets.pad(0) == 65_536)
    #expect(try NyxBlob.ciphertextSize(paddedSize: BlobBuckets.pad(0)) == 65_624)
  }

  @Test("should agree with listing the classes for every length up to four mebibytes")
  func agreesWithListingUpToFourMebibytes() throws {
    let classes = NyxBlobReference.bucketClasses()
    var next = 0
    var firstMismatch: Int64?
    for length in Int64(0)...(4 * 1_048_576) {
      while classes[next] < length { next += 1 }
      if try BlobBuckets.pad(length) != classes[next] {
        firstMismatch = length
        break
      }
    }
    #expect(firstMismatch == nil, "pad(\(firstMismatch ?? -1))")
  }

  @Test(
    "should agree with listing the classes across the whole range and either side of every class")
  func agreesWithListingAcrossTheRange() throws {
    func bucketed(_ length: Int64) -> Int64 {
      NyxBlobReference.bucketClasses().first { $0 >= length }!
    }
    var length: Int64 = 0
    while length <= cap {
      #expect(try BlobBuckets.pad(length) == bucketed(length), "pad(\(length))")
      length += 997 + length / 1_000
    }
    for size in NyxBlobReference.bucketClasses() {
      for around in [size - 1, size, size + 1] where around <= cap {
        #expect(try BlobBuckets.pad(around) == bucketed(around), "pad(\(around))")
      }
    }
  }

  @Test("should have 44 classes, four per octave above the floor")
  func hasFortyFourClasses() {
    let classes = NyxBlobReference.bucketClasses()

    // 65 536, four per octave from 2^16 to 2^26 where under the cap, and the 100 MiB cap
    #expect(classes.count == 44)
    #expect(classes.first == 65_536)
    #expect(Array(classes[1..<5]) == [81_920, 98_304, 114_688, 131_072])
    #expect(classes.last == cap)
    #expect(classes.contains(2_097_152) && classes.contains(10_485_760))
    #expect(zip(classes, classes.dropFirst()).allSatisfy { $0 < $1 })
  }

  @Test("should give the mediator only objects of the 44 ct_size classes it grants")
  func givesOnlyGrantableObjectSizes() throws {
    // The mediator's table: 72 + padded_size + 16 per 64 KiB chunk, one per class
    let grantable = Set(
      NyxBlobReference.bucketClasses().map { $0 + 72 + 16 * (($0 + 65_535) / 65_536) })
    #expect(grantable.count == 44)
    #expect(grantable.min() == 65_624)
    #expect(grantable.max() == 104_883_272)
    // The example of docs/protocols/attachments.md, "Mediator control frames and transport": 7
    // chunks of 64 KiB of padded size 458 752
    #expect(grantable.contains(458_936))

    var length: Int64 = 0
    while length <= cap {
      let objectSize = try NyxBlob.ciphertextSize(paddedSize: BlobBuckets.pad(length))
      #expect(grantable.contains(objectSize), "ct_size \(objectSize) of \(length)")
      length += 991 + length / 1_000
    }
    for size in NyxBlobReference.bucketClasses() {
      for around in [size - 1, size, size + 1] where around <= cap {
        let objectSize = try NyxBlob.ciphertextSize(paddedSize: BlobBuckets.pad(around))
        #expect(grantable.contains(objectSize), "ct_size of \(around)")
      }
    }
  }

  @Test("should never shrink, stay monotonic and add at most a quarter above the floor")
  func neverShrinksAndAddsAtMostAQuarter() throws {
    var previous: Int64 = 0
    var length: Int64 = 0
    while length <= cap {
      let padded = try BlobBuckets.pad(length)
      #expect(padded >= length, "pad(\(length)) = \(padded) shrinks")
      #expect(padded >= previous, "pad(\(length)) = \(padded) is not monotonic")
      #expect(padded <= cap, "pad(\(length)) = \(padded) is above the cap")
      if length > BlobBuckets.floor {
        #expect((padded - length) * 4 <= length, "pad(\(length)) = \(padded) overhead")
      }
      previous = padded
      length += 991 + length / 1_000
    }
  }

  @Test("should be idempotent and make every class its own padding")
  func isIdempotent() throws {
    for size in NyxBlobReference.bucketClasses() { #expect(try BlobBuckets.pad(size) == size) }
    for length: Int64 in [0, 1, 65_537, 482_113, 10_000_000, 104_857_599] {
      let padded = try BlobBuckets.pad(length)
      #expect(try BlobBuckets.pad(padded) == padded)
    }
  }

  @Test("should leave a length above the cap above it, for the callers' size check to refuse")
  func leavesLengthAboveTheCap() throws {
    #expect(try BlobBuckets.pad(cap + 1) == cap + 1)
    #expect(try BlobBuckets.pad(1 << 40) == 1 << 40)
    #expect(try BlobBuckets.pad(.max) == .max)
  }

  @Test("should refuse a negative length")
  func refusesNegativeLength() {
    #expect(throws: BlobArgumentError.length) { try BlobBuckets.pad(-1) }
  }
}
