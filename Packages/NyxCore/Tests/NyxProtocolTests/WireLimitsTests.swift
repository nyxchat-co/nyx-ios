import Foundation
import NyxFoundation
import Testing

@testable import NyxProtocol

/// The port of nyx-android's `WireLimitsTest`: `WireLimits` and the shape of the ids the app
/// mints, both held against `docs/protocols/whistles.md`, "Transport: one socket over Tor per
/// whistle".
///
/// The organisation gateway ACKs and drops, unread and with no receipt, a message whose text
/// carries U+0000 or whose `id` falls outside 1–128 printable ASCII characters. Either one loses
/// the message without a trace on the sending side, so the app's half of both rules is pinned here.
struct WireLimitsTests {
  private static let samples = 1_000
  private static let uuidCharacters = 36

  /// A UUID v4 in lower case, as Java's `UUID.toString()` writes it.
  private static var uuidV4: Regex<Substring> {
    /^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/
  }

  /// The protocol id rule: 1–128 printable ASCII characters (`!`–`~`).
  private func isValidMessageID(_ id: String) -> Bool {
    (1...128) ~= id.utf8.count && id.utf8.allSatisfy { (0x21...0x7E) ~= $0 }
  }

  // MARK: - U+0000 in outgoing text

  @Test("should remove U+0000 wherever it sits in the text")
  func removesNulAnywhere() {
    #expect(WireLimits.withoutNul("a\u{0}b") == "ab")
    #expect(WireLimits.withoutNul("\u{0}lead") == "lead")
    #expect(WireLimits.withoutNul("trail\u{0}") == "trail")
    #expect(WireLimits.withoutNul("\u{0}a\u{0}\u{0}b\u{0}") == "ab")
  }

  @Test("should leave nothing of text made of U+0000 alone")
  func leavesNothingOfNulText() {
    #expect(WireLimits.withoutNul("\u{0}\u{0}\u{0}") == "")
  }

  @Test("should return text without U+0000 unchanged")
  func returnsTextWithoutNulUnchanged() {
    let text = "There is something you should know."

    // Android asserts the same instance; a Swift string is a value, so the text is what is kept
    #expect(WireLimits.withoutNul(text) == text)
    #expect(WireLimits.withoutNul("") == "")
  }

  @Test("should keep every character other than U+0000")
  func keepsEveryOtherCharacter() {
    // Given every other C0 control, DEL, a C1 control, invisible format characters, a surrogate
    // pair, a combining mark and right-to-left script: the gateway stores all of them
    let controls = String(String.UnicodeScalarView((0x01...0x1F).compactMap(Unicode.Scalar.init)))
    let others =
      controls + "\u{7F}\u{85}\u{A0}\u{200B}\u{200F}\u{2028}\u{FEFF}" + "🙂" + "e\u{301}"
      + "中文 עברית"

    // Then removing U+0000 around and between them leaves them exactly as they were
    #expect(Array(WireLimits.withoutNul(others).unicodeScalars) == Array(others.unicodeScalars))
    #expect(
      Array(WireLimits.withoutNul("\u{0}" + others + "\u{0}").unicodeScalars)
        == Array(others.unicodeScalars)
    )
    // Android also removes a U+0000 between the two halves of a surrogate pair
    // ("\uD83D\u0000\uDE42"), which joins them into 🙂. A Swift string cannot hold a lone
    // surrogate, so that text cannot be built here.
  }

  // MARK: - Message ids

  @Test("should fit every UUID v4 the repositories mint inside the id limits")
  func mintedIDsFitTheLimits() {
    // The whistle open and close, the delivered receipt and the AUTH message all mint their id
    // with WireLimits.newID(), as Android mints it with UUID.randomUUID().toString()
    for _ in 0..<Self.samples {
      let id = WireLimits.newID()

      #expect(id.count == Self.uuidCharacters)
      #expect(id.wholeMatch(of: Self.uuidV4) != nil)
      #expect(isValidMessageID(id))
    }
  }

  // MARK: - The onion frame cap

  @Test("should hold the largest whistle frame of the size ladder under the onion frame cap")
  func largestWhistleFrameFitsTheCap() {
    // A whistle text of 16 000 four-byte characters, through the ratchet and the padding: 242 108 B
    // by the mediator's frame_budget test, 241 645 B by navia's frame_sizes test. Over 250 000 B
    // the cap would have to rise with the mediator's default (256 KiB).
    let largestWhistleFrame = 242_108

    #expect(AppConstants.Whistle.maxFrameBytes == 256 * 1_024)
    #expect(largestWhistleFrame <= AppConstants.Whistle.maxFrameBytes)
  }
}

/// The port of nyx-android's `FrameTooLargeExceptionTest`: what a frame refused for its size tells
/// the callers that catch it and the logs they write it to.
struct FrameTooLargeTests {
  @Test("should carry the two sizes only, grouped so the log sanitiser keeps them")
  func carriesGroupedSizes() {
    // Given
    let refused = FrameTooLargeError(frameBytes: 786_433, limitBytes: 786_432)

    // Then a bare six-digit number would be redacted as a PIN
    #expect(refused.message == "Frame of 786,433 bytes is over the 786,432-byte budget")
    #expect(LogSanitizer.sanitize(refused.message) == refused.message)
    // and the line a logged error writes keeps them too
    #expect(LogSanitizer.describeError(refused) == "FrameTooLargeError: \(refused.message)")
  }

  @Test("should be neither an IllegalStateException nor an IllegalArgumentException")
  func isAnErrorOfItsOwn() {
    // A caller tells a refused frame from a lost connection or invalid input by its type
    let refused: any Error = FrameTooLargeError(frameBytes: 786_433, limitBytes: 786_432)

    #expect(!(refused is AppError))
    #expect(refused is FrameTooLargeError)
  }

  @Test("should refuse a frame over the budget, and only such a frame")
  func refusesOnlyFramesOverBudget() throws {
    let limit = AppConstants.WebSocket.maxFrameBytes
    let atBudget = String(repeating: "a", count: limit)
    // Two bytes a character: the budget is held in UTF-8 bytes, not characters
    let overBudget = String(repeating: "š", count: limit / 2) + "a"

    #expect(throws: Never.self) { try FrameBudget.check(atBudget) }
    #expect(throws: FrameTooLargeError(frameBytes: Int64(limit) + 1, limitBytes: Int64(limit))) {
      try FrameBudget.check(overBudget)
    }
  }
}
