import Testing

@testable import NyxDomain

struct PayEpochTests {
  @Test(
    "reads an epoch written YYYY-MM and nothing else",
    arguments: [
      ("2026-12", "2026-12"), ("2027-01", "2027-01"), ("2026-1", nil), ("2026-13", nil),
      ("2026-00", nil), ("26-12", nil), ("2026-12-01", nil), ("", nil), ("abcd-ef", nil),
    ] as [(String, String?)])
  func parses(text: String, id: String?) {
    #expect(PayEpoch(id: text)?.id == id)
  }

  @Test(
    "finds the month of a UTC instant, at the edges of the month",
    arguments: [
      (1_798_761_599_000, "2026-12"),  // 2026-12-31T23:59:59Z
      (1_798_761_600_000, "2027-01"),  // 2027-01-01T00:00:00Z
      (1_796_083_200_000, "2026-12"),  // 2026-12-01T00:00:00Z
      (1_796_083_199_999, "2026-11"),
    ] as [(Int64, String)])
  func monthOfInstant(millis: Int64, id: String) {
    #expect(PayEpoch(unixMillis: millis).id == id)
  }

  @Test(
    "the next month rolls the year", arguments: [("2026-11", "2026-12"), ("2026-12", "2027-01")])
  func next(from: String, to: String) throws {
    #expect(try #require(PayEpoch(id: from)).next.id == to)
  }

  @Test("a month starts at the first instant of its day 1")
  func start() throws {
    #expect(try #require(PayEpoch(id: "2027-01")).startMillis == 1_798_761_600_000)
  }

  @Test(
    "is open from 7 days before it starts to the end of the month",
    arguments: [
      (1_798_761_600_000 - 7 * 86_400_000 - 1, false),
      (1_798_761_600_000 - 7 * 86_400_000, true),
      (1_798_761_600_000, true),
      (1_801_440_000_000 - 1, true),  // the last millisecond of January
      (1_801_440_000_000, false),
    ] as [(Int64, Bool)])
  func openWindow(now: Int64, open: Bool) throws {
    #expect(try #require(PayEpoch(id: "2027-01")).isOpen(at: now) == open)
  }

  @Test(
    "reads a UTC day",
    arguments: [("2026-12-25", 1_798_156_800_000), ("2026-02-30", nil), ("x", nil)]
      as [(String, Int64?)])
  func day(text: String, millis: Int64?) {
    #expect(PayEpoch.startOfDay(text) == millis)
  }
}
