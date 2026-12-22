import Foundation
import NyxProtocol
import Testing

@testable import NyxArchiveFormat

struct RowCodecTests {
  private let fixture = BackupArchiveFixture.shared

  private func rowsPayloads() throws -> [[UInt8]] {
    var payloads: [[UInt8]] = []
    var lists = try fixture.get().array("archives").map { try $0.list("items") }
    lists.append(try fixture.get().object("ios_archive").list("items"))
    for list in lists {
      for item in list where item.opt("type")?.integerValue == 2 {
        payloads.append(try item.hexBytes("payload"))
      }
    }
    return payloads
  }

  @Test("should read and write again the exact bytes of each rows record nyx-android wrote")
  func roundTripsTheKotlinRecords() throws {
    let payloads = try rowsPayloads()
    #expect(payloads.count >= 8)
    for payload in payloads {
      let decoded = try RowCodec.decodeRecord(payload)
      let encoded = RowCodec.encodeRecord(
        table: decoded.table, rows: try decoded.rows.map { try RowCodec.encodeRow($0) })
      #expect(String(decoding: encoded, as: UTF8.self) == String(decoding: payload, as: UTF8.self))
    }
  }

  @Test("should read every kind of value a row holds")
  func readsEveryKind() throws {
    let text = """
      {"t":"messages","rows":[{"a":null,"b":-5,"c":9007199254740993,"d":1.5,"e":"text \\u00e9","f":{"b":"AAH\\/f4A="},"g":1.0E20}]}
      """
    let decoded = try RowCodec.decodeRecord(Array(text.utf8))
    #expect(decoded.table == "messages")
    let row = try #require(decoded.rows.first)
    #expect(row["a"] == .null)
    #expect(row["b"] == .integer(-5))
    #expect(row["c"] == .integer(9_007_199_254_740_993))
    #expect(row["d"] == .real(1.5))
    #expect(row["e"] == .text("text \u{E9}"))
    #expect(row["f"] == .blob([0, 1, 0xFF, 0x7F, 0x80]))
    #expect(row["g"] == .real(1e20))
    #expect(row.columns.map(\.name) == ["a", "b", "c", "d", "e", "f", "g"])
  }

  @Test("should write each kind of value as nyx-android's RowCodec does")
  func writesEveryKind() throws {
    let row = ArchiveRow([
      .init("n", .null), .init("i", .integer(-7)), .init("r", .real(2.5)),
      .init("s", .text("a/b \u{1F600}")), .init("b", .blob([0, 1, 0xFF, 0x7F, 0x80])),
      .init("e", .blob([])),
    ])
    let bytes = RowCodec.encodeRecord(table: "t", rows: [try RowCodec.encodeRow(row)])
    #expect(
      String(decoding: bytes, as: UTF8.self)
        == #"{"t":"t","rows":[{"n":null,"i":-7,"r":2.5,"s":"a\/b \#u{1F600}","b":{"b":"AAH\/f4A="},"e":{"b":""}}]}"#
    )
  }

  @Test("should refuse a real that org.json cannot write")
  func refusesNonFiniteReal() {
    for value in [Double.nan, .infinity, -.infinity] {
      #expect(throws: JSONError.self) {
        try RowCodec.encodeRow(ArchiveRow([.init("r", .real(value))]))
      }
    }
  }

  @Test("should read a column named by code units, so that equivalent names stay apart")
  func keepsColumnsByCodeUnits() throws {
    let text = "{\"t\":\"t\",\"rows\":[{\"\u{E9}\":1,\"e\u{301}\":2,\"\u{212A}\":3,\"K\":4}]}"
    let row = try #require(try RowCodec.decodeRecord(Array(text.utf8)).rows.first)
    #expect(row.columns.count == 4)
    #expect(row["\u{E9}"] == .integer(1))
    #expect(row["e\u{301}"] == .integer(2))
    #expect(row["\u{212A}"] == .integer(3))
    #expect(row["K"] == .integer(4))
  }

  @Test("should keep the last value of a column named twice, in its first place")
  func keepsLastValueOfRepeatedColumn() throws {
    let row = try #require(
      try RowCodec.decodeRecord(Array(#"{"t":"t","rows":[{"a":1,"b":2,"a":3}]}"#.utf8)).rows.first)
    #expect(row.columns.map(\.name) == ["a", "b"])
    #expect(row["a"] == .integer(3))
  }

  @Test("should read a payload that is not a rows record as corrupt")
  func refusesBadPayloads() {
    let bad = [
      "", "not json", "[]", "{}", #"{"t":"x"}"#, #"{"rows":[]}"#, #"{"t":"x","rows":{}}"#,
      #"{"t":"x","rows":[1]}"#, #"{"t":"x","rows":[[]]}"#, #"{"t":"x","rows":[{"a":true}]}"#,
      #"{"t":"x","rows":[{"a":[1]}]}"#, #"{"t":"x","rows":[{"a":{}}]}"#,
      #"{"t":"x","rows":[{"a":{"b":"!!!="}}]}"#, #"{"t":"x","rows":[{"a":{"b":"A"}}]}"#,
    ]
    for text in bad {
      #expect(throws: ArchiveError.corrupt, "\(text)") {
        try RowCodec.decodeRecord(Array(text.utf8))
      }
    }
    #expect(throws: ArchiveError.corrupt) { try RowCodec.decodeRecord([0xFF, 0xFE]) }
  }

  @Test("should read an empty rows list and a table named by a number as android does")
  func readsEdgeShapes() throws {
    #expect(try RowCodec.decodeRecord(Array(#"{"t":"x","rows":[]}"#.utf8)).rows.isEmpty)
    #expect(try RowCodec.decodeRecord(Array(#"{"t":5,"rows":[]}"#.utf8)).table == "5")
    // getString turns an object into its JSON text, a BLOB's base64 too (the skipped bytes aside)
    #expect(try RowCodec.decodeRecord(Array(#"{"t":{"a":1},"rows":[]}"#.utf8)).table == #"{"a":1}"#)
    let odd = try RowCodec.decodeRecord(Array(#"{"t":"x","rows":[{"a":{"b":{"c":1}}}]}"#.utf8))
    #expect(odd.rows.first?["a"] == .blob([0x73]))  // "c" and "1" are the only letters of {"c":1}
    // org.json reads the object and ignores what follows it
    #expect(try RowCodec.decodeRecord(Array(#"{"t":"x","rows":[]} tail"#.utf8)).table == "x")
  }
}
