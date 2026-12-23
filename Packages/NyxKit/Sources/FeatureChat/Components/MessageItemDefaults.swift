import NyxDesignSystem
import SwiftUI

/// Shapes and opacities that make up the chat bubble language: nyx-android's
/// `MessageItemDefaults`.
///
/// Colors come from the theme, so bubbles follow it instead of pinning white. The values are the Figma frame's.
enum MessageItemDefaults {
  /// Our bubble: rounded everywhere, but on the end edge where it joins a message of the same run
  /// above (`joinsAbove`) or below (`joinsBelow`).
  static func ownBubbleShape(joinsAbove: Bool, joinsBelow: Bool) -> UnevenRoundedRectangle {
    UnevenRoundedRectangle(
      topLeadingRadius: NyxDimensions.cornerRadiusXLarge,
      bottomLeadingRadius: NyxDimensions.cornerRadiusXLarge,
      bottomTrailingRadius: joinedRadius(joinsBelow),
      topTrailingRadius: joinedRadius(joinsAbove),
      style: .circular)
  }

  /// Their bubble: the mirror of ours, joined on the start edge.
  static func otherBubbleShape(joinsAbove: Bool, joinsBelow: Bool) -> UnevenRoundedRectangle {
    UnevenRoundedRectangle(
      topLeadingRadius: joinedRadius(joinsAbove),
      bottomLeadingRadius: joinedRadius(joinsBelow),
      bottomTrailingRadius: NyxDimensions.cornerRadiusXLarge,
      topTrailingRadius: NyxDimensions.cornerRadiusXLarge,
      style: .circular)
  }

  private static func joinedRadius(_ joined: Bool) -> CGFloat {
    joined ? NyxDimensions.messageJoinedCornerRadius : NyxDimensions.cornerRadiusXLarge
  }

  /// `OTHER_BUBBLE_ALPHA`: the faint fill of their bubble, and of the system notice.
  static let otherBubbleAlpha: Float = 0.05

  /// `OTHER_BUBBLE_BORDER_ALPHA`: the hairline around their bubble.
  static let otherBubbleBorderAlpha: Float = 0.15

  /// `PENDING_BUBBLE_ALPHA`: our bubble while it is on its way or failed, so "on its way" and
  /// "delivered" differ before the reader has looked at the glyph.
  static let pendingBubbleAlpha: Float = 0.55

  /// Their bubble's fill with the chat background under it already mixed in: the wallpaper does
  /// not show through a bubble.
  static func otherBubbleFill(onSurface: NyxColor, over background: NyxColor) -> NyxColor {
    onSurface.copy(alpha: otherBubbleAlpha).compositeOver(background)
  }

  /// The hairline of their bubble, mixed over the bubble's own opaque fill.
  static func otherBubbleBorder(onSurface: NyxColor, over fill: NyxColor) -> NyxColor {
    onSurface.copy(alpha: otherBubbleBorderAlpha).compositeOver(fill)
  }

  /// Our bubble's accent gradient at `alpha` of its own, mixed over the chat background so that
  /// no stop is translucent.
  static func ownBubbleFill(
    _ accent: NyxGradient, alpha: Float, over background: NyxColor
  ) -> NyxGradient {
    solid(accent, alpha: alpha, over: background)
  }

  /// `gradient` with every stop at `alpha` times its own, mixed over `background`.
  static func solid(_ gradient: NyxGradient, alpha: Float = 1, over background: NyxColor)
    -> NyxGradient
  {
    NyxGradient(
      colors: gradient.colors.map {
        $0.copy(alpha: Float($0.alpha) / 255 * alpha).compositeOver(background)
      },
      start: gradient.start, end: gradient.end)
  }

  /// `BODY_ALPHA`: the text of their bubble.
  static let bodyAlpha: Float = 0.75

  /// `bodyAlpha` of `onBubble` as the opaque colour it looks like over `backdrop`. Text in it looks
  /// the same as dimmed text, but a colour emoji in it keeps its own colours: glyphs are drawn
  /// with the text colour's alpha, so a translucent colour would dim them too. Without a backdrop
  /// (our own bubbles, the composer bars) the colour stays translucent.
  static func dimmedText(_ onBubble: NyxColor, over backdrop: NyxColor? = nil) -> NyxColor {
    let dimmed = onBubble.copy(alpha: bodyAlpha)
    return backdrop.map { dimmed.compositeOver($0) } ?? dimmed
  }

  /// `META_ALPHA`: times, status glyphs, date separators and the system notice.
  static let metaAlpha: Float = 0.5
}
