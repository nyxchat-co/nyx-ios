import NyxDesignSystem
import NyxDomain
import NyxL10n
import PhotosUI
import SwiftUI

/// The avatar and the display name, with the name editable in place.
///
/// Stateless: the draft, the editing flag and the error arrive as inputs and every change leaves
/// through a callback, so the view model can keep the draft in `SettingsSavedState` and a preview
/// can draw every combination. The only state of its own is the text field's focus, which moves
/// into the field as the editor opens, so the keyboard and the caret arrive together.
///
/// Android marks the card a polite live region, so TalkBack reads a rename's result without
/// cutting in. VoiceOver has no live regions; the card announces an error at low priority as it
/// appears, which VoiceOver queues until it is done speaking, and the screen announces the new
/// name when a rename lands (`SettingsEvent.displayNameSaved`).
struct ProfileCard: View {
  let displayName: String
  let avatarUrl: String?
  let picture: AttachmentImageRef?
  let isSavingPicture: Bool
  let isEditing: Bool
  let draft: String
  let isSaving: Bool
  let avatarContentDescription: String
  let displayNameLabel: String
  let placeholder: String
  let editActionLabel: String
  let saveActionLabel: String
  let cancelActionLabel: String
  let onEditClick: () -> Void
  let onDraftChange: (String) -> Void
  let onSave: () -> Void
  let onCancel: () -> Void
  let onPictureChosen: (Data) -> Void
  let onPictureRemoved: () -> Void
  var errorMessage: String?
  /// Told where the editor's field and its two buttons stand, in window coordinates: what the
  /// tests read the layout by.
  var onFrame: ((Part, CGRect) -> Void)?

  /// The parts of the editor whose frames `onFrame` reports.
  enum Part: Hashable {
    /// The text field the name is typed into.
    case field
    /// The cancel button, "X".
    case cancel
    /// The save button, the check mark.
    case save
  }

  /// Between the cancel and the save button: none, so the two sit together at the trailing edge
  /// and the name field takes all the width they leave.
  static let editControlsSpacing: CGFloat = 0

  @Environment(\.nyxTheme) private var theme
  @FocusState private var isFieldFocused: Bool
  @State private var isChoosingPicture = false
  @State private var isPickingPhoto = false
  @State private var photo: PhotosPickerItem?

  var body: some View {
    HStack(spacing: NyxDimensions.spacingMedium) {
      Button {
        isChoosingPicture = true
      } label: {
        AvatarImage(
          // Seeded on the name, so the initials and the colour follow a rename.
          seed: displayName,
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

      VStack(alignment: .leading, spacing: NyxDimensions.textGapTight) {
        Text(displayNameLabel)
          .settingsTextStyle(NyxTypography.bodySmall)
          .foregroundStyle(
            theme.colorScheme.onSurface.copy(alpha: SettingsDefaults.supportingAlpha))

        if isEditing {
          nameField
        } else {
          Text(displayName)
            .settingsTextStyle(NyxTypography.titleLarge)
            .foregroundStyle(theme.colorScheme.onSurface)
            .lineLimit(2)
            .truncationMode(.tail)
        }

        if let errorMessage {
          Text(errorMessage)
            .settingsTextStyle(NyxTypography.bodySmall)
            .foregroundStyle(theme.colorScheme.error)
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)

      trailingControls
    }
    .padding(.horizontal, NyxDimensions.settingsRowHorizontalPadding)
    .padding(.vertical, NyxDimensions.settingsRowVerticalPadding)
    .frame(maxWidth: .infinity, alignment: .leading)
    // Android's `LaunchedEffect(isEditing)`, which also runs as the card first shows, so a rename
    // restored with the editor open gets the focus too.
    .onChange(of: isEditing, initial: true) { _, isEditing in
      if isEditing { isFieldFocused = true }
    }
    .onChange(of: errorMessage) { _, errorMessage in
      if let errorMessage { PoliteAnnouncement.post(errorMessage) }
    }
  }

  private var nameField: some View {
    GlassTextField(
      placeholder: placeholder,
      text: Binding(get: { draft }, set: { onDraftChange($0) }),
      label: displayNameLabel,
      onSubmit: onSave,
      focus: $isFieldFocused
    )
    .disabled(isSaving)
    .reportsFrame(.field, to: onFrame)
  }

  @ViewBuilder private var trailingControls: some View {
    if isSaving {
      // CircularProgressIndicator(Modifier.size(24.dp)): the system spinner, in the row's
      // secondary colour.
      ProgressView()
        .progressViewStyle(.circular)
        .tint(theme.colorScheme.onSurface.copy(alpha: SettingsDefaults.secondaryAlpha).color)
        .frame(width: NyxDimensions.iconSizeMedium, height: NyxDimensions.iconSizeMedium)
    } else if isEditing {
      // One group, so the card's own spacing does not open a gap between the two
      HStack(spacing: Self.editControlsSpacing) {
        NyxIconButton(action: onCancel) {
          NyxIconView(icon: .x, label: cancelActionLabel)
            .foregroundStyle(
              theme.colorScheme.onSurface.copy(alpha: SettingsDefaults.secondaryAlpha))
        }
        .reportsFrame(.cancel, to: onFrame)
        NyxIconButton(action: onSave) {
          NyxIconView(icon: .check, label: saveActionLabel)
            .foregroundStyle(theme.colorScheme.onSurface)
        }
        .reportsFrame(.save, to: onFrame)
      }
    } else {
      NyxIconButton(action: onEditClick) {
        NyxIconView(icon: .pencil, label: editActionLabel)
          .foregroundStyle(
            theme.colorScheme.onSurface.copy(alpha: SettingsDefaults.secondaryAlpha))
      }
    }
  }
}

#Preview("ProfileCard") {
  let card = { (isEditing: Bool, draft: String, isSaving: Bool, error: String?) in
    ProfileCard(
      displayName: "Mark Anderson", avatarUrl: nil, picture: nil, isSavingPicture: false,
      isEditing: isEditing, draft: draft, isSaving: isSaving,
      avatarContentDescription: L10n.string(.settingsProfileAvatarDescription),
      displayNameLabel: L10n.string(.settingsProfileDisplayNameLabel),
      placeholder: L10n.string(.settingsProfileDisplayNamePlaceholder),
      editActionLabel: L10n.string(.settingsProfileEdit),
      saveActionLabel: L10n.string(.settingsProfileSave),
      cancelActionLabel: L10n.string(.settingsProfileCancel),
      onEditClick: {}, onDraftChange: { _ in }, onSave: {}, onCancel: {}, onPictureChosen: { _ in },
      onPictureRemoved: {}, errorMessage: error)
  }
  VStack(spacing: NyxDimensions.spacingMedium) {
    card(false, "Mark Anderson", false, nil)
    card(true, "", false, L10n.string(.settingsProfileErrorEmpty))
    card(true, "Renamed", true, nil)
  }
  .padding()
  .background(NyxPalette.dark.background.color)
  .nyxTheme()
}

extension View {
  /// Reports this view's frame in window coordinates as `part`, when `onFrame` is set.
  fileprivate func reportsFrame(
    _ part: ProfileCard.Part, to onFrame: ((ProfileCard.Part, CGRect) -> Void)?
  ) -> some View {
    onGeometryChange(
      for: CGRect.self, of: { $0.frame(in: .global) },
      action: { frame in onFrame?(part, frame) })
  }
}
