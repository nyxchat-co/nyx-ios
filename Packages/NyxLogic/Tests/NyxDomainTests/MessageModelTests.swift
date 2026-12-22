import Foundation
import NyxFoundation
import Testing

@testable import NyxDomain

/// `Message` and `MessageSearchResult`: the deleted mark, a new text message, and the snippet a
/// search result shows around its match.
struct MessageModelTests {
  private func message(timestamp: Int64, deletedAt: Int64? = nil) -> Message {
    Message(
      id: "m-1", conversationId: "c-1", senderId: "s-1", content: "hi", timestamp: timestamp,
      status: .sent, type: .text, deletedAt: deletedAt)
  }

  @Test("should be deleted once it has a deletion time")
  func deleted() {
    #expect(message(timestamp: 1, deletedAt: 1).isDeleted)
    #expect(!message(timestamp: 1).isDeleted)
  }

  @Test("should create a text message with a fresh lowercase UUID, the clock's time and SENDING")
  func createText() {
    let clock = ManualClock(wallMillis: 1_700_000_123_456)

    let first = Message.createTextMessage(
      conversationId: "c-1", senderId: "s-1", content: "hello", clock: clock)
    let second = Message.createTextMessage(
      conversationId: "c-1", senderId: "s-1", content: "hello", clock: clock)

    #expect(first.id == first.id.lowercased())
    #expect(UUID(uuidString: first.id) != nil)
    #expect(MessageId.isValid(first.id))
    #expect(first.id != second.id)
    #expect(first.timestamp == 1_700_000_123_456)
    #expect(first.status == .sending)
    #expect(first.type == .text)
    #expect(first.content == "hello")
    #expect(first.attachments.isEmpty)
    #expect(first.replyTo == nil && first.editedAt == nil && first.deletedAt == nil)
  }

  @Test("should keep the Kotlin names of the statuses and types as raw values")
  func rawValues() {
    #expect(
      MessageStatus.allCases.map(\.rawValue) == [
        "SENDING", "SENT", "DELIVERED", "READ", "FAILED", "SCHEDULED",
      ])
    #expect(
      MessageType.allCases.map(\.rawValue) == [
        "TEXT", "IMAGE", "VIDEO", "AUDIO", "FILE", "LOCATION", "SYSTEM",
      ])
  }

  // MARK: MessageSearchResult.getMatchSnippet

  private func result(_ content: String, type: ConversationType = .direct) -> MessageSearchResult {
    MessageSearchResult(
      messageId: "m-1", conversationId: "c-1", conversationName: "Alice",
      conversationAvatarUrl: nil, conversationType: type, senderName: "Alice", senderId: "s-1",
      messageContent: content, timestamp: 0, isFromCurrentUser: false)
  }

  @Test("should show a short message whole around its match")
  func shortMessage() {
    let snippet = result("Hello world, this is a test message").getMatchSnippet("world")

    #expect(
      snippet
        == MatchSnippet(
          beforeMatch: "Hello ", matchText: "world", afterMatch: ", this is a test message"))
    #expect(snippet.hasMatch)
  }

  @Test("should match whatever the case, and show the match as written")
  func caseInsensitive() {
    let snippet = result("Hello World").getMatchSnippet("wORLD")

    #expect(snippet == MatchSnippet(beforeMatch: "Hello ", matchText: "World", afterMatch: ""))
  }

  @Test("should centre a window of maxLength on the match and mark both cuts")
  func window() {
    let content = String(repeating: "a", count: 100) + "needle" + String(repeating: "b", count: 100)

    let snippet = result(content).getMatchSnippet("needle", maxLength: 20)

    #expect(snippet.beforeMatch == "..." + String(repeating: "a", count: 7))
    #expect(snippet.matchText == "needle")
    #expect(snippet.afterMatch == String(repeating: "b", count: 7) + "...")
  }

  @Test("should cut a message with no match to maxLength - 3 and three dots")
  func noMatch() {
    let long = result(String(repeating: "x", count: 70)).getMatchSnippet("zzz")
    let atMax = result(String(repeating: "x", count: 60)).getMatchSnippet("zzz")

    #expect(
      long
        == MatchSnippet(
          beforeMatch: String(repeating: "x", count: 57) + "...", matchText: "", afterMatch: ""))
    #expect(!long.hasMatch)
    #expect(atMax.beforeMatch == String(repeating: "x", count: 60))
  }

  @Test("should find no match in an empty query, as SearchText does")
  func emptyQuery() {
    let snippet = result("abc").getMatchSnippet("")

    #expect(snippet == MatchSnippet(beforeMatch: "abc", matchText: "", afterMatch: ""))
  }

  @Test("should count the window in UTF-16 units, as Android does")
  func utf16Window() {
    let content = String(repeating: "🙂", count: 10) + "x"

    let snippet = result(content).getMatchSnippet("x", maxLength: 5)

    // matchIndex 20, window from 20 - 2 = 18: one emoji before the match
    #expect(snippet.beforeMatch == "...🙂")
    #expect(snippet.matchText == "x")
    #expect(snippet.afterMatch == "")
  }

  @Test("should cut each part at the message's ends where Android's substring would throw")
  func clampsWhereAndroidThrows() {
    // A query longer than maxLength puts the window's start past the match
    #expect(
      result("abcdefghij").getMatchSnippet("abcdefghij", maxLength: 4)
        == MatchSnippet(beforeMatch: "...", matchText: "abcdefghij", afterMatch: ""))
    // Lowercasing İ gives two units, but the match is found on the message as written
    #expect(
      result("İx").getMatchSnippet("x")
        == MatchSnippet(beforeMatch: "İ", matchText: "x", afterMatch: ""))
    // A maxLength under 3 leaves nothing of a message with no match but the dots
    #expect(
      result("abcdef").getMatchSnippet("z", maxLength: 2)
        == MatchSnippet(beforeMatch: "...", matchText: "", afterMatch: ""))
  }

  @Test("should tell a group message by its conversation type")
  func groupMessage() {
    #expect(result("a", type: .group).isGroupMessage)
    #expect(!result("a", type: .direct).isGroupMessage)
    #expect(!result("a", type: .whistle).isGroupMessage)
  }
}
