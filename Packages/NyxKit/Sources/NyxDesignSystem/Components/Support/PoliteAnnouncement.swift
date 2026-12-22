import Accessibility
import SwiftUI

/// What a screen says to VoiceOver without moving its focus: TalkBack's polite live region, as
/// Android's banners and Settings' profile card announce a change.
public enum PoliteAnnouncement {
  /// `text` at low priority, which VoiceOver queues until what it is saying is done.
  public static func announcement(_ text: String) -> AttributedString {
    var announcement = AttributedString(text)
    announcement.accessibilitySpeechAnnouncementPriority = .low
    return announcement
  }

  /// Speaks `text` at low priority.
  @MainActor
  public static func post(_ text: String) {
    AccessibilityNotification.Announcement(announcement(text)).post()
  }
}

/// What a screen speaks without the user moving to it: Android's live regions, polite or
/// assertive. The Whistles screens and the in-app camera speak their errors with it.
public enum LiveRegionAnnouncement {
  /// How urgently a text is spoken: `LiveRegionMode.Polite` after what VoiceOver is saying,
  /// `LiveRegionMode.Assertive` at once.
  public enum Mode: Hashable, Sendable {
    case polite
    case assertive
  }

  /// Speaks `text` in `mode`.
  @MainActor
  public static func post(_ text: String, _ mode: Mode) {
    switch mode {
    case .polite:
      PoliteAnnouncement.post(text)
    case .assertive:
      var announcement = AttributedString(text)
      announcement.accessibilitySpeechAnnouncementPriority = .high
      AccessibilityNotification.Announcement(announcement).post()
    }
  }
}

extension View {
  /// Speaks `text` in `mode` when this view appears and whenever the text changes while it is on
  /// screen, as a Compose live region speaks its content.
  public func liveRegion(_ text: String, _ mode: LiveRegionAnnouncement.Mode) -> some View {
    onAppear { LiveRegionAnnouncement.post(text, mode) }
      .onChange(of: text) { LiveRegionAnnouncement.post(text, mode) }
  }
}
