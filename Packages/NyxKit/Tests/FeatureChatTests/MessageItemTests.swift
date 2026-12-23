import NyxDesignSystem
import NyxDomain
import NyxL10n
import NyxTestSupport
import SwiftUI
import Testing

@testable import FeatureChat

/// What a message row draws beside its time and what VoiceOver reads of the encryption notice.
///
/// No delivery or read glyphs is a product decision on both platforms (`docs/parity.md`, Chat
/// status icon): only a FAILED message carries a mark.
@MainActor
struct MessageItemTests {
  @Test(
    "a message on its way, sent, delivered or read draws no glyph and says nothing",
    arguments: [MessageStatus.sending, .sent, .delivered, .read])
  func noStatusGlyph(status: MessageStatus) {
    #expect(MessageStatusIcon.appearance(status) == nil)
  }

  @Test("a failed message draws the error outline, labelled Not sent")
  func failedMark() throws {
    let appearance = try #require(MessageStatusIcon.appearance(.failed))

    #expect(appearance.icon == .alertTriangle)
    #expect(appearance.labelKey == .chatMessageStatusFailed)
  }

  @Test("only a failed message offers Retry, and only where the conversation takes new messages")
  func retryOnFailedOnly() {
    for status in [MessageStatus.sending, .sent, .delivered, .read] {
      #expect(!OwnMessageRow.showsRetry(status: status, canRetry: true))
    }
    #expect(OwnMessageRow.showsRetry(status: .failed, canRetry: true))
  }

  @Test("a failed attachment whose source is gone offers no Retry, a retryable failure does")
  func noRetryWhenSourceGone() throws {
    let gone = MediaSummary(items: [], failure: .sourceGone)
    let slow = MediaSummary(items: [], failure: .serverUnavailable)

    let goneFooter = try #require(
      OwnMessageRow.footer(status: .failed, media: gone, canRetry: true))
    let slowFooter = try #require(
      OwnMessageRow.footer(status: .failed, media: slow, canRetry: true))

    #expect(!goneFooter.showsRetry)
    #expect(slowFooter.showsRetry)
  }

  @Test("a bubble's marks take the colour of its own text, the current one a step stronger")
  func searchMarks() {
    let content = NyxPalette.dark.content
    let other = SearchHighlight.attributes(content: content, font: .body)
    let current = SearchHighlight.attributes(content: content, font: .body, isCurrent: true)

    #expect(other.foregroundColor == content.copy(alpha: 1).color)
    #expect(other.backgroundColor == content.copy(alpha: 0.14).color)
    #expect(current.backgroundColor == content.copy(alpha: 0.28).color)
  }

  @Test("a bubble marks each match by its UTF-16 offsets, over the text as written")
  func markedText() {
    // A decomposed accent and an emoji: the offsets count code units, the attributes scalars
    let text = "\u{1F44D} cafe\u{0301} and CAF\u{00C9}"
    let ranges = ChatSearch.matchRanges(text, query: "cafe")

    let marked = MessageBodyText.marked(
      text, ranges: ranges, isCurrent: false, markFont: .body, color: NyxPalette.dark.content)

    let runs = marked.runs.filter { $0.backgroundColor != nil }
    #expect(runs.map { String(marked[$0.range].characters) } == ["cafe\u{0301}", "CAF\u{00C9}"])
  }

  @Test("a search mark is drawn in the mark colour, not in the blended text colour")
  func markUsesMarkColor() throws {
    let content = NyxPalette.dark.content
    let blended = NyxColor(argb: 0xFF80_8080)

    let marked = MessageBodyText.marked(
      "see now", ranges: [4..<7], isCurrent: false, markFont: .body, color: blended,
      markColor: content)

    let run = try #require(marked.runs.first { $0.backgroundColor != nil })
    #expect(run.backgroundColor == content.copy(alpha: 0.14).color)
    #expect(run.foregroundColor == content.copy(alpha: 1).color)
  }

  @Test("VoiceOver reads the encryption notice's text alone, not the lock's symbol name")
  func systemNoticeLabel() {
    let message = "Messages are end-to-end encrypted."

    #expect(SystemMessageItem.accessibilityLabel(message) == message)
  }

  @Test("the encryption notice says what the catalog says, in the language of the device")
  func encryptionNoticeText() {
    #expect(
      L10n.string(.chatEncryptionNotice)
        == "Messages are end-to-end encrypted. No one outside this chat, not even Nyx, can read them."
    )
  }

  @Test("the encryption notice is drawn centred, and its lock beside the text")
  func encryptionNoticeIsCentred() {
    let width = 390
    let snapshot = ViewSnapshot(
      SystemMessageItem(message: L10n.string(.chatEncryptionNotice)).nyxTheme(),
      size: CGSize(width: CGFloat(width), height: 140))

    #expect(snapshot.isDrawn)
    // Left and right of the middle the same ink: the text is centred in the plate
    let half = CGFloat(width) / 2
    let left = snapshot.count(
      near: 0x999999, tolerance: 60, in: CGRect(x: 0, y: 0, width: half, height: 140))
    let right = snapshot.count(
      near: 0x999999, tolerance: 60, in: CGRect(x: half, y: 0, width: half, height: 140))
    #expect(left > 100 && right > 100)
    #expect(abs(left - right) * 4 < left + right)
  }

  @Test(
    "received text is the opaque blend of the dimmed colour over the bubble, so emoji keep their colour"
  )
  func receivedTextIsOpaqueBlend() {
    let onSurface = NyxColor(argb: 0xFFE6_E6E6)
    let fill = MessageItemDefaults.otherBubbleFill(
      onSurface: onSurface, over: NyxColor(argb: 0xFF10_1010))

    let text = MessageItemDefaults.dimmedText(onSurface, over: fill)

    #expect(text.alpha == 255)
    #expect(text == onSurface.copy(alpha: MessageItemDefaults.bodyAlpha).compositeOver(fill))
    #expect(MessageItemDefaults.dimmedText(onSurface).alpha == 191)
  }
}
