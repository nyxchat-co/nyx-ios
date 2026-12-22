import NyxProtocol
import Testing

@testable import NyxDomain

/// `ReplyToCodec.isOverBudget`: nyx-android's `ReplyToCodecTest` case for the budget of the whole
/// body.
struct ReplyToBudgetTests {
  private static let url = "https://example.org/a"

  private static func big() -> LinkPreview {
    LinkPreview(
      url: url, title: "T",
      thumb: [0xFF, 0xD8, 0xFF] + [UInt8](repeating: 0, count: LinkPreviewCodec.maxThumbBytes - 3))
  }

  @Test("isOverBudget measures the whole serialised object, not the text alone")
  func measuresTheWholeObject() {
    let nearly =
      "\(Self.url) " + String(repeating: "x", count: MessageText.maxChatTextBytes - 22 - 100)

    #expect(!MessageText.isOverChatBudget(nearly))
    #expect(!ReplyToCodec.isOverBudget("short \(Self.url)", replyTo: nil, linkPreview: Self.big()))
    #expect(ReplyToCodec.isOverBudget(nearly, replyTo: nil, linkPreview: Self.big()))
    #expect(!ReplyToCodec.isOverBudget(nearly, replyTo: nil, linkPreview: nil))
  }

  @Test("a reply counts as well as a preview")
  func aReplyCounts() {
    let quote = ReplyTo(id: "orig", senderId: "did:key:zBob", kind: .text, text: "lunch?")
    let nearly =
      "\(Self.url) " + String(repeating: "x", count: MessageText.maxChatTextBytes - 22 - 100)

    #expect(ReplyToCodec.isOverBudget(nearly, replyTo: quote, linkPreview: Self.big()))
    #expect(!ReplyToCodec.isOverBudget("hi", replyTo: quote, linkPreview: nil))
  }

  @Test("a timer counts as well")
  func aTimerCounts() {
    let timer = ChatTimer(secs: 86_400, rev: 3)
    let limit = MessageText.maxChatTextBytes
    let fitsPlain = String(repeating: "x", count: limit - 10)

    #expect(!ReplyToCodec.isOverBudget(fitsPlain, replyTo: nil, linkPreview: nil))
    #expect(ReplyToCodec.isOverBudget(fitsPlain, replyTo: nil, linkPreview: nil, timer: timer))
    #expect(!ReplyToCodec.isOverBudget("hi", replyTo: nil, linkPreview: nil, timer: timer))
  }
}
