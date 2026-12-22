import Testing

@testable import NyxBackup

/// `JournalField` against what `java.net.URLEncoder` and `URLDecoder` answer for the same text.
@Suite
struct JournalFieldTests {
  @Test(
    "encodes as URLEncoder does",
    arguments: [
      ("did:peer:2.z6Mk#key-1", "did%3Apeer%3A2.z6Mk%23key-1"),
      ("a b+c/d", "a+b%2Bc%2Fd"),
      ("x\nP\tpin", "x%0AP%09pin"),
      ("*_-.", "*_-."),
      ("é€", "%C3%A9%E2%82%AC"),
      ("100%", "100%25"),
      ("", ""),
    ])
  func encodes(text: String, encoded: String) {
    #expect(JournalField.encode(text) == encoded)
    #expect(JournalField.decode(encoded) == text)
  }

  @Test("decodes a plus as a space and a lower-case escape")
  func decodesPlusAndLowerCase() {
    #expect(JournalField.decode("a+b%2f%c3%a9") == "a b/é")
  }

  @Test(
    "refuses an escape URLDecoder refuses",
    arguments: ["%", "%4", "abc%", "%zz", "%4g", "x%\n"])
  func refusesBadEscapes(text: String) {
    #expect(JournalField.decode(text) == nil)
  }

  @Test("reads bytes that are not UTF-8 as replacement characters, as URLDecoder does")
  func replacesBadUTF8() {
    #expect(JournalField.decode("%FF") == "\u{FFFD}")
  }
}
