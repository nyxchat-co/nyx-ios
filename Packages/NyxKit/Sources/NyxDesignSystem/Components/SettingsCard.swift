import SwiftUI

/// The glass card and hairline of a settings section, for a card that stands on its own: the
/// Settings rows and the error boxes (`ErrorBanner`) share it.
public struct SettingsCard<Content: View>: View {
  private let content: () -> Content

  @Environment(\.nyxTheme) private var theme

  public init(@ViewBuilder content: @escaping () -> Content) {
    self.content = content
  }

  public var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      content()
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(.vertical, NyxDimensions.spacingXSmall)
    .background(
      theme.colorScheme.onSurface.copy(alpha: SettingsDefaults.surfaceAlpha),
      in: RoundedRectangle(cornerRadius: NyxDimensions.cornerRadiusXLarge)
    )
    .overlay(
      RoundedRectangle(cornerRadius: NyxDimensions.cornerRadiusXLarge)
        .strokeBorder(
          theme.colorScheme.onSurface.copy(alpha: SettingsDefaults.borderAlpha),
          lineWidth: NyxDimensions.borderWidthThin)
    )
  }
}
