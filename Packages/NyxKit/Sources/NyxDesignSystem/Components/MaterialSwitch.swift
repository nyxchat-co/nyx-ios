import SwiftUI

/// The colours of a `MaterialSwitch`: Material 3's `SwitchColors` without the icon colours, as
/// `SwitchDefaults.colors(...)` builds them over the theme.
public struct MaterialSwitchColors: Sendable, Hashable {
  public var checkedThumb: NyxColor
  public var checkedTrack: NyxColor
  public var checkedBorder: NyxColor
  public var uncheckedThumb: NyxColor
  public var uncheckedTrack: NyxColor
  public var uncheckedBorder: NyxColor
  public var disabledCheckedThumb: NyxColor
  public var disabledCheckedTrack: NyxColor
  public var disabledCheckedBorder: NyxColor
  public var disabledUncheckedThumb: NyxColor
  public var disabledUncheckedTrack: NyxColor
  public var disabledUncheckedBorder: NyxColor

  /// `SwitchDefaults.colors()` over `scheme`, with the given colours in place of the defaults:
  /// the `SwitchTokens` of Material 3 1.4. The disabled colours lie composited over `surface`, as
  /// Compose's `compositeOver(colorScheme.surface)` does.
  public init(
    scheme: NyxColorScheme,
    checkedThumb: NyxColor? = nil,
    checkedTrack: NyxColor? = nil,
    checkedBorder: NyxColor? = nil,
    uncheckedThumb: NyxColor? = nil,
    uncheckedTrack: NyxColor? = nil,
    uncheckedBorder: NyxColor? = nil
  ) {
    let surface = scheme.surface
    self.checkedThumb = checkedThumb ?? scheme.background
    self.checkedTrack = checkedTrack ?? scheme.onBackground
    self.checkedBorder = checkedBorder ?? ComposeColors.transparent
    self.uncheckedThumb = uncheckedThumb ?? scheme.outline
    self.uncheckedTrack = uncheckedTrack ?? scheme.surfaceContainerHighest
    // `UnselectedFocusTrackOutlineColor`, which the 1.4 defaults use for the border.
    self.uncheckedBorder = uncheckedBorder ?? scheme.outline
    self.disabledCheckedThumb = scheme.surface.copy(alpha: 1).compositeOver(surface)
    self.disabledCheckedTrack = scheme.onSurface.copy(alpha: 0.12).compositeOver(surface)
    self.disabledCheckedBorder = ComposeColors.transparent
    self.disabledUncheckedThumb = scheme.onSurface.copy(alpha: 0.38).compositeOver(surface)
    self.disabledUncheckedTrack = scheme.surfaceContainerHighest.copy(alpha: 0.12)
      .compositeOver(surface)
    self.disabledUncheckedBorder = scheme.onSurface.copy(alpha: 0.12).compositeOver(surface)
  }

  public func thumb(enabled: Bool, checked: Bool) -> NyxColor {
    switch (enabled, checked) {
    case (true, true): checkedThumb
    case (true, false): uncheckedThumb
    case (false, true): disabledCheckedThumb
    case (false, false): disabledUncheckedThumb
    }
  }

  public func track(enabled: Bool, checked: Bool) -> NyxColor {
    switch (enabled, checked) {
    case (true, true): checkedTrack
    case (true, false): uncheckedTrack
    case (false, true): disabledCheckedTrack
    case (false, false): disabledUncheckedTrack
    }
  }

  /// The track outline's colour.
  public func border(enabled: Bool, checked: Bool) -> NyxColor {
    switch (enabled, checked) {
    case (true, true): checkedBorder
    case (true, false): uncheckedBorder
    case (false, true): disabledCheckedBorder
    case (false, false): disabledUncheckedBorder
    }
  }
}

/// A Material 3 `Switch` drawn for a row that takes the taps itself: Compose's `Switch` with
/// `onCheckedChange = null`, which takes no touches and no focus of its own, so VoiceOver finds
/// one control, the row, as TalkBack does. It is 52 by 32 points, with no touch target around it.
///
/// The track is a capsule outlined 2 points inside its edge; the thumb is 16 points across, 8 from
/// the leading edge, while off and 24 points, 4 from the trailing edge, while on, and moves and
/// grows with Material's standard fast spatial spring (stiffness 1400, damping ratio 0.9). The
/// colours change at once, as Compose's do. A switch that takes no touches has no pressed thumb.
public struct MaterialSwitch: View {
  /// `SwitchTokens.TrackWidth`.
  public static let trackWidth: CGFloat = .ui(52)
  /// `SwitchTokens.TrackHeight`.
  public static let trackHeight: CGFloat = .ui(32)
  /// `SwitchTokens.TrackOutlineWidth`.
  public static let outlineWidth: CGFloat = 2
  /// `SwitchTokens.SelectedHandleWidth`.
  public static let checkedThumbSize: CGFloat = .ui(24)
  /// `SwitchTokens.UnselectedHandleWidth`.
  public static let uncheckedThumbSize: CGFloat = .ui(16)
  /// `MotionScheme.standard()`'s `fastSpatialSpec()`: `spring(0.9, 1400)`.
  static let thumbSpring = Spring(mass: 1, stiffness: 1400, damping: 2 * 0.9 * 1400.squareRoot())

  let checked: Bool
  let enabled: Bool
  let colors: MaterialSwitchColors

  public init(checked: Bool, enabled: Bool = true, colors: MaterialSwitchColors) {
    self.checked = checked
    self.enabled = enabled
    self.colors = colors
  }

  public static func thumbSize(checked: Bool) -> CGFloat {
    checked ? checkedThumbSize : uncheckedThumbSize
  }

  /// Where the thumb's leading edge sits from the track's: `ThumbNode`'s offsets, centred in the
  /// track's height while off, and `(52 - 24) - 4` while on.
  public static func thumbOffset(checked: Bool) -> CGFloat {
    let padding = (trackHeight - checkedThumbSize) / 2
    return checked
      ? (trackWidth - checkedThumbSize) - padding
      : (trackHeight - uncheckedThumbSize) / 2
  }

  public var body: some View {
    let size = Self.thumbSize(checked: checked)
    let offset = Self.thumbOffset(checked: checked)
    ZStack(alignment: .leading) {
      Capsule()
        .fill(colors.track(enabled: enabled, checked: checked))
        .overlay(
          Capsule().strokeBorder(
            colors.border(enabled: enabled, checked: checked), lineWidth: Self.outlineWidth))
      Circle()
        .fill(colors.thumb(enabled: enabled, checked: checked))
        .animation(.spring(Self.thumbSpring)) { thumb in
          thumb
            .frame(width: size, height: size)
            .offset(x: offset)
        }
    }
    .frame(width: Self.trackWidth, height: Self.trackHeight)
    .environment(\.layoutDirection, .leftToRight)
    .flipsForRightToLeftLayoutDirection(true)
    .allowsHitTesting(false)
    .accessibilityHidden(true)
  }
}

extension NyxColor {
  /// This colour drawn over `background`: Compose's `Color.compositeOver`, the source-over blend
  /// of the two in sRGB, each channel rounded as Compose's `Color(red, green, blue, alpha)` rounds
  /// a float to 8 bits. A fully transparent result is transparent black.
  public func compositeOver(_ background: NyxColor) -> NyxColor {
    let fgAlpha = Float(alpha) / 255
    let bgAlpha = Float(background.alpha) / 255
    let a = fgAlpha + bgAlpha * (1 - fgAlpha)
    func channel(_ fg: UInt8, _ bg: UInt8) -> Float {
      guard a != 0 else { return 0 }
      return (Float(fg) / 255 * fgAlpha + Float(bg) / 255 * bgAlpha * (1 - fgAlpha)) / a
    }
    func byte(_ value: Float) -> UInt32 {
      UInt32(min(max(value, 0), 1) * 255 + 0.5)
    }
    return NyxColor(
      argb: (byte(a) << 24) | (byte(channel(red, background.red)) << 16)
        | (byte(channel(green, background.green)) << 8) | byte(channel(blue, background.blue)))
  }
}

#Preview("MaterialSwitch") {
  let colors = MaterialSwitchColors(scheme: NyxTheme.dark.colorScheme)
  VStack(spacing: NyxDimensions.spacingMedium) {
    MaterialSwitch(checked: true, colors: colors)
    MaterialSwitch(checked: false, colors: colors)
    MaterialSwitch(checked: true, enabled: false, colors: colors)
    MaterialSwitch(checked: false, enabled: false, colors: colors)
  }
  .padding()
  .background(NyxPalette.dark.background.color)
  .nyxTheme()
}
