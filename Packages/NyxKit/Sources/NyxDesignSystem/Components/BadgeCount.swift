import NyxL10n
import SwiftUI

/// What `BadgeCount` shows for a count.
public enum BadgeCountFormat {
  /// The text of the badge: the count, or "9+" above 9.
  public static func text(for count: Int) -> String {
    count > 9 ? "9+" : String(count)
  }

  /// Whether the badge is a circle, for a count below 10; a longer count draws a pill with 4
  /// points either side of the text.
  public static func isSingleDigit(_ count: Int) -> Bool {
    count < 10
  }
}

/// The unread count of a chat row and of the navigation bar: a white circle or
/// pill, 16 points tall, with the count in dark text, inside a 4 point glass ring.
///
/// The visible text stops at "9+", so VoiceOver reads `contentDescription`, by default the real
/// count as "142 unread messages" (`unread_messages_count`), in place of the text.
public struct BadgeCount: View {
  @Environment(\.nyxTheme) private var theme
  /// The height and the least width of the white badge, 16 dp.
  static let badgeSize: CGFloat = .ui(16)

  let count: Int
  let contentDescription: String?

  /// `contentDescription` nil reads the `unread_messages_count` plural of `count`.
  public init(count: Int, contentDescription: String? = nil) {
    self.count = count
    self.contentDescription = contentDescription
  }

  public var body: some View {
    // CircleShape for one digit and RoundedCornerShape(50.dp) for more: both capsules at 16 dp.
    BadgeCapsule(
      text: BadgeCountFormat.text(for: count), isNarrow: BadgeCountFormat.isSingleDigit(count),
      label: contentDescription ?? L10n.plural(.unreadMessagesCount, count: count))
  }
}

/// The `@` beside a chat's unread count while one of its unread messages mentions us, drawn as the
/// count is.
public struct MentionMark: View {
  public init() {}

  public var body: some View {
    BadgeCapsule(text: "@", isNarrow: true, label: L10n.string(.chatItemMentionMark))
  }
}

/// The white capsule of `BadgeCount` and `MentionMark`, ringed in glass.
private struct BadgeCapsule: View {
  @Environment(\.nyxTheme) private var theme

  let text: String
  let isNarrow: Bool
  let label: String

  var body: some View {
    Text(text)
      .nyxTextStyle(ComponentTextStyles.badge)
      .dynamicTypeSize(...DynamicTypeSize.large)
      .foregroundStyle(theme.colors.onContent)
      .multilineTextAlignment(.center)
      .padding(.horizontal, isNarrow ? 0 : 4)
      .frame(minWidth: BadgeCount.badgeSize)
      .frame(height: BadgeCount.badgeSize)
      .background(theme.colors.content, in: Capsule())
      .padding(.ui(4))
      .glassRing(in: Capsule())
      .accessibilityElement(children: .ignore)
      .accessibilityLabel(label)
  }
}

#Preview("BadgeCount") {
  HStack(spacing: NyxDimensions.spacingMedium) {
    BadgeCount(count: 3)
    BadgeCount(count: 42)
    BadgeCount(count: 142)
  }
  .frame(maxWidth: .infinity, maxHeight: .infinity)
  .background(NyxPalette.dark.background)
  .nyxTheme()
}
