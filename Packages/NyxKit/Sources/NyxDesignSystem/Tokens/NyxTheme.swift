import NyxDomain
import SwiftUI

/// The theme of the app, as `MyApplicationTheme` in `Theme.kt` provides it to Compose: the
/// Material 3 colour scheme and the app's own palette, both of the one palette in force. The text
/// styles are `NyxTypography`.
public struct NyxTheme: Hashable, Sendable {
  /// The colour scheme, which screens read as Android reads `MaterialTheme.colorScheme`.
  public let colorScheme: NyxColorScheme

  /// The colours the scheme has no slot for, which screens read as Android reads
  /// `NyxTheme.colors`.
  public let colors: NyxPalette

  public static let dark = NyxTheme(colorScheme: .dark, colors: .dark)
  public static let light = NyxTheme(colorScheme: .light, colors: .light)

  /// The theme `mode` draws, with `systemDark` whether the phone itself is dark: Android's
  /// `nyxColorsFor`.
  public static func resolved(for mode: ThemeMode, systemDark: Bool) -> NyxTheme {
    mode.isDark(systemDark: systemDark) ? .dark : .light
  }
}

private struct NyxThemeKey: EnvironmentKey {
  static let defaultValue = NyxTheme.dark
}

extension EnvironmentValues {
  /// The theme of the app; `NyxTheme.dark` unless a view sets another, so a view shown with none
  /// still reads.
  public var nyxTheme: NyxTheme {
    get { self[NyxThemeKey.self] }
    set { self[NyxThemeKey.self] = newValue }
  }
}

extension ThemeMode {
  /// The appearance the window takes for this mode: `system` leaves it to the phone.
  var preferredColorScheme: ColorScheme? {
    switch self {
    case .dark: .dark
    case .light: .light
    case .system: nil
    }
  }
}

private struct NyxThemeModifier: ViewModifier {
  let mode: ThemeMode

  /// The phone's own setting, read here, outside the preferred scheme this modifier asks for.
  @Environment(\.colorScheme) private var phoneScheme

  func body(content: Content) -> some View {
    let theme = NyxTheme.resolved(for: mode, systemDark: phoneScheme == .dark)
    return
      content
      .environment(\.nyxTheme, theme)
      .environment(\.nyxContentColor, theme.colorScheme.onBackground)
      .tint(theme.colors.accent.color)
      .preferredColorScheme(mode.preferredColorScheme)
  }
}

extension View {
  /// Applies the theme of `mode` to this view hierarchy: the palette in the environment, and the
  /// window's appearance, so system UI such as the status bar and the keyboard follows it, as
  /// Android moves the system bars with `ApplyWindowTheme`. A change of `mode` redraws everything
  /// under it in place.
  public func nyxTheme(_ mode: ThemeMode = .default) -> some View {
    modifier(NyxThemeModifier(mode: mode))
  }
}
