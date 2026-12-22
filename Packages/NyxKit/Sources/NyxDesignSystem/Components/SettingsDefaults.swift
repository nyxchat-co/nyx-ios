import CoreGraphics

/// The opacities that make up the Settings glass language.
///
/// These are opacities, not colours: the hue always comes from the theme's `onSurface` (or
/// `onBackground`), so the surfaces follow the theme rather than pinning white. They match the
/// alphas `LanguageSelectionModal` and `BottomSheetModal` already use, so the tab sits in the
/// app's existing visual language.
///
/// Public, as `SettingsToggleRow`, which the Whistles form draws too, takes its alphas.
public enum SettingsDefaults {
  /// Fill of a settings card or glass surface.
  public static let surfaceAlpha: Float = 0.05

  /// Hairline border around a glass surface.
  public static let borderAlpha: Float = 0.15

  /// Fill of an editable text field, one step brighter than a plain surface.
  public static let fieldAlpha: Float = 0.08

  /// Divider between two rows inside the same card.
  public static let dividerAlpha: Float = 0.08

  /// Primary row label.
  public static let labelAlpha: Float = 1

  /// Supporting text under a row label, and the current value on the right.
  public static let supportingAlpha: Float = 0.6

  /// Secondary text that still has to be readable: section headings, sheet body copy.
  public static let secondaryAlpha: Float = 0.75

  /// Placeholder inside an empty text field.
  public static let placeholderAlpha: Float = 0.4

  /// Trailing chevron and other decorative glyphs.
  public static let chevronAlpha: Float = 0.35

  /// A row the user cannot act on right now.
  public static let disabledAlpha: Float = 0.38

  /// Between a row's label and the supporting paragraph under it.
  public static let supportingTextSpacing: CGFloat = NyxDimensions.textGapTight
}
