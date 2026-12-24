import NyxDesignSystem
import NyxDomain
import NyxL10n
import PhotosUI
import SwiftUI

/// The avatar and the display name; a tap on the name asks to rename, which the screen answers
/// with a modal, and a tap on the avatar opens the picture choices.
struct ProfileCard: View {
  let displayName: String
  let avatarUrl: String?
  let picture: AttachmentImageRef?
  let isSavingPicture: Bool
  let avatarContentDescription: String
  let displayNameLabel: String
  let editActionLabel: String
  let onEditClick: () -> Void
  let onPictureChosen: (Data) -> Void
  let onPictureRemoved: () -> Void

  @Environment(\.nyxTheme) private var theme
  @State private var isChoosingPicture = false
  @State private var isPickingPhoto = false
  @State private var photo: PhotosPickerItem?

  var body: some View {
    HStack(spacing: NyxDimensions.spacingMedium) {
      Button {
        isChoosingPicture = true
      } label: {
        AvatarImage(
          // The same seed on every linked device; the initials follow a rename, the colour does not.
          name: displayName,
          seed: AvatarGradient.ownSeed,
          imageURL: avatarUrl.flatMap(URL.init(string:)),
          picture: picture,
          size: NyxDimensions.settingsProfileAvatarSize,
          contentDescription: avatarContentDescription
        )
        .opacity(isSavingPicture ? 0.5 : 1)
      }
      .buttonStyle(NyxPressStyle())
      .disabled(isSavingPicture)
      .confirmationDialog(
        L10n.string(.settingsProfileChangePicture), isPresented: $isChoosingPicture,
        titleVisibility: .hidden
      ) {
        Button(L10n.string(.settingsProfileChangePicture)) { isPickingPhoto = true }
        if picture != nil {
          Button(L10n.string(.settingsProfileRemovePicture), role: .destructive) {
            onPictureRemoved()
          }
        }
      }
      .photosPicker(isPresented: $isPickingPhoto, selection: $photo, matching: .images)
      .onChange(of: photo) { _, item in
        guard let item else { return }
        photo = nil
        Task {
          if let bytes = try? await item.loadTransferable(type: Data.self) {
            onPictureChosen(bytes)
          }
        }
      }

      Button(action: onEditClick) {
        HStack(spacing: NyxDimensions.spacingMedium) {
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

          NyxIconView(icon: .pencil, label: nil)
            .foregroundStyle(
              theme.colorScheme.onSurface.copy(alpha: SettingsDefaults.secondaryAlpha))
        }
        .contentShape(Rectangle())
      }
      .buttonStyle(NyxPressStyle())
      .accessibilityLabel(editActionLabel)
      .accessibilityValue(displayName)
    }
    .padding(.horizontal, NyxDimensions.settingsRowHorizontalPadding)
    .padding(.vertical, NyxDimensions.settingsRowVerticalPadding)
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}

#Preview("ProfileCard") {
  ProfileCard(
    displayName: "Mark Anderson", avatarUrl: nil, picture: nil, isSavingPicture: false,
    avatarContentDescription: L10n.string(.settingsProfileAvatarDescription),
    displayNameLabel: L10n.string(.settingsProfileDisplayNameLabel),
    editActionLabel: L10n.string(.settingsProfileEdit), onEditClick: {},
    onPictureChosen: { _ in }, onPictureRemoved: {}
  )
  .padding()
  .background(NyxPalette.dark.background.color)
  .nyxTheme()
}
