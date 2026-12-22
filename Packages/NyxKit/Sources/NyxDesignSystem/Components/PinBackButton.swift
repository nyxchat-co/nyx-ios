import NyxL10n
import SwiftUI

/// The back arrow in the top-left corner of every PIN screen that can be left, "Go back". The lock
/// screen has none; no PIN screen has a Cancel button.
public struct PinBackButton: View {
  @Environment(\.nyxTheme) private var theme
  let action: () -> Void

  public init(action: @escaping () -> Void) {
    self.action = action
  }

  public var body: some View {
    NyxIconButton(action: action) {
      NyxIconView(
        icon: .chevronLeft,
        size: NyxDimensions.iconSizeMedium,
        label: L10n.string(.settingsContentDescBack)
      )
      .foregroundStyle(theme.colors.content)
      .flipsForRightToLeftLayoutDirection(true)
    }
  }
}
