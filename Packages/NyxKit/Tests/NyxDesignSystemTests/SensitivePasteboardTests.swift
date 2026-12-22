import Foundation
import Testing
import UIKit
import UniformTypeIdentifiers

@testable import NyxDesignSystem

/// What Nyx puts on the pasteboard: the text of a chat is kept on this phone and expires, so it
/// does not reach another device through Universal Clipboard or stay for any app to read later.
/// The iOS counterpart of nyx-android's `SensitiveClip` (`EXTRA_IS_SENSITIVE`), which keeps a copy
/// out of the clipboard preview.
@MainActor
@Suite
struct SensitivePasteboardTests {
  @Test("should copy the text as plain text, local only, and expiring after a minute")
  func copiesLocalOnlyAndExpiring() throws {
    let pasteboard = RecordingPasteboard()
    let now = Date(timeIntervalSince1970: 1_700_000_000)

    SensitivePasteboard.copy("https://example.org/a", to: pasteboard, now: now)

    let write = try #require(pasteboard.writes.first)
    #expect(pasteboard.writes.count == 1)
    #expect(write.items.count == 1)
    #expect(write.items[0][UTType.utf8PlainText.identifier] as? String == "https://example.org/a")
    #expect(write.options[.localOnly] as? Bool == true)
    #expect(write.options[.expirationDate] as? Date == now.addingTimeInterval(60))
    #expect(SensitivePasteboard.lifetime == 60)
  }

  @Test("should leave the text on a real pasteboard for the user to paste")
  func realPasteboard() {
    let pasteboard = UIPasteboard.withUniqueName()
    defer { UIPasteboard.remove(withName: pasteboard.name) }

    SensitivePasteboard.copy("a link", to: pasteboard)

    #expect(pasteboard.string == "a link")
  }

  @Test("should replace what was copied before, not add to it")
  func replaces() throws {
    let pasteboard = RecordingPasteboard()

    SensitivePasteboard.copy("one", to: pasteboard)
    SensitivePasteboard.copy("two", to: pasteboard)

    #expect(pasteboard.writes.count == 2)
    #expect(pasteboard.writes[1].items[0][UTType.utf8PlainText.identifier] as? String == "two")
  }
}

/// A `PasteboardWriting` that records what it was given.
private final class RecordingPasteboard: PasteboardWriting {
  struct Write {
    var items: [[String: Any]]
    var options: [UIPasteboard.OptionsKey: Any]
  }

  private(set) var writes: [Write] = []

  func setItems(_ items: [[String: Any]], options: [UIPasteboard.OptionsKey: Any]) {
    writes.append(Write(items: items, options: options))
  }
}
