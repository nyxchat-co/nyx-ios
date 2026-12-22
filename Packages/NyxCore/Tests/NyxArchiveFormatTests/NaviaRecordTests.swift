import Foundation
import Testing

@testable import NyxArchiveFormat

struct NaviaRecordTests {
  private let fixture = BackupArchiveFixture.shared

  @Test("should write and read the exact bytes of each navia record nyx-android wrote")
  func roundTripsTheKotlinRecords() throws {
    var payloads: [[UInt8]] = []
    var lists = try fixture.get().array("archives").map { try $0.list("items") }
    lists.append(try fixture.get().object("ios_archive").list("items"))
    for list in lists {
      for item in list where item.opt("type")?.integerValue == 3 {
        payloads.append(try item.hexBytes("payload"))
      }
    }
    #expect(payloads.count >= 5)
    for payload in payloads {
      let record = try NaviaRecord.decoded(from: payload)
      #expect(try record.encoded() == payload)
    }
  }

  @Test("should read category, key and value")
  func readsTheThreeParts() throws {
    let payload = try NaviaRecord(category: "secret", key: "did:peer:me#key-1", value: [0, 1, 255])
      .encoded()
    #expect(
      Hex.string(payload)
        == "000673656372657400116469643a706565723a6d65236b65792d31000000030001ff")
    let record = try NaviaRecord.decoded(from: payload)
    #expect(record.category == "secret")
    #expect(record.key == "did:peer:me#key-1")
    #expect(record.value == [0, 1, 255])
  }

  @Test("should read an empty key and an empty value, and ignore bytes after the value")
  func readsEmptyPartsAndTrailingBytes() throws {
    let payload = try NaviaRecord(category: "c", key: "", value: []).encoded() + [9, 9]
    let record = try NaviaRecord.decoded(from: payload)
    #expect(record == NaviaRecord(category: "c", key: "", value: []))
  }

  @Test("should refuse a cut-short record and a value longer than the payload")
  func refusesCutShortAndOverlong() throws {
    let payload = try NaviaRecord(category: "secret", key: "k", value: [1, 2, 3]).encoded()
    for length in 0..<payload.count {
      #expect(throws: ArchiveError.corrupt, "cut at \(length)") {
        try NaviaRecord.decoded(from: Array(payload[..<length]))
      }
    }
    var overlong = payload
    overlong[overlong.count - 4] = 0x7F  // the value length: 0x7F000003
    #expect(throws: ArchiveError.corrupt) { try NaviaRecord.decoded(from: overlong) }
    var negative = payload
    negative[negative.count - 7] = 0xFF  // 0xFF000003 is negative to Kotlin's readInt
    #expect(throws: ArchiveError.corrupt) { try NaviaRecord.decoded(from: negative) }
  }

  @Test("should refuse a category outside the allowed ones, compared by code units")
  func refusesUnexpectedCategory() throws {
    let allowed: Set<String> = ["secret", "caf\u{E9}"]
    let make = { (category: String) in
      try NaviaRecord(category: category, key: "k", value: []).encoded()
    }
    _ = try NaviaRecord.decoded(from: try make("secret"), allowedCategories: allowed)
    _ = try NaviaRecord.decoded(from: try make("caf\u{E9}"), allowedCategories: allowed)
    for other in ["other", "Secret", "cafe\u{301}", ""] {
      #expect(throws: ArchiveError.corrupt, "\(other)") {
        try NaviaRecord.decoded(from: try make(other), allowedCategories: allowed)
      }
    }
  }

  @Test("should refuse to write a category or key over 65535 bytes")
  func refusesToWriteLongText() {
    #expect(throws: ArchiveWriteError.invalidArgument) {
      try NaviaRecord(category: String(repeating: "a", count: 65_536), key: "k", value: [])
        .encoded()
    }
    #expect(throws: ArchiveWriteError.invalidArgument) {
      try NaviaRecord(category: "c", key: String(repeating: "a", count: 65_536), value: [])
        .encoded()
    }
    #expect(throws: Never.self) {
      try NaviaRecord(category: "c", key: String(repeating: "a", count: 65_535), value: [])
        .encoded()
    }
  }
}
