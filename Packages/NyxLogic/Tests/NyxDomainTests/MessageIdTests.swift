import Foundation
import Testing

@testable import NyxDomain

/// `MessageId`, the `docs/protocols/whistles.md`, "Transport: one socket over Tor per whistle" id
/// rule the app shares with the organisation gateway's `validate_message_id`: 1 to 128 printable
/// ASCII characters, `!` through `~`.
///
/// The gateway ACKs and drops, unread, a message whose id breaks the rule, and the app does the
/// same as a receiver. Both sides have to draw the line in the same place, so the boundaries are
/// pinned character by character.
struct MessageIdTests {
  // MARK: Ids the rule admits

  @Test("should accept an id of exactly 128 characters")
  func exactlyMax() {
    #expect(MessageId.isValid(String(repeating: "~", count: 128)))
    #expect(MessageId.isValid(String(repeating: "a", count: MessageId.maxChars)))
  }

  @Test("should accept every printable ASCII character")
  func everyPrintable() {
    let printable = (0x21...0x7E).compactMap(Unicode.Scalar.init).map(String.init)
    let everyPrintable = printable.joined()

    #expect(everyPrintable.utf16.count == 94)
    #expect(MessageId.isValid(everyPrintable))
    for character in printable {
      #expect(MessageId.isValid(character), "'\(character)' should be accepted")
    }
  }

  @Test("should accept a UUID v4 as the app mints it")
  func uuid() {
    #expect(MessageId.isValid("3f2b8c1e-9d4a-4f6b-8a2c-1e5d7f9b0a3c"))
    for _ in 0..<1_000 {
      #expect(MessageId.isValid(UUID().uuidString.lowercased()))
    }
  }

  // MARK: Ids the rule refuses

  @Test("should refuse an empty id")
  func empty() {
    #expect(!MessageId.isValid(""))
  }

  @Test("should refuse an id of 129 characters")
  func overMax() {
    #expect(!MessageId.isValid(String(repeating: "a", count: 129)))
    #expect(!MessageId.isValid(String(repeating: "~", count: MessageId.maxChars + 1)))
  }

  @Test(
    "should refuse an id with whitespace, a control character, DEL or anything outside ASCII",
    arguments: [
      " ", "has space", " lead", "trail ", "tab\t", "new\nline", "cr\r",
      "\u{0}", "nul\u{0}", "\u{0}nul", "\u{1F}", "del\u{7F}", "\u{7F}",
      "ümlaut", "é", "🙂", "id🙂", "nb\u{A0}sp", "zero\u{200B}width", "中文", "\u{85}",
    ])
  func refusedCharacters(id: String) {
    #expect(!MessageId.isValid(id))
  }

  @Test(
    "should refuse an otherwise valid id of 128 characters with one character outside the range")
  func oneOutsideTheRange() {
    #expect(!MessageId.isValid(String(repeating: "a", count: 127) + " "))
    #expect(!MessageId.isValid("é" + String(repeating: "a", count: 127)))
  }

  @Test("should hold ids to the gateway's 128 characters")
  func maxChars() {
    #expect(MessageId.maxChars == 128)
  }

  @Test("should count the characters of an id in UTF-16 units, as Android does")
  func utf16Count() {
    // A decomposed é is one Swift character of two scalars, and still outside the rule
    #expect(!MessageId.isValid("e\u{301}"))
    // 128 ASCII characters followed by a combining mark make one character fewer in Swift
    #expect(!MessageId.isValid(String(repeating: "a", count: 128) + "\u{301}"))
  }
}
