import Testing

@testable import NyxProtocol

/// The timestamp vectors shared with `navia-server`'s `parse_timestamp`
/// (`only_the_one_spelling_of_a_timestamp_parses`) and nyx-android's `DirectoryTimestampTest`: one
/// spelling of one instant passes, and everything the signed bytes could spell differently is
/// refused.
struct DirectoryTimestampTests {
  @Test(
    "parses the one spelling of a timestamp, leap days included",
    arguments: [
      ("2026-08-23T08:30:00Z", 1_787_473_800_000),
      ("1970-01-01T00:00:00Z", 0),
      ("1969-12-31T23:59:59Z", -1_000),
      ("2000-03-01T00:00:00Z", 951_868_800_000),
      ("2024-02-29T23:59:59Z", 1_709_251_199_000),
    ] as [(String, Int64)])
  func parses(text: String, millis: Int64) {
    #expect(parseDirectoryTimestamp(text) == millis)
  }

  @Test(
    "refuses every other spelling and every impossible time",
    arguments: [
      "",
      "2026-08-23T08:30:00.000Z",
      "2026-08-23T08:30:00+00:00",
      "2026-08-23T08:30:00z",
      "2026-08-23t08:30:00Z",
      "2026-08-23 08:30:00Z",
      "2026-8-23T08:30:00Z",
      "+026-08-23T08:30:00Z",
      "2026-02-30T08:30:00Z",
      "2026-02-29T08:30:00Z",
      "1900-02-29T08:30:00Z",
      "2026-13-01T08:30:00Z",
      "2026-00-10T08:30:00Z",
      "2026-08-00T08:30:00Z",
      "2026-08-23T24:00:00Z",
      "2026-08-23T23:60:00Z",
      "2026-08-23T23:59:60Z",
      "2026-08-23T08:30:00Z ",
      "2026-08-23T08:30:00Z\n",
    ])
  func refuses(text: String) {
    #expect(parseDirectoryTimestamp(text) == nil)
  }
}
