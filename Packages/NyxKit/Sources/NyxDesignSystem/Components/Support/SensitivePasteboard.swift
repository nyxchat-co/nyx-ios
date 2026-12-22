import Foundation
import UIKit
import UniformTypeIdentifiers

/// What a copy writes to: `UIPasteboard`, as a protocol so a test sees the options of the write.
public protocol PasteboardWriting {
  func setItems(_ items: [[String: Any]], options: [UIPasteboard.OptionsKey: Any])
}

extension UIPasteboard: PasteboardWriting {}

/// Puts text the app copies on the pasteboard so that it stays on this phone and goes away: the
/// iOS counterpart of nyx-android's `SensitiveClip`, which marks a clip sensitive so that the
/// system keeps it out of the clipboard preview. What a user copies from a chat, a link in a
/// message say, can name a person or a place. `localOnly` keeps it off Universal Clipboard, so it
/// does not appear on the user's other devices, and the expiry takes it off the pasteboard after
/// `lifetime`, so an app that reads the pasteboard later does not find it.
public enum SensitivePasteboard {
  /// How long a copy stays on the pasteboard, in seconds.
  public static let lifetime: TimeInterval = 60

  /// Replaces the contents of `pasteboard` with `text`, as plain text, local only and expiring
  /// `lifetime` seconds after `now`.
  @MainActor
  public static func copy(
    _ text: String, to pasteboard: any PasteboardWriting = UIPasteboard.general,
    now: Date = Date()
  ) {
    pasteboard.setItems(
      [[UTType.utf8PlainText.identifier: text]],
      options: [
        .localOnly: true,
        .expirationDate: now.addingTimeInterval(lifetime),
      ])
  }
}
