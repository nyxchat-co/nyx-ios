import Foundation
import NyxFoundation
import Testing

@testable import NyxDomain

/// The composer text rules (`docs/protocols/whistles.md`, "Messages, receipts and the ratchet"):
/// U+0000 never counts as text, and a whistle holds at most 16 000 UTF-16 units of it.
///
/// Every chat text is also held to 192 KiB as the JSON string the body leaves as, which keeps its
/// frames under the app's 768 KiB frame budget (`docs/protocols/attachments.md`, "Limits"). The
/// byte costs are serde_json's escapes, since Navia writes the body with serde_json.
///
/// Android's `assertSame` on `withoutNul` is an equality check here: a Swift string has no
/// identity.
struct MessageTextTests {
  private func repeated(_ text: String, _ count: Int) -> String {
    String(repeating: text, count: count)
  }

  /// The string Android holds for `units`, unpaired surrogates included; Swift reads each unpaired
  /// surrogate as U+FFFD.
  private func fromUTF16(_ units: [UInt16]) -> String {
    String(decoding: units, as: UTF16.self)
  }

  @Test("should remove U+0000 before trimming")
  func nulBeforeTrim() {
    #expect(MessageText.sendable("\u{0} hi \u{0}") == "hi")
    #expect(MessageText.sendable("\u{0}\n\thi") == "hi")
  }

  @Test("should leave nothing of U+0000 and whitespace")
  func onlyNulAndWhitespace() {
    #expect(MessageText.sendable("\u{0}") == "")
    #expect(MessageText.sendable("\u{0}\u{0}") == "")
    #expect(MessageText.sendable("\u{0} \n\t\u{0}") == "")
    #expect(MessageText.sendable("") == "")
  }

  @Test("should keep every other character as typed")
  func keepsTheRest() {
    #expect(MessageText.sendable("a\u{0}b") == "ab")
    #expect(MessageText.sendable("a\u{0} b") == "a b")
    #expect(MessageText.withoutNul("\u{1}") == "\u{1}")
    #expect(MessageText.withoutNul("zdravo 🙂 é") == "zdravo 🙂 é")
  }

  @Test("should hand back the same text when it holds no U+0000")
  func sameText() {
    let text = "nothing to strip"

    #expect(MessageText.withoutNul(text) == text)
  }

  @Test("should keep a decomposed character whole when U+0000 sits beside it")
  func decomposed() {
    // The scalars are filtered one by one, so a combining mark stays on its base
    #expect(MessageText.withoutNul("e\u{301}\u{0}x") == "e\u{301}x")
    #expect(MessageText.withoutNul("e\u{0}\u{301}") == "e\u{301}")
  }

  @Test("should find text only where something besides U+0000 and whitespace was typed")
  func hasText() {
    let samples = ["", " ", "\u{0}", "\u{0} \u{0}", " \n\t", "a", "\u{0}a\u{0}", " 🙂 ", "\u{1}"]

    for typed in samples {
      #expect(
        MessageText.hasText(typed) == !MessageText.sendable(typed).isEmpty,
        "\(typed.debugDescription)")
    }
    #expect(!MessageText.hasText("\u{0} \u{0}"))
    #expect(MessageText.hasText("\u{0}a"))
  }

  @Test("should trim what Kotlin's trim cuts, the no-break spaces included, and not U+0085")
  func kotlinWhitespace() {
    for space in [
      "\u{A0}", "\u{2007}", "\u{202F}", "\u{2028}", "\u{2029}", "\u{3000}", "\u{1C}", "\u{1F}",
      "\u{0B}", "\u{0C}",
    ] {
      #expect(MessageText.sendable(space + "hi" + space) == "hi", "\(space.debugDescription)")
      #expect(!MessageText.hasText(space), "\(space.debugDescription)")
    }
    // NEXT LINE is whitespace to Swift and not to Kotlin
    #expect(MessageText.sendable("\u{85}hi") == "\u{85}hi")
    #expect(MessageText.hasText("\u{85}"))
    // ZERO WIDTH SPACE is no separator: Kotlin keeps it, and so does this
    #expect(MessageText.hasText("\u{200B}"))
  }

  @Test("should measure the body that leaves, without U+0000")
  func wireLength() {
    let samples = ["", "\u{0}", "a\u{0}b", "\u{0} hi \u{0}", "zdravo"]

    for content in samples {
      #expect(MessageText.wireLength(content) == MessageText.withoutNul(content).utf16.count)
    }
    #expect(MessageText.wireLength("a\u{0}b") == 2)
  }

  @Test("should count the space a leading U+0000 keeps from trimming")
  func leadingNulKeepsTheSpace() {
    // A chat message is trimmed as typed and loses its U+0000 only when packed, so the space
    // behind a leading U+0000 survives into the body. Measuring with sendable would miss it.
    let content = "\u{0} " + repeated("x", MessageText.maxWhistleTextLength)

    #expect(MessageText.wireLength(content) == MessageText.maxWhistleTextLength + 1)
    #expect(MessageText.sendable(content).utf16.count == MessageText.maxWhistleTextLength)
  }

  @Test("should count UTF-16 units, never fewer than the gateway's scalar values")
  func utf16Units() {
    let emoji = "🙂"

    #expect(emoji.unicodeScalars.count == 1)
    #expect(MessageText.wireLength(emoji) == 2)
  }

  @Test("should hold whistle text to the gateway's 16 000")
  func whistleLimit() {
    #expect(MessageText.maxWhistleTextLength == 16_000)
    #expect(OpenWhistleUseCase.maxFirstMessageLength == MessageText.maxWhistleTextLength)
  }

  // MARK: Chat text budget: the body as serde_json writes it

  @Test("should count a quote, a backslash and the five named control characters as two bytes each")
  func twoByteEscapes() {
    // serde_json writes \" \\ \b \t \n \f \r
    for character in ["\"", "\\", "\u{8}", "\t", "\n", "\u{C}", "\r"] {
      #expect(MessageText.wireBytes(character) == 2, "\(character.debugDescription)")
    }
  }

  @Test("should count any other control character as six bytes")
  func sixByteEscapes() {
    // serde_json writes the rest of U+0001..U+001F as a backslash, u and four hex digits
    let named: Set<UInt32> = [0x08, 0x09, 0x0A, 0x0C, 0x0D]
    for value in UInt32(0x01)...0x1F where !named.contains(value) {
      let character = String(Character(Unicode.Scalar(UInt8(value))))
      #expect(MessageText.wireBytes(character) == 6, "U+\(String(value, radix: 16))")
    }
  }

  @Test("should count U+0000 as nothing")
  func nulIsNothing() {
    // The repository removes it before the body is packed
    #expect(MessageText.wireBytes("\u{0}") == 0)
    #expect(MessageText.wireBytes("a\u{0}b") == 2)
  }

  @Test("should count a slash and U+007F as one byte")
  func oneByte() {
    #expect(MessageText.wireBytes("/") == 1)
    #expect(MessageText.wireBytes("\u{7F}") == 1)
    #expect(MessageText.wireBytes(" ") == 1)
  }

  @Test("should count two-, three- and four-byte characters by their UTF-8 length")
  func utf8Lengths() {
    #expect(MessageText.wireBytes("é") == 2)
    #expect(MessageText.wireBytes("\u{7FF}") == 2)
    #expect(MessageText.wireBytes("\u{800}") == 3)
    #expect(MessageText.wireBytes("€") == 3)
    #expect(MessageText.wireBytes("\u{FFFF}") == 3)
    #expect(MessageText.wireBytes("🙂") == 4)

    let text = "zdravo é € 🙂 ж 中"
    #expect(MessageText.wireBytes(text) == Int64(text.utf8.count))
  }

  @Test("should count an unpaired surrogate as three bytes")
  func unpairedSurrogate() {
    // At most the replacement character U+FFFD it can be encoded as, which is what Swift reads it
    // as
    #expect(MessageText.wireBytes(fromUTF16([0xD83D])) == 3)
    #expect(MessageText.wireBytes(fromUTF16([0xDE42])) == 3)
    #expect(MessageText.wireBytes(fromUTF16([0x61, 0xD83D])) == 4)
    #expect(MessageText.wireBytes(fromUTF16([0xDE42, 0xD83D])) == 6)
  }

  @Test("should accept a text of exactly MAX_CHAT_TEXT_BYTES and refuse one byte more")
  func chatBudgetBoundary() {
    let atBudget = repeated("x", MessageText.maxChatTextBytes)

    #expect(MessageText.wireBytes(atBudget) == Int64(MessageText.maxChatTextBytes))
    #expect(!MessageText.isOverChatBudget(atBudget))
    #expect(MessageText.isOverChatBudget(atBudget + "x"))
    #expect(MessageText.isOverChatBudget(repeated("x", MessageText.maxChatTextBytes - 1) + "\""))
  }

  @Test(
    "should take a received text at the budget, U+0000 counted, and a JSON one grown by a quarter")
  func receivedBudget() {
    let max = MessageText.maxChatTextBytes

    #expect(!MessageText.isOverReceivedBudget(repeated("x", max)))
    #expect(MessageText.isOverReceivedBudget(repeated("x", max + 1)))
    #expect(MessageText.isOverReceivedBudget(repeated("\u{0}", max + 1)))
    #expect(!MessageText.isOverReceivedBudget("[" + repeated("1", max * 5 / 4 - 1)))
    #expect(MessageText.isOverReceivedBudget(" [" + repeated("1", max * 5 / 4)))
  }

  @Test("should refuse a text of newlines that fits by characters but not by bytes")
  func newlines() {
    let overBudget = repeated("\n", MessageText.maxChatTextBytes / 2 + 1)

    #expect(overBudget.utf16.count < MessageText.maxChatTextBytes)
    #expect(MessageText.isOverChatBudget(overBudget))
    #expect(!MessageText.isOverChatBudget(repeated("\n", MessageText.maxChatTextBytes / 2)))
  }

  @Test("should accept 32 768 six-byte control characters and refuse 32 769")
  func sixByteBoundary() {
    // Six bytes is the most one UTF-16 unit takes, so 32 768 of them are exactly the budget
    let atBudget = repeated("\u{1}", MessageText.maxChatTextBytes / 6)

    #expect(atBudget.utf16.count == 32_768)
    #expect(MessageText.wireBytes(atBudget) == Int64(MessageText.maxChatTextBytes))
    #expect(!MessageText.isOverChatBudget(atBudget))
    #expect(MessageText.isOverChatBudget(atBudget + "\u{1}"))
  }

  @Test("should leave U+0000 out of the chat budget")
  func nulOutOfBudget() {
    #expect(
      !MessageText.isOverChatBudget(
        repeated("x", MessageText.maxChatTextBytes) + repeated("\u{0}", 10)))
  }

  @Test("should hold any whistle text far inside the chat budget")
  func whistleInsideBudget() {
    let worstWhistle = repeated("\u{1}", MessageText.maxWhistleTextLength)

    #expect(MessageText.wireBytes(worstWhistle) == 96_000)
    #expect(!MessageText.isOverChatBudget(worstWhistle))
  }

  @Test("should keep a text at the chat budget under the frame budget")
  func frameBudget() {
    // A frame between DIDs the app mints is about body × 64/27 + 12 840 bytes: the body is
    // base64url-encoded three times, and navia-server's tests/frame_budget.rs packs a text of
    // 1 048 576 bytes to 2 498 350 and one of 64 000 bytes to 164 547. 13 000 rounds the fixed
    // part up. A text Navia re-serialises as JSON leaves at up to 5/4 of its size (navia-server
    // DEPLOYMENT.md, "Clients that cap what they read"). Raising either constant without the
    // other fails here.
    let body = (Int64(MessageText.maxChatTextBytes) * 5 + 3) / 4
    let frame = (body * 64 + 26) / 27 + 13_000

    #expect(AppConstants.WebSocket.maxFrameBytes == 786_432)
    #expect(frame < Int64(AppConstants.WebSocket.maxFrameBytes), "a frame of \(frame) bytes")
  }
}
