import Foundation
import Testing

@testable import NyxArchiveFormat

/// `TinkStreamingAead` against the streams Tink 1.23.0 writes in the fixture's `streams`: the
/// sizes at the segment boundaries, 0 to 2 097 081 bytes of the pattern `(i * 31 + 7) & 0xFF`.
struct TinkStreamingAeadTests {
  private let fixture = BackupArchiveFixture.shared

  private func encrypt(
    _ plaintext: [UInt8], key: [UInt8], aad: [UInt8], salt: [UInt8], noncePrefix: [UInt8]
  ) throws -> [UInt8] {
    let out = MemoryOutput()
    let stream = try TinkStreamingAead(key: key).encrypting(
      to: out, aad: aad, salt: salt, noncePrefix: noncePrefix)
    try stream.write(plaintext)
    try stream.close()
    #expect(out.closeCount == 1)
    return out.bytes
  }

  private func decrypt(_ ciphertext: [UInt8], key: [UInt8], aad: [UInt8], chunk: Int = Int.max)
    throws -> [UInt8]
  {
    try readAll(
      try TinkStreamingAead(key: key).decrypting(
        from: MemoryInput(ciphertext, chunk: chunk), aad: aad))
  }

  @Test("should write the stream Tink writes for each size at a segment boundary")
  func writesTheTinkStreams() throws {
    for entry in try fixture.get().array("streams") {
      let length = try entry.int("plaintext_length")
      let ciphertext = try encrypt(
        pattern(length), key: try entry.hexBytes("key"), aad: try entry.hexBytes("aad"),
        salt: try entry.hexBytes("salt"), noncePrefix: try entry.hexBytes("nonce_prefix"))
      #expect(Hex.string(ciphertext.prefix(40)) == (try entry.str("tink_header")), "\(length)")
      #expect(ciphertext.count == (try entry.int("ciphertext_length")), "\(length) length")
      #expect(sha256Hex(ciphertext) == (try entry.str("ciphertext_sha256")), "\(length) bytes")
      if entry.has("ciphertext") {
        #expect(Hex.string(ciphertext) == (try entry.str("ciphertext")), "\(length) full")
      }
    }
  }

  @Test("should read the stream Tink writes, in whole reads and in short ones")
  func readsTheTinkStreams() throws {
    for entry in try fixture.get().array("streams") where entry.has("ciphertext") {
      let length = try entry.int("plaintext_length")
      let ciphertext = try entry.hexBytes("ciphertext")
      let key = try entry.hexBytes("key")
      let aad = try entry.hexBytes("aad")
      #expect(try decrypt(ciphertext, key: key, aad: aad) == pattern(length), "\(length)")
      #expect(try decrypt(ciphertext, key: key, aad: aad, chunk: 7) == pattern(length), "\(length)")
    }
  }

  @Test("should read back what it writes at every segment boundary")
  func readsBackItsOwnStreams() throws {
    let key = [UInt8](repeating: 5, count: 32)
    let aad = Array("aad".utf8)
    for length in [
      0, 1, 1_048_519, 1_048_520, 1_048_521, 2_097_080, 2_097_081, 2_097_082, 3_145_641,
    ] {
      let plaintext = pattern(length)
      let ciphertext = try encrypt(
        plaintext, key: key, aad: aad, salt: [UInt8](repeating: 1, count: 32),
        noncePrefix: [UInt8](repeating: 2, count: 7))
      #expect(try decrypt(ciphertext, key: key, aad: aad) == plaintext, "\(length)")
    }
  }

  @Test("should write in many small writes the same stream as in one")
  func writesTheSameInSmallWrites() throws {
    let key = [UInt8](repeating: 5, count: 32)
    let salt = [UInt8](repeating: 1, count: 32)
    let prefix = [UInt8](repeating: 2, count: 7)
    let plaintext = pattern(1_048_521 + 3)
    let whole = try encrypt(plaintext, key: key, aad: [], salt: salt, noncePrefix: prefix)
    let out = MemoryOutput()
    let stream = try TinkStreamingAead(key: key).encrypting(
      to: out, aad: [], salt: salt, noncePrefix: prefix)
    var offset = 0
    while offset < plaintext.count {
      let end = min(offset + 99_991, plaintext.count)
      try stream.write(Array(plaintext[offset..<end]))
      offset = end
    }
    try stream.close()
    #expect(out.bytes == whole)
  }

  @Test("should draw a new salt and nonce prefix for each stream")
  func drawsFreshRandomness() throws {
    let key = [UInt8](repeating: 5, count: 32)
    var heads: Set<[UInt8]> = []
    for _ in 0..<4 {
      let out = MemoryOutput()
      let stream = try TinkStreamingAead(key: key).encrypting(to: out, aad: [])
      try stream.close()
      #expect(out.bytes.count == 40 + 16)
      heads.insert(Array(out.bytes.prefix(40)))
    }
    #expect(heads.count == 4)
  }

  @Test("should refuse a stream read under another key or other associated data")
  func refusesWrongKeyOrAad() throws {
    let key = [UInt8](repeating: 5, count: 32)
    let ciphertext = try encrypt(
      pattern(100), key: key, aad: [1, 2, 3], salt: [UInt8](repeating: 1, count: 32),
      noncePrefix: [UInt8](repeating: 2, count: 7))
    #expect(throws: ArchiveError.cipher) {
      try decrypt(ciphertext, key: [UInt8](repeating: 6, count: 32), aad: [1, 2, 3])
    }
    #expect(throws: ArchiveError.cipher) { try decrypt(ciphertext, key: key, aad: [1, 2, 4]) }
    #expect(throws: ArchiveError.cipher) { try decrypt(ciphertext, key: key, aad: []) }
  }

  @Test("should refuse a changed byte in the head, a segment or a tag")
  func refusesChangedBytes() throws {
    let key = [UInt8](repeating: 5, count: 32)
    let plaintext = pattern(1_048_521)
    let ciphertext = try encrypt(
      plaintext, key: key, aad: [], salt: [UInt8](repeating: 1, count: 32),
      noncePrefix: [UInt8](repeating: 2, count: 7))
    for position in [1, 33, 39, 40, 500_000, 1_048_575, 1_048_576, ciphertext.count - 1] {
      var changed = ciphertext
      changed[position] ^= 1
      #expect(throws: ArchiveError.cipher, "byte \(position)") {
        try decrypt(changed, key: key, aad: [])
      }
    }
  }

  @Test("should refuse a stream cut at a segment boundary, cut short or with bytes added")
  func refusesTruncationAndExtension() throws {
    let key = [UInt8](repeating: 5, count: 32)
    let ciphertext = try encrypt(
      pattern(2_097_082), key: key, aad: [], salt: [UInt8](repeating: 1, count: 32),
      noncePrefix: [UInt8](repeating: 2, count: 7))
    // Three segments: 1 MiB, 1 MiB and a short last one
    for length in [0, 39, 40, 41, 55, 56, 1_048_576, 2_097_152, ciphertext.count - 1] {
      #expect(throws: ArchiveError.cipher, "cut at \(length)") {
        try decrypt(Array(ciphertext[..<length]), key: key, aad: [])
      }
    }
    #expect(throws: ArchiveError.cipher) { try decrypt(ciphertext + [0], key: key, aad: []) }
    #expect(throws: ArchiveError.cipher) {
      try decrypt(ciphertext + ciphertext, key: key, aad: [])
    }
  }

  @Test("should refuse segments in another order")
  func refusesReorderedSegments() throws {
    let key = [UInt8](repeating: 5, count: 32)
    let ciphertext = try encrypt(
      pattern(3_000_000), key: key, aad: [], salt: [UInt8](repeating: 1, count: 32),
      noncePrefix: [UInt8](repeating: 2, count: 7))
    let head = Array(ciphertext[..<40])
    let first = Array(ciphertext[40..<1_048_576])
    let second = Array(ciphertext[1_048_576..<2_097_152])
    let rest = Array(ciphertext[2_097_152...])
    #expect(throws: ArchiveError.cipher) {
      try decrypt(head + second + first + rest, key: key, aad: [])
    }
  }

  @Test("should refuse a head that is cut short or is not one of this layout")
  func refusesBadHead() {
    let key = [UInt8](repeating: 5, count: 32)
    #expect(throws: ArchiveError.cipher) { try decrypt([], key: key, aad: []) }
    #expect(throws: ArchiveError.cipher) {
      try decrypt([40] + [UInt8](repeating: 0, count: 38), key: key, aad: [])
    }
    #expect(throws: ArchiveError.cipher) {
      try decrypt([41] + [UInt8](repeating: 0, count: 60), key: key, aad: [])
    }
  }

  @Test("should pass on what the source throws and not call it the cipher's")
  func passesSourceFailureOn() throws {
    let key = [UInt8](repeating: 5, count: 32)
    let ciphertext = try encrypt(
      pattern(100), key: key, aad: [], salt: [UInt8](repeating: 1, count: 32),
      noncePrefix: [UInt8](repeating: 2, count: 7))
    let stream = try TinkStreamingAead(key: key).decrypting(
      from: FailingInput(Array(ciphertext[..<60])), aad: [])
    #expect(throws: SourceFailure.self) { try readAll(stream) }
  }
}
