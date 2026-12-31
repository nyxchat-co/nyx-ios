import NyxDesignSystem
import NyxDomain
import NyxFoundation
import NyxL10n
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
  let onPictureLoading: () -> Void
  let onPictureLoadFailed: () -> Void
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

  private var chosenPicture: Data? {
    if case .chosen(let data) = pictureDraft { data } else { nil }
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
      // The picture as Save would leave it
      PictureEditor(
        name: currentName, seed: AvatarGradient.ownSeed,
        imageURL: pictureDraft == nil ? avatarUrl.flatMap(URL.init(string:)) : nil,
        picture: pictureDraft == nil ? picture : nil, pictureData: chosenPicture,
        contentDescription: L10n.string(.settingsProfileAvatarDescription),
        canRemove: pictureDraft == nil ? picture != nil : chosenPicture != nil,
        isMaking: isMakingPicture, onLoading: onPictureLoading, onLoadFailed: onPictureLoadFailed,
        onChosen: onPictureChosen, onRemoved: onPictureRemoved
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

#Preview("DisplayNameModal") {
  ZStack {
    NyxPalette.dark.background.color.ignoresSafeArea()
    DisplayNameModal(
      currentName: "Mark Anderson", draft: "Mark Anderson", isSaving: false, errorMessage: nil,
      onDraftChange: { _ in }, onSave: {}, onCancel: {}, avatarUrl: nil, picture: nil,
      pictureDraft: nil, isMakingPicture: false, onPictureLoading: {}, onPictureLoadFailed: {},
      onPictureChosen: { _ in }, onPictureRemoved: {})
  }
  .nyxTheme()
}
