import Foundation
import Testing

@testable import NyxArchiveFormat

/// The port of nyx-android's `ArchiveFormatTest`, one test for each of its ten.
struct ArchiveFormatTests {
  private func header(
    mode: ArchiveHeader.Mode = .passphrase,
    cost: ArchiveHeader.KeyCost = .init(memoryKib: 65536, iterations: 3, parallelism: 1)
  ) -> ArchiveHeader {
    ArchiveHeader(
      mode: mode, salt: [UInt8](repeating: 1, count: 16), cost: cost,
      archiveId: [UInt8](repeating: 2, count: 16))
  }

  private func readHeader(_ bytes: [UInt8]) throws
    -> (header: ArchiveHeader, bytes: [UInt8])
  {
    try ArchiveHeader.read(from: MemoryInput(bytes))
  }

  @Test("should write the header as 86 bytes and read the same one back")
  func writesEightySixBytesAndReadsThemBack() throws {
    let bytes = header().bytes()
    #expect(bytes.count == ArchiveHeader.size)
    #expect(bytes.count == 86)
    #expect(String(decoding: bytes[0..<8], as: UTF8.self) == "NYXARCH1")

    let (read, raw) = try readHeader(bytes + [9, 9])

    #expect(read.format == 1)
    #expect(read.mode == .passphrase)
    #expect(read.cost == .init(memoryKib: 65536, iterations: 3, parallelism: 1))
    #expect(raw == bytes)
  }

  @Test("should refuse a header with the wrong magic or a short one")
  func refusesWrongMagicOrShortHeader() {
    var bytes = header().bytes()
    bytes[0] = UInt8(ascii: "X")
    #expect(throws: ArchiveError.corrupt) { try readHeader(bytes) }
    #expect(throws: ArchiveError.corrupt) { try readHeader(Array(bytes[..<20])) }
  }

  @Test("should read every key cost between the floors and the caps on every device")
  func readsTheWholeCostRange() throws {
    for memoryKib in [ArchiveHeader.minMemoryKib, 100 * 1024, ArchiveHeader.maxMemoryKib] {
      let bytes = header(cost: .init(memoryKib: memoryKib, iterations: 3, parallelism: 1)).bytes()
      #expect(try readHeader(bytes).header.cost.memoryKib == memoryKib)
    }
  }

  @Test("should refuse a passphrase header below the floors, as it refuses one above the caps")
  func refusesKeyCostBelowTheFloors() {
    let weak: [ArchiveHeader.KeyCost] = [
      .init(memoryKib: ArchiveHeader.minMemoryKib - 1, iterations: 3, parallelism: 1),
      .init(memoryKib: 8, iterations: 3, parallelism: 1),
      .init(memoryKib: ArchiveHeader.maxMemoryKib, iterations: 2, parallelism: 1),
      .init(memoryKib: ArchiveHeader.maxMemoryKib, iterations: 3, parallelism: 0),
    ]
    for cost in weak {
      #expect(throws: ArchiveError.corrupt) { try readHeader(header(cost: cost).bytes()) }
    }
  }

  @Test("should refuse a record above the cap")
  func refusesLargeRecord() throws {
    #expect(throws: ArchiveWriteError.invalidArgument) {
      try ArchiveWriter(output: MemoryOutput()).writeRecord(
        type: RecordType.rows, payload: [UInt8](repeating: 0, count: 4 * 1024 * 1024 + 1))
    }
  }

  @Test("should refuse a newer format and a key cost beyond the caps")
  func refusesNewerFormatAndHostileCost() {
    var newer = header().bytes()
    newer[8] = 2
    #expect(throws: ArchiveError.tooNew) { try readHeader(newer) }
    let hostile = header(
      cost: .init(memoryKib: ArchiveHeader.maxMemoryKib + 1, iterations: 3, parallelism: 1)
    ).bytes()
    #expect(throws: ArchiveError.corrupt) { try readHeader(hostile) }
  }

  @Test("should round trip records and stream a media file, skipping a record of an unknown type")
  func roundTripsRecordsAndMedia() throws {
    let out = MemoryOutput()
    let writer = ArchiveWriter(output: out)
    try writer.writeRecord(type: RecordType.manifest, payload: Array("m".utf8))
    try writer.writeRecord(type: 0x42, payload: [UInt8](repeating: 1, count: 10))
    let media = (0..<200_000).map { UInt8(truncatingIfNeeded: $0) }
    try writer.writeMedia(name: "a.nyxb", size: Int64(media.count), content: MemoryInput(media))
    try writer.writeRecord(type: RecordType.prefs, payload: Array("p".utf8))
    try writer.finish()

    let reader = ArchiveReader(input: MemoryInput(out.bytes, chunk: 4096))
    guard case .data(let type, _) = try reader.next() else {
      Issue.record("not data")
      return
    }
    #expect(type == RecordType.manifest)
    guard case .media(let name, let size, let content) = try reader.next() else {
      Issue.record("not media")
      return
    }
    #expect(name == "a.nyxb")
    #expect(size == Int64(media.count))
    #expect(try readAll(content) == media)
    guard case .data(let last, _) = try reader.next() else {
      Issue.record("not data")
      return
    }
    #expect(last == RecordType.prefs)
    guard case .end(let declared) = try reader.next() else {
      Issue.record("not end")
      return
    }
    #expect(declared == 4)
    #expect(out.closeCount == 1)
  }

  @Test("should skip the unread rest of a media record")
  func skipsUnreadRestOfMedia() throws {
    let out = MemoryOutput()
    let writer = ArchiveWriter(output: out)
    try writer.writeMedia(
      name: "a.nyxb", size: 1000, content: MemoryInput([UInt8](repeating: 0, count: 1000)))
    try writer.writeRecord(type: RecordType.prefs, payload: Array("p".utf8))
    try writer.finish()

    let reader = ArchiveReader(input: MemoryInput(out.bytes))
    _ = try reader.next()
    guard case .data(let type, _) = try reader.next() else {
      Issue.record("not data")
      return
    }
    #expect(type == RecordType.prefs)
  }

  @Test("should fail a stream that ends before its end record")
  func failsStreamWithoutEndRecord() throws {
    let out = MemoryOutput()
    let writer = ArchiveWriter(output: out)
    try writer.writeRecord(type: RecordType.manifest, payload: Array("m".utf8))
    writer.abort()
    #expect(out.closeCount == 1)

    let reader = ArchiveReader(input: MemoryInput(out.bytes))
    _ = try reader.next()
    #expect(throws: ArchiveError.corrupt) { try reader.next() }
  }

  @Test("should fail a record cut short and bytes after the end")
  func failsCutShortRecordAndBytesAfterEnd() throws {
    let out = MemoryOutput()
    let writer = ArchiveWriter(output: out)
    try writer.writeRecord(type: RecordType.manifest, payload: [UInt8](repeating: 0, count: 50))
    try writer.finish()
    let bytes = out.bytes

    #expect(throws: ArchiveError.corrupt) {
      try ArchiveReader(input: MemoryInput(Array(bytes[..<20]))).next()
    }
    let reader = ArchiveReader(input: MemoryInput(bytes + [0]))
    _ = try reader.next()
    #expect(throws: ArchiveError.corrupt) { try reader.next() }
  }

  @Test("should fail a writer whose media file is shorter than its size")
  func failsWriterWithShortMedia() {
    let writer = ArchiveWriter(output: MemoryOutput())
    #expect(throws: ArchiveWriteError.mediaShorterThanItsSize) {
      try writer.writeMedia(
        name: "a.nyxb", size: 100, content: MemoryInput([UInt8](repeating: 0, count: 10)))
    }
  }

  @Test("should fail an end record whose count differs")
  func failsEndRecordWithOtherCount() throws {
    let out = MemoryOutput()
    let writer = ArchiveWriter(output: out)
    try writer.writeRecord(type: RecordType.manifest, payload: Array("m".utf8))
    try writer.writeRecord(type: RecordType.prefs, payload: Array("p".utf8))
    try writer.finish()
    var bytes = out.bytes
    bytes[bytes.count - 1] = 9  // the count's last byte

    let reader = ArchiveReader(input: MemoryInput(bytes))
    _ = try reader.next()
    _ = try reader.next()
    #expect(throws: ArchiveError.corrupt) { try reader.next() }
  }
}
