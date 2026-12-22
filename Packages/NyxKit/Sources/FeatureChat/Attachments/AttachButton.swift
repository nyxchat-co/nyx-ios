import NyxDesignSystem
import NyxDomain
import NyxL10n
import SwiftUI

/// The composer's "+" attach control (`docs/protocols/attachments.md`, "On the device"): Figma's 24
/// pt glyph inside a 48 pt touch target.
///
/// While `enabled` it opens the attach sheet; otherwise it is dimmed and announced disabled.
///
/// While `busy`, picks are being staged or read for their kind: the glyph gives way to a
/// spinner and the control takes no tap until the sheet's decision is in.
struct AttachButton: View {
  let enabled: Bool
  let onClick: () -> Void
  var busy = false

  @Environment(\.nyxTheme) private var theme

  /// The control's spoken label and its action label: "Attach a photo or file".
  var label: String { L10n.string(.contentDescAttach) }

  var body: some View {
    Button(action: onClick) {
      ZStack {
        if busy {
          ProgressView()
            .progressViewStyle(.circular)
            .tint(theme.colorScheme.onBackground.color)
            .frame(width: NyxDimensions.iconSizeMedium, height: NyxDimensions.iconSizeMedium)
        } else {
          NyxIconView(icon: .plus, size: NyxDimensions.iconSizeMedium)
            .foregroundStyle(
              theme.colorScheme.onBackground.copy(
                alpha: enabled ? 1 : AttachmentDefaults.disabledAlpha))
        }
      }
      .frame(width: NyxDimensions.minTouchTarget, height: NyxDimensions.minTouchTarget)
      .contentShape(Circle())
    }
    .buttonStyle(NyxPressStyle())
    .clipShape(Circle())
    .disabled(busy || !enabled)
    .accessibilityRepresentation {
      Button(label, action: onClick)
        .disabled(busy || !enabled)
    }
  }
}

#Preview("AttachButton") {
  HStack {
    AttachButton(enabled: true, onClick: {})
    AttachButton(enabled: false, onClick: {})
    AttachButton(enabled: true, onClick: {}, busy: true)
  }
  .padding()
  .background(NyxPalette.dark.background.color)
  .nyxTheme()
}
