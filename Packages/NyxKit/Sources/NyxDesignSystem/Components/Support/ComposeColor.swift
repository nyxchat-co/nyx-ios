import SwiftUI

extension NyxColor {
  /// This colour with its alpha replaced, as Compose's `Color.copy(alpha =)` does for an sRGB
  /// colour: the alpha channel becomes `alpha × 255 + 0.5` truncated, `alpha` clamped to 0...1,
  /// so `theme.colors.content.copy(alpha: 0.25)` is `0x40FFFFFF`, Android's `Color.White.copy(alpha = 0.25f)`.
  public func copy(alpha: Float) -> NyxColor {
    let clamped = min(max(alpha, 0), 1)
    let channel = UInt32(clamped * 255 + 0.5)
    return NyxColor(argb: (channel << 24) | (argb & 0x00FF_FFFF))
  }
}

/// Compose's `Color.Transparent`.
public enum ComposeColors {
  public static let transparent = NyxColor(argb: 0x0000_0000)
}

private struct NyxContentColorKey: EnvironmentKey {
  static let defaultValue = NyxTheme.dark.colorScheme.onBackground
}

extension EnvironmentValues {
  /// The colour of content that does not set its own, as Compose's `LocalContentColor`: the
  /// ripple of a plain `clickable`, the tint of an icon that names no colour and a `Text` whose
  /// style has none. `MainActivity` draws every screen and dialog of the app in a `Surface` of the
  /// background colour, which sets it to `onBackground`, so that is its value unless a view sets
  /// another; `nyxTheme(_:)` sets it for the palette in force.
  public var nyxContentColor: NyxColor {
    get { self[NyxContentColorKey.self] }
    set { self[NyxContentColorKey.self] = newValue }
  }
}
