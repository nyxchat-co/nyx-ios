import NyxDesignSystem
import SwiftUI

extension View {
  /// Draws the text in `style`, as `nyxTextStyle(_:)` does, in Compose's line box: each line
  /// `style.lineHeight` tall, the extra split above the first line and below the last, so a
  /// settings text stands as tall as on Android whether it takes one line or several. It is
  /// NyxDesignSystem's `nyxTextStyleInLineBox(_:)`, which the other screens share.
  func settingsTextStyle(_ style: NyxTextStyle) -> some View {
    nyxTextStyleInLineBox(style)
  }
}

/// The half leading Compose puts above the first line of a text and below its last:
/// NyxDesignSystem's `ComposeLineBox`.
typealias SettingsLineBox = ComposeLineBox
