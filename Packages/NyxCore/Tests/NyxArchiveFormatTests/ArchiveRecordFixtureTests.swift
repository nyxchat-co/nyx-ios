import CryptoKit
import Foundation
import NyxProtocol
import Testing

@testable import NyxArchiveFormat

/// `ArchiveReader` and `ArchiveWriter` against what nyx-android's own classes do with the bodies
/// and writes in the fixture's `reader_cases`, `writer_rejects` and `archives`.
struct ArchiveRecordFixtureTests {
  private let fixture = BackupArchiveFixture.shared

  /// The bytes of a `body` member: hex parts and `{"zeros": n}` runs.
  private func body(of entry: JSONObject) throws -> [UInt8] {
    let parts = try #require(entry.optJSONArray("body"))
    var bytes: [UInt8] = []
    for index in 0..<parts.count {
      switch parts.opt(index) {
      case .string(let hex): bytes += Hex.bytes(hex)
      case .object(let run): bytes += [UInt8](repeating: 0, count: Int(run.optLong("zeros")))
      default: Issue.record("body part \(index)")
      }
    }
    return bytes
  }

  /// What the reader gives for `bytes`, in the form the fixture describes it: a data record by its
  /// payload or, when large, its length and digest; a media record by its digest.
  private func describe(_ bytes: [UInt8], chunk: Int, readMedia: [Bool])
    -> (records: [JSONObject], outcome: String, count: Int64)
  {
    let reader = ArchiveReader(input: MemoryInput(bytes, chunk: chunk))
    var records: [JSONObject] = []
    do {
      while true {
        switch try reader.next() {
        case .data(let type, let payload):
          var record = JSONObject()
          record.put("kind", "data")
          record.put("type", Int64(type))
          record.put("payload_length", Int64(payload.count))
          if payload.count <= 1024 {
            record.put("payload", Hex.string(payload))
          } else {
            record.put("payload_sha256", sha256Hex(payload))
          }
          records.append(record)
        case .media(let name, let size, let content):
          var record = JSONObject()
          record.put("kind", "media")
          record.put("name", name)
          record.put("size", size)
          // A case lists a media record it leaves unread without a digest, for the next call to
          // skip; any other is read whole, and a record whose content fails is not listed.
          if !readMedia.indices.contains(records.count) || readMedia[records.count] {
            record.put("content_sha256", sha256Hex(try readAll(content)))
          }
          records.append(record)
        case .end(let declared):
          var record = JSONObject()
          record.put("kind", "end")
          record.put("declared_count", declared)
          records.append(record)
          return (records, "end", reader.recordCount)
        }
      }
    } catch {
      return (records, "corrupt", reader.recordCount)
    }
  }

  @Test("should read every body as nyx-android's reader does")
  func readsEveryBodyLikeKotlin() throws {
    let cases = try fixture.get().array("reader_cases")
    #expect(cases.count == 39)
    for entry in cases {
      let name = try entry.str("name")
      let expected = try #require(entry.optJSONObject("read"))
      let bytes = try body(of: entry)
      for chunk in [Int.max, 5] {
        let readMedia = try expected.list("records").map { $0.has("content_sha256") }
        let actual = describe(bytes, chunk: chunk, readMedia: readMedia)
        #expect(actual.outcome == (try expected.str("outcome")), "\(name) outcome (chunk \(chunk))")
        #expect(actual.count == Int64(try expected.int("record_count")), "\(name) count")
        let want = try expected.list("records")
        #expect(actual.records.count == want.count, "\(name) records")
        for (index, (got, wanted)) in zip(actual.records, want).enumerated() {
          #expect(
            got.serializedForCompare == wanted.serializedForCompare, "\(name) record \(index)")
        }
      }
    }
  }

  @Test("should accept and refuse each write as nyx-android's writer does")
  func writesAndRefusesLikeKotlin() throws {
    for entry in try fixture.get().array("writer_rejects") {
      let name = try entry.str("name")
      let verdict = try entry.str("verdict")
      let out = DigestOutput()
      let writer = ArchiveWriter(output: out)
      var outcome = "ok"
      do {
        if try entry.str("op") == "record" {
          try writer.writeRecord(
            type: try entry.int("type"),
            payload: [UInt8](repeating: 0, count: try entry.int("payload_length")))
        } else {
          let nameLength = try entry.int("media_name_length")
          let mediaName =
            entry.has("media_name")
            ? try entry.str("media_name") : String(repeating: "a", count: nameLength)
          try writer.writeMedia(
            name: mediaName, size: Int64(try entry.int("size")),
            content: PatternInput(count: try entry.int("available")))
        }
      } catch ArchiveWriteError.invalidArgument {
        outcome = "illegal_argument"
      } catch ArchiveWriteError.mediaShorterThanItsSize {
        outcome = "io"
      }
      #expect(outcome == verdict, "\(name)")
      if outcome == "illegal_argument" { #expect(out.count == 0, "\(name) wrote before refusing") }
    }
  }

  @Test("should write the archive of each mode byte for byte as Tink does and read it back")
  func writesAndReadsTheKotlinArchives() throws {
    for entry in try fixture.get().array("archives") {
      let name = try entry.str("name")
      let key = try entry.hexBytes("key")
      let headerBytes = try entry.hexBytes("header")
      let (header, _) = try ArchiveHeader.read(from: MemoryInput(headerBytes))
      #expect(header.signed(with: key).bytes() == headerBytes, "\(name) header")

      let out = MemoryOutput()
      try out.write(headerBytes)
      let encrypting = try TinkStreamingAead(key: key).encrypting(
        to: out, aad: headerBytes, salt: try entry.hexBytes("stream_salt"),
        noncePrefix: try entry.hexBytes("nonce_prefix"))
      let writer = ArchiveWriter(output: encrypting)
      let items = try entry.list("items").map { try FixtureItem($0) }
      for item in items { try item.write(to: writer) }
      try writer.finish()

      let expected = try entry.hexBytes("archive")
      #expect(sha256Hex(out.bytes) == (try entry.str("archive_sha256")), "\(name) sha")
      #expect(out.bytes == expected, "\(name) bytes")

      // And read back: the header, then the stream under it
      let input = MemoryInput(expected, chunk: 1000)
      let (read, raw) = try ArchiveHeader.read(from: input)
      #expect(
        ArchiveHeader.tagMatches(
          tag: read.tag, key: key, unsignedHeader: Array(raw[..<ArchiveHeader.unsignedSize])))
      let reader = ArchiveReader(
        input: try TinkStreamingAead(key: key).decrypting(from: input, aad: raw))
      var got: [FixtureItem.Kind] = []
      var declared: Int64 = -1
      while declared < 0 {
        switch try reader.next() {
        case .data(let type, let payload): got.append(.data(type: type, payload: payload))
        case .media(let mediaName, let size, let content):
          got.append(.media(name: mediaName, size: Int(size), content: try readAll(content)))
        case .end(let count): declared = count
        }
      }
      #expect(declared == Int64(items.count), "\(name) count")
      // A record of a type no reader knows is skipped, so it is not among the ones read back
      let known = items.map(\.kind).filter {
        if case .data(let type, _) = $0 { return (1...4).contains(type) }
        return true
      }
      #expect(got == known, "\(name) records")
    }
  }
}

extension JSONObject {
  /// The text a record compares by: its members in the fixture's order.
  var serializedForCompare: String { serialized() ?? "" }
}
