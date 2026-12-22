import NyxL10n
import SwiftUI

/// The mark for a muted conversation, shared by the chat list row and the chat header.
public struct MutedMark: View {
  @Environment(\.nyxTheme) private var theme

  public init() {}

  public var body: some View {
    NyxIconView(
      icon: .volumeOff,
      size: NyxDimensions.statusIconSize,
      label: L10n.string(.chatMutedLabel)
    )
    .foregroundStyle(theme.colors.contentSecondary)
  }
}
