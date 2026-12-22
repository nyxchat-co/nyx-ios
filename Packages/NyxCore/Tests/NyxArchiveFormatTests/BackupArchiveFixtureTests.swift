import Foundation
import NyxFixtures
import NyxProtocol
import Testing

@testable import NyxArchiveFormat

/// The archive an iOS build writes, held to nyx-android's: `Tests/Fixtures/ios_archive_fixture.bin`
/// is written here and read by `scripts/fixtures/backup/generate.sh --check` with nyx-android's
/// own `ArchiveHeader`, Tink and `ArchiveReader`, which holds its records to the fixture's.
struct BackupArchiveFixtureTests {
  static let fileName = "ios_archive_fixture.bin"

  private let fixture = BackupArchiveFixture.shared

  /// The archive the `ios_archive` section lists: a session-mode header, the records, fixed salts.
  private func archive() throws -> (bytes: [UInt8], section: JSONObject) {
    let section = try fixture.get().object("ios_archive")
    let key = try section.hexBytes("key")
    let header = ArchiveHeader(
      mode: .session, salt: try section.hexBytes("header_salt"), cost: .none,
      archiveId: try section.hexBytes("archive_id")
    ).signed(with: key)
    let out = MemoryOutput()
    try out.write(header.bytes())
    let encrypting = try TinkStreamingAead(key: key).encrypting(
      to: out, aad: header.bytes(), salt: try section.hexBytes("stream_salt"),
      noncePrefix: try section.hexBytes("nonce_prefix"))
    let writer = ArchiveWriter(output: encrypting)
    for item in try section.list("items") { try FixtureItem(item).write(to: writer) }
    try writer.finish()
    return (out.bytes, section)
  }

  @Test("should write the header the fixture lists and the archive Tink writes for it")
  func writesTheArchiveTinkWrites() throws {
    let (bytes, section) = try archive()
    #expect(Hex.string(bytes.prefix(ArchiveHeader.size)) == (try section.str("header")))
    #expect(sha256Hex(bytes) == (try section.str("tink_archive_sha256")))
  }

  @Test("should leave the archive file for nyx-android's reader, and read it back")
  func writesTheFileAndReadsItBack() throws {
    let (bytes, section) = try archive()
    let url = Fixtures.url(Self.fileName)
    if (try? Data(contentsOf: url)) != Data(bytes) {
      try Data(bytes).write(to: url, options: .atomic)
    }

    let written = Array(try Data(contentsOf: url))
    let key = try section.hexBytes("key")
    let input = MemoryInput(written, chunk: 4096)
    let (header, raw) = try ArchiveHeader.read(from: input)
    #expect(header.mode == .session)
    #expect(
      ArchiveHeader.tagMatches(
        tag: header.tag, key: key, unsignedHeader: Array(raw[..<ArchiveHeader.unsignedSize])))
    let reader = ArchiveReader(
      input: try TinkStreamingAead(key: key).decrypting(from: input, aad: raw))
    var types: [Int] = []
    var ended = false
    while !ended {
      switch try reader.next() {
      case .data(let type, _): types.append(type)
      case .media(_, _, let content):
        types.append(RecordType.media)
        #expect(try readAll(content) == pattern(1500))
      case .end(let count):
        #expect(count == 8)
        ended = true
      }
    }
    // The record of an unknown type (0x7E) is skipped and still counted
    #expect(types == [1, 2, 2, 3, 3, 4, 5])
  }
}
