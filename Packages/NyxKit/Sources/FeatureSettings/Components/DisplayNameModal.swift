import NyxDesignSystem
import NyxDomain
import NyxFoundation
import NyxL10n
import PhotosUI
import SwiftUI

/// The sheet for your profile: the picture with what can be done to it, the name, Save and Cancel.
/// Save writes both. Cancel, a tap on the dimmed screen and VoiceOver's escape gesture call
/// `onCancel`. The keyboard's Done saves when Save would take a tap.
struct DisplayNameModal: View {
  let currentName: String
  let draft: String
  let isSaving: Bool
  let errorMessage: String?
  let onDraftChange: (String) -> Void
  let onSave: () -> Void
  let onCancel: () -> Void
  let avatarUrl: String?
  let picture: AttachmentImageRef?
  let pictureDraft: PictureDraft?
  let isMakingPicture: Bool
  let onPictureChosen: (Data) -> Void
  let onPictureRemoved: () -> Void

  @FocusState private var isFieldFocused: Bool

  /// Whether the profile may be saved: a name within the limit, and either it or the picture
  /// differs from now.
  static func canSave(currentName: String, draft: String, pictureChanged: Bool) -> Bool {
    let name = KotlinText.trim(draft)
    return !name.isEmpty && KotlinText.length(name) <= AppConstants.Validation.maxDisplayNameLength
      && (pictureChanged || name != currentName)
  }

  private var canSave: Bool {
    !isSaving && !isMakingPicture
      && Self.canSave(
        currentName: currentName, draft: draft, pictureChanged: pictureDraft != nil)
  }

  private var message: String? {
    if let errorMessage { return errorMessage }
    let tooLong =
      KotlinText.length(KotlinText.trim(draft)) > AppConstants.Validation.maxDisplayNameLength
    return tooLong ? L10n.string(.settingsProfileErrorTooLong) : nil
  }

  var body: some View {
    BottomSheetModal(
      title: L10n.string(.settingsProfileSection), onDismiss: onCancel, liftedID: Self.fieldID
    ) {
      ProfilePictureEditor(
        name: currentName, avatarUrl: avatarUrl, picture: picture, draft: pictureDraft,
        isMakingPicture: isMakingPicture, onChosen: onPictureChosen, onRemoved: onPictureRemoved
      )
      .disabled(isSaving || isMakingPicture)
      .padding(.top, .ui(20))
      GlassTextField(
        placeholder: L10n.string(.settingsProfileDisplayNamePlaceholder),
        text: Binding(get: { draft }, set: { onDraftChange($0) }),
        error: message,
        onSubmit: { if canSave { onSave() } },
        focus: $isFieldFocused
      )
      .id(Self.fieldID)
      .disabled(isSaving)
      .padding(.horizontal, .ui(24))
      .padding(.vertical, .ui(20))
    } bottom: {
      ModalButtons(
        primary: L10n.string(.settingsProfileSave), enabled: canSave, onPrimary: onSave,
        cancel: L10n.string(.settingsProfileCancel), onCancel: onCancel
      )
      .padding(.horizontal, .ui(24))
      .padding(.top, NyxDimensions.sectionGap)
      .padding(.bottom, .ui(40))
    }
    .onChange(of: errorMessage) { _, errorMessage in
      if let errorMessage { PoliteAnnouncement.post(errorMessage) }
    }
  }

  /// The field, which is scrolled clear of the buttons once the keyboard is up.
  static let fieldID = "displayName"
}

/// The picture as Save would leave it, over the buttons that change it and take it away.
private struct ProfilePictureEditor: View {
  let name: String
  let avatarUrl: String?
  let picture: AttachmentImageRef?
  let draft: PictureDraft?
  let isMakingPicture: Bool
  let onChosen: (Data) -> Void
  let onRemoved: () -> Void

  @State private var isPicking = false
  @State private var photo: PhotosPickerItem?

  private var chosen: Data? {
    if case .chosen(let data) = draft { data } else { nil }
  }

  private var hasPicture: Bool { draft == nil ? picture != nil : chosen != nil }

  var body: some View {
    VStack(spacing: NyxDimensions.spacingMedium) {
      Button {
        isPicking = true
      } label: {
        AvatarImage(
          name: name,
          seed: AvatarGradient.ownSeed,
          imageURL: draft == nil ? avatarUrl.flatMap(URL.init(string:)) : nil,
          picture: draft == nil ? picture : nil,
          pictureData: chosen,
          size: NyxDimensions.avatarSizeLarge,
          contentDescription: L10n.string(.settingsProfileAvatarDescription)
        )
        .opacity(isMakingPicture ? 0.5 : 1)
      }
      .buttonStyle(NyxPressStyle())
      .accessibilityLabel(L10n.string(.settingsProfileChangePicture))

      ViewThatFits(in: .horizontal) {
        HStack(spacing: NyxDimensions.spacingSmall) { buttons }
        VStack(spacing: NyxDimensions.spacingSmall) { buttons }
      }
    }
    .frame(maxWidth: .infinity)
    .padding(.horizontal, .ui(24))
    .photosPicker(isPresented: $isPicking, selection: $photo, matching: .images)
    .onChange(of: photo) { _, item in
      guard let item else { return }
      photo = nil
      Task {
        if let bytes = try? await item.loadTransferable(type: Data.self) { onChosen(bytes) }
      }
    }
  }

  @ViewBuilder private var buttons: some View {
    FlatButton(L10n.string(.settingsProfileChangePicture), size: .small) { isPicking = true }
    if hasPicture {
      FlatButton(L10n.string(.settingsProfileRemovePicture), size: .small, action: onRemoved)
    }
  }
}

#Preview("DisplayNameModal") {
  ZStack {
    NyxPalette.dark.background.color.ignoresSafeArea()
    DisplayNameModal(
      currentName: "Mark Anderson", draft: "Mark Anderson", isSaving: false, errorMessage: nil,
      onDraftChange: { _ in }, onSave: {}, onCancel: {}, avatarUrl: nil, picture: nil,
      pictureDraft: nil, isMakingPicture: false, onPictureChosen: { _ in }, onPictureRemoved: {})
  }
  .nyxTheme()
}
