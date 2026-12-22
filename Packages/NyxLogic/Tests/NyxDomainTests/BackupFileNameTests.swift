import NyxFixtures
import NyxProtocol
import Testing

@testable import NyxDomain

/// `backupFileName`, against the names nyx-android's own function gave for the dates of
/// `backup_archive_fixture.json`.
@Suite
struct BackupFileNameTests {
  @Test("should name the file as nyx-android does, extended years included")
  func namesFilesLikeAndroid() throws {
    let root = try JSONObject(
      parsing: String(decoding: Fixtures.data("backup_archive_fixture.json"), as: UTF8.self))
    let names = try #require(root.optJSONArray("file_names"))
    #expect(names.count == 4)
    for index in 0..<names.count {
      let entry = try #require(names.optJSONObject(index))
      let date = entry.optString("date")
      // `[+-]YYYY[Y...]-MM-DD`
      let negative = date.hasPrefix("-")
      let parts = date.drop { $0 == "+" || $0 == "-" }.split(separator: "-").compactMap { Int($0) }
      #expect(parts.count == 3, "\(date)")
      let year = negative ? -parts[0] : parts[0]
      #expect(
        backupFileName(year: year, month: parts[1], day: parts[2]) == entry.optString("name"),
        "\(date)")
    }
  }

  @Test(
    "should write a year under 1000, a negative one and the largest of four digits as LocalDate does",
    arguments: [
      (999, 1, 2, "nyx-backup-0999-01-02.nyxa"),
      (-5, 12, 31, "nyx-backup--0005-12-31.nyxa"),
      (9999, 12, 31, "nyx-backup-9999-12-31.nyxa"),
    ])
  func unusualYears(year: Int, month: Int, day: Int, expected: String) {
    #expect(backupFileName(year: year, month: month, day: day) == expected)
  }
}
