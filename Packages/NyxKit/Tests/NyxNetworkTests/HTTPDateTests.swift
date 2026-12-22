import Testing

@testable import NyxNetwork

/// `HTTPDate`: the three formats of an HTTP date, as OkHttp's `Headers.getDate` reads them.
struct HTTPDateTests {
  /// 1994-11-06T08:49:37Z, the date RFC 9110 gives for all three formats.
  private static let rfcExample: Int64 = 784_111_777_000

  @Test(
    "reads each of the three HTTP date formats",
    arguments: [
      "Sun, 06 Nov 1994 08:49:37 GMT",
      "Sunday, 06-Nov-94 08:49:37 GMT",
      "Sun Nov  6 08:49:37 1994",
    ])
  func readsEachFormat(text: String) {
    #expect(HTTPDate.millis(text) == Self.rfcExample)
  }

  @Test("reads a current date in the first format")
  func readsCurrentDate() {
    #expect(HTTPDate.millis("Mon, 23 Nov 2026 12:00:00 GMT") == 1_795_435_200_000)
  }

  @Test(
    "reads anything else as none",
    arguments: ["", "yesterday", "2026-11-23T12:00:00Z", "Sun, 31 Feb 1994 08:49:37 GMT"])
  func readsGarbageAsNone(text: String) {
    #expect(HTTPDate.millis(text) == nil)
  }

  @Test("a missing header is none")
  func missingHeader() {
    #expect(HTTPDate.millis(nil) == nil)
  }
}
