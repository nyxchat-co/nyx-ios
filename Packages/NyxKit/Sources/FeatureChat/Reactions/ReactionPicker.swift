import NyxDesignSystem
import NyxDomain
import NyxL10n
import SwiftUI

/// The quick reactions, on the top of the selection panel while exactly one message is
/// selected: the six emoji of `bar`, then a plus that opens the full picker. The emoji we already
/// hold is marked, and tapping it takes it back, as under the bubble. nyx-android's
/// `ReactionPickerBar`.
struct ReactionPicker: View {
  let bar: [String]
  let held: String?
  let onPick: (String) -> Void
  let onMore: () -> Void

  @Environment(\.nyxTheme) private var theme

  /// `EMOJI_SIZE`: 24 sp.
  static let emojiSize: CGFloat = .ui(24)

  /// `HELD_ALPHA`.
  static let heldAlpha: Float = 0.25

  private static let markSize: CGFloat = .ui(40)

  var body: some View {
    HStack(spacing: 0) {
      ForEach(bar, id: \.self) { emoji in
        let isHeld = held.map { KotlinText.equals($0, emoji) } ?? false
        let label =
          isHeld ? L10n.string(.messageReactRemove) : L10n.string(.messageReactWith, emoji)
        Button {
          onPick(emoji)
        } label: {
          Text(emoji)
            .emojiFont(size: Self.emojiSize)
            .frame(width: Self.markSize, height: Self.markSize)
            .background(
              isHeld ? theme.colors.content.copy(alpha: Self.heldAlpha).color : .clear, in: Circle()
            )
            .frame(maxWidth: .infinity, minHeight: NyxDimensions.minTouchTarget)
            .contentShape(Rectangle())
        }
        .buttonStyle(NyxPressStyle())
        .accessibilityLabel(label)
        .accessibilityAddTraits(isHeld ? .isSelected : [])
      }
      Button(action: onMore) {
        PlusMark()
          .stroke(theme.colors.content, style: StrokeStyle(lineWidth: 2, lineCap: .round))
          .frame(width: .ui(14), height: .ui(14))
          .frame(width: Self.markSize, height: Self.markSize)
          .background(theme.colors.content.copy(alpha: 0.12).color, in: Circle())
          .frame(maxWidth: .infinity, minHeight: NyxDimensions.minTouchTarget)
          .contentShape(Rectangle())
      }
      .buttonStyle(NyxPressStyle())
      .accessibilityLabel(L10n.string(.chatReactionMore))
    }
    .frame(maxWidth: CGFloat(ReactionRules.quickEmoji.count + 1) * NyxDimensions.minTouchTarget)
    .frame(maxWidth: .infinity)
    .padding(.horizontal, NyxDimensions.spacingSmall)
    .padding(.vertical, NyxDimensions.spacingXSmall)
  }
}

private struct PlusMark: Shape {
  func path(in rect: CGRect) -> Path {
    var path = Path()
    path.move(to: CGPoint(x: rect.minX, y: rect.midY))
    path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
    path.move(to: CGPoint(x: rect.midX, y: rect.minY))
    path.addLine(to: CGPoint(x: rect.midX, y: rect.maxY))
    return path
  }
}

private struct EmojiFont: ViewModifier {
  @NyxScale(relativeTo: .body) private var point
  let size: CGFloat

  func body(content: Content) -> some View {
    content.font(.system(size: size * point))
  }
}

extension View {
  /// Draws emoji in the system font. Inter has no emoji, and a bundled font set through
  /// `Font.custom` leaves them as missing-glyph boxes, so emoji never take a `nyxTextStyle`.
  func emojiFont(size: CGFloat) -> some View {
    modifier(EmojiFont(size: size))
  }
}
