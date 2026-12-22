import Foundation
import Testing

@testable import NyxArchiveFormat

/// The headers nyx-android's `ArchiveHeader` and `BackupCrypto` write and refuse, from the
/// fixture's `headers` and `header_rejects`.
struct ArchiveHeaderFixtureTests {
  private let fixture = BackupArchiveFixture.shared

  @Test("should write the bytes and the key check nyx-android writes")
  func writesTheKotlinHeaders() throws {
    let headers = try fixture.get().array("headers")
    #expect(headers.count == 3)
    for entry in headers {
      let name = try entry.str("name")
      let mode = try #require(ArchiveHeader.Mode(rawValue: UInt8(try entry.int("mode"))))
      let header = ArchiveHeader(
        mode: mode, salt: try entry.hexBytes("salt"),
        cost: .init(
          memoryKib: try entry.int("m_kib"), iterations: try entry.int("t"),
          parallelism: try entry.int("p")),
        archiveId: try entry.hexBytes("archive_id"))
      let signed = header.signed(with: try entry.hexBytes("key"))
      #expect(Hex.string(signed.tag) == (try entry.str("tag")), "\(name) tag")
      #expect(Hex.string(signed.bytes()) == (try entry.str("bytes")), "\(name) bytes")
    }
  }

  @Test("should read and refuse each header as nyx-android does")
  func readsAndRefusesLikeKotlin() throws {
    for entry in try fixture.get().array("header_rejects") {
      let name = try entry.str("name")
      let bytes = try entry.hexBytes("bytes")
      let verdict = try entry.str("verdict")
      do {
        let (header, raw) = try ArchiveHeader.read(from: MemoryInput(bytes))
        #expect(verdict == "ok", "\(name) read")
        #expect(raw == Array(bytes[..<ArchiveHeader.size]), "\(name) raw")
        #expect(header.bytes() == raw, "\(name) round trip")
      } catch let error as ArchiveError {
        #expect((error == .tooNew ? "too_new" : "corrupt") == verdict, "\(name) \(error)")
      }
    }
  }

  @Test("should tell a header's tag from a wrong key's")
  func checksTheTag() throws {
    for entry in try fixture.get().array("headers") {
      let bytes = try entry.hexBytes("bytes")
      let key = try entry.hexBytes("key")
      let unsigned = Array(bytes[..<ArchiveHeader.unsignedSize])
      let tag = Array(bytes[ArchiveHeader.unsignedSize...])
      #expect(ArchiveHeader.tagMatches(tag: tag, key: key, unsignedHeader: unsigned))
      #expect(
        !ArchiveHeader.tagMatches(
          tag: tag, key: [UInt8](repeating: 9, count: 32), unsignedHeader: unsigned))
      var flipped = unsigned
      flipped[40] ^= 1
      #expect(!ArchiveHeader.tagMatches(tag: tag, key: key, unsignedHeader: flipped))
    }
  }

  @Test("should keep a cost with the top bit set below every cap")
  func readsCostsAsSignedIntegers() throws {
    var bytes = ArchiveHeader(
      mode: .passphrase, salt: [UInt8](repeating: 0, count: 16),
      cost: .init(memoryKib: 65_536, iterations: 3, parallelism: 1),
      archiveId: [UInt8](repeating: 0, count: 16)
    ).bytes()
    bytes[26] = 0x80  // memory 0x80000008, negative as Kotlin's readInt reads it
    #expect(throws: ArchiveError.corrupt) { try ArchiveHeader.read(from: MemoryInput(bytes)) }
  }

  @Test("should read what a source throws as the source's own failure")
  func passesTheSourceFailureOn() {
    #expect(throws: SourceFailure.self) {
      try ArchiveHeader.read(from: FailingInput([0x4e, 0x59]))
    }
  }
}
