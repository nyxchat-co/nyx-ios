import NyxDesignSystem
import NyxDomain
import NyxL10n
import SwiftUI

/// The avatar and the display name; the pencil alone asks to edit them, which the screen answers
/// with a modal.
struct ProfileCard: View {
  let displayName: String
  let avatarUrl: String?
  let picture: AttachmentImageRef?
  let avatarContentDescription: String
  let displayNameLabel: String
  let editActionLabel: String
  let onEditClick: () -> Void

  @Environment(\.nyxTheme) private var theme

  var body: some View {
    HStack(spacing: NyxDimensions.spacingMedium) {
      AvatarImage(
        // The same seed on every linked device; the initials follow a rename, the colour does not.
        name: displayName,
        seed: AvatarGradient.ownSeed,
        imageURL: avatarUrl.flatMap(URL.init(string:)),
        picture: picture,
        size: NyxDimensions.settingsProfileAvatarSize,
        contentDescription: avatarContentDescription
      )

      VStack(alignment: .leading, spacing: NyxDimensions.textGapTight) {
        Text(displayNameLabel)
          .settingsTextStyle(NyxTypography.bodySmall)
          .foregroundStyle(
            theme.colorScheme.onSurface.copy(alpha: SettingsDefaults.supportingAlpha))
        Text(displayName)
          .settingsTextStyle(NyxTypography.titleLarge)
          .foregroundStyle(theme.colorScheme.onSurface)
          .lineLimit(2)
          .truncationMode(.tail)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .accessibilityElement(children: .combine)

      Button(action: onEditClick) {
        NyxIconView(icon: .pencil, label: nil)
          .foregroundStyle(
            theme.colorScheme.onSurface.copy(alpha: SettingsDefaults.secondaryAlpha)
          )
          .frame(
            width: NyxDimensions.minTouchTarget, height: NyxDimensions.minTouchTarget,
            alignment: .trailing
          )
          .contentShape(Rectangle())
      }
      .buttonStyle(NyxPressStyle())
      .accessibilityLabel(editActionLabel)
    }
    .padding(.horizontal, NyxDimensions.settingsRowHorizontalPadding)
    .padding(.vertical, NyxDimensions.settingsRowVerticalPadding)
  }
}

#Preview("ProfileCard") {
  ProfileCard(
    displayName: "Mark Anderson", avatarUrl: nil, picture: nil,
    avatarContentDescription: L10n.string(.settingsProfileAvatarDescription),
    displayNameLabel: L10n.string(.settingsProfileDisplayNameLabel),
    editActionLabel: L10n.string(.settingsProfileEdit), onEditClick: {}
  )
  .padding()
  .background(NyxPalette.dark.background.color)
  .nyxTheme()
}
