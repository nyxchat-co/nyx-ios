import NyxDesignSystem
import SwiftUI

/// The spinner of the whistle screens: `CircularProgressIndicator()` at its default 40 dp, the
/// system's large spinner, in `onBackground` at `alpha`. The directory, the detail and the form
/// draw it at the screens' secondary alpha; the Whistles tab at the app-wide loading alpha
/// (`WhistleDefaults.progressAlpha`).
struct WhistleSpinner: View {
  var alpha: Float = WhistleDefaults.secondaryAlpha

  @Environment(\.nyxTheme) private var theme

  var body: some View {
    ProgressView()
      .progressViewStyle(.circular)
      .controlSize(.large)
      .tint(Self.tint(alpha: alpha, in: theme.colorScheme).color)
  }

  /// The spinner's colour at `alpha` in `scheme`.
  static func tint(alpha: Float, in scheme: NyxColorScheme) -> NyxColor {
    scheme.onBackground.copy(alpha: alpha)
  }
}
