/// The opacities that make up the Whistles surfaces.
///
/// These are alphas, not colours: the hue always comes from the theme's colour scheme, so the
/// directory, the organisation detail and the whistle banners follow the theme rather than pinning
/// white. Every name shared with `SettingsDefaults` carries the same value, so the two features
/// read as one visual language; `progressAlpha` names the app-wide loading alpha, which Settings
/// has no use for.
///
/// Public, as the chat screen, the attachment viewer and the group modals draw with them too.
public enum WhistleDefaults {
  /// Fill of a glass card: a directory row, the anonymity notice, the message field wrapper.
  public static let surfaceAlpha: Float = 0.05

  /// Hairline border around a glass surface.
  public static let borderAlpha: Float = 0.15

  /// Fill of an editable text field, one step brighter than a plain surface.
  public static let fieldAlpha: Float = 0.08

  /// Primary label: organisation name, section heading.
  public static let labelAlpha: Float = 1

  /// Supporting copy: description, response-time hint, character counter.
  public static let supportingAlpha: Float = 0.6

  /// Secondary text that still has to read comfortably: body copy, notice paragraphs.
  public static let secondaryAlpha: Float = 0.75

  /// Placeholder inside an empty text field.
  public static let placeholderAlpha: Float = 0.4

  /// An organisation that is not accepting whistles. Above the Material 0.38 disabled value on
  /// purpose: the row is still readable and still tappable, it just cannot be written to.
  public static let inactiveAlpha: Float = 0.45

  /// The neutral banner's wash of the content colour: a quiet strip, as a selected row is.
  public static let neutralBannerAlpha: Float = 0.08

  /// Wash behind a status chip on a whistle row.
  public static let statusChipAlpha: Float = 0.18

  /// Scrim behind a confirmation dialog, matching the delete confirmation's rgba(9,12,16,0.5).
  public static let scrimAlpha: Float = 0.5

  /// Loading spinner and loading placeholder. This is the app-wide 0.7 the chat and group screens
  /// also draw their spinners at, named here for the Whistles tab rather than a Whistles-only
  /// value.
  public static let progressAlpha: Float = 0.7
}
