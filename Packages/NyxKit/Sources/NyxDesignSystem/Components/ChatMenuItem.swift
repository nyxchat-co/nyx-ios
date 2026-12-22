import NyxL10n
import SwiftUI

/// A row of a bottom sheet's menu: a 24 point glyph and `label`, 20 points
/// apart, with 20 points either side and 12 above and below, which makes the 48 point target.
///
/// A `caption` sits under `label` at `textGapTight`, in line with it.
///
/// A tap calls `action`. VoiceOver reads it as a button named `label`; the glyph is not read.
public struct ChatMenuItem: View {
  @Environment(\.nyxTheme) private var theme
  private static let captionStyle = NyxTypography.ambient.merging(
    fontFamily: .inter, fontWeight: .normal, fontSize: .ui(12))
  let label: String
  let caption: String?
  let icon: NyxIcon
  let dimmed: Bool
  let action: () -> Void

  public init(
    label: String, caption: String? = nil, icon: NyxIcon, dimmed: Bool = false,
    action: @escaping () -> Void
  ) {
    self.label = label
    self.caption = caption
    self.icon = icon
    self.dimmed = dimmed
    self.action = action
  }

  public var body: some View {
    Button(action: action) {
      HStack(spacing: .ui(20)) {
        NyxIconView(icon: icon, size: NyxDimensions.iconSizeMedium)
          .foregroundStyle(theme.colors.content)
        VStack(alignment: .leading, spacing: NyxDimensions.textGapTight) {
          Text(label)
            .nyxTextStyle(ComponentTextStyles.chatMenuLabel)
            .foregroundStyle(theme.colors.content)
            .multilineTextAlignment(.leading)
          if let caption {
            Text(caption)
              .nyxTextStyle(Self.captionStyle)
              .foregroundStyle(theme.colors.content.copy(alpha: 0.75))
              .multilineTextAlignment(.leading)
          }
        }
      }
      .padding(.horizontal, .ui(20))
      .padding(.vertical, .ui(12))
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .buttonStyle(NyxPressStyle())
    .opacity(dimmed ? 0.4 : 1)
  }
}

#Preview("ChatMenuItem") {
  VStack(spacing: 0) {
    ChatMenuItem(label: L10n.string(.whistlesCloseAction), icon: .circleMinus) {}
    ChatMenuItem(label: L10n.string(.groupLeaveAction), icon: .logout) {}
    ChatMenuItem(label: L10n.string(.chatMenuActionDelete), icon: .trash) {}
  }
  .frame(maxHeight: .infinity, alignment: .top)
  .background(NyxPalette.dark.background)
  .nyxTheme()
}
