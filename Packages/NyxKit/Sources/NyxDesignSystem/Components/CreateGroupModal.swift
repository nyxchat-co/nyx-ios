import NyxDomain
import NyxL10n
import PhotosUI
import SwiftUI

/// The sheet that names a new group, which "New group" opens: the group's avatar tile, the field
/// for its name, "Create a group" and what a group is, the error of the last try when there is one,
/// and Cancel and Create, which split the row between them. With the keyboard up the sheet is
/// short: the part above the buttons scrolls and the buttons keep their height.
///
/// The avatar is the glass-ringed rounded square of every other avatar, showing the mask until a
/// photo is chosen, as About You does. A tap on it opens the photo picker, as the profile picture
/// does, and `onPictureChosen` takes the photo's bytes; the host makes them the picture shown in
/// `picture`.
///
/// The field takes the focus as the sheet opens, and the keyboard's Done closes the keyboard and
/// creates the group when Create would take a tap. Create is disabled while the group is being
/// created and while the name is blank. Cancel, a tap on the dimmed screen and VoiceOver's escape
/// gesture call `onCancel`. The app-wide modal host keeps the name, the picture, the progress and
/// the error, as Android's `GlobalModalManager` does.
public struct CreateGroupModal: View {
  /// The initials source when the name is blank, Android's literal.
  static let defaultSeed = "GR"
  /// White at 0.75: the placeholder and the subtitle.
  static let secondaryAlpha: Float = 0.75

  let groupName: String
  let profileInitials: String
  let picture: Data?
  let isLoading: Bool
  let error: L10nKey?
  let onGroupNameChange: (String) -> Void
  let onPictureChosen: (Data) -> Void
  let onCancel: () -> Void
  let onCreate: () -> Void

  @FocusState private var isFieldFocused: Bool
  @State private var isPickingPhoto = false
  /// The group has no id yet, so its colour comes from one this view makes for itself.
  @State private var avatarSeed = UUID().uuidString
  @State private var photo: PhotosPickerItem?
  @Environment(\.nyxTheme) private var theme

  /// `error` is the key of the last try's error (Android's `@StringRes error`), or nil.
  public init(
    groupName: String,
    profileInitials: String,
    picture: Data?,
    isLoading: Bool,
    error: L10nKey?,
    onGroupNameChange: @escaping (String) -> Void,
    onPictureChosen: @escaping (Data) -> Void,
    onCancel: @escaping () -> Void,
    onCreate: @escaping () -> Void
  ) {
    self.groupName = groupName
    self.profileInitials = profileInitials
    self.picture = picture
    self.isLoading = isLoading
    self.error = error
    self.onGroupNameChange = onGroupNameChange
    self.onPictureChosen = onPictureChosen
    self.onCancel = onCancel
    self.onCreate = onCreate
  }

  public var body: some View {
    BottomSheetModal(title: "", onDismiss: onCancel, liftedID: Self.fieldID) {
      VStack(spacing: 0) {
        VStack(spacing: .ui(24)) {
          avatar

          field
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, .ui(24))
        .padding(.vertical, .ui(20))

        VStack(spacing: 0) {
          Text(L10n.string(.createGroupTitle))
            .nyxTextStyle(ComponentTextStyles.createGroupTitle)
            .foregroundStyle(theme.colors.content)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)

          Text(L10n.string(.createGroupSubtitle))
            .nyxTextStyle(ComponentTextStyles.createGroupSubtitle)
            .foregroundStyle(theme.colors.contentSecondary)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .padding(.top, NyxDimensions.textGapTight)
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, .ui(24))
        .padding(.top, .ui(20))
      }
    } bottom: {
      ModalButtons(
        primary: L10n.string(.createGroupCreate),
        enabled: Self.canCreate(groupName: groupName, isLoading: isLoading),
        onPrimary: onCreate, cancel: L10n.string(.createGroupCancel), onCancel: onCancel
      )
      .padding(.horizontal, .ui(24))
      .padding(.top, NyxDimensions.sectionGap)
      .padding(.bottom, .ui(40))
    }
    // Android's FocusRequester, asked once as the sheet opens.
    .onAppear { isFieldFocused = true }
  }

  /// The avatar tile, which opens the photo picker.
  private var avatar: some View {
    let label = L10n.string(picture == nil ? .aboutYouAddPicture : .settingsProfileChangePicture)
    return Button {
      isPickingPhoto = true
    } label: {
      if picture == nil {
        SilhouetteAvatar(
          size: NyxDimensions.avatarSizeLarge,
          cornerRadius: NyxDimensions.avatarCornerRadiusListItem)
      } else {
        AvatarImage(
          name: KotlinText.isBlank(groupName) ? Self.defaultSeed : groupName,
          seed: avatarSeed,
          pictureData: picture,
          size: NyxDimensions.avatarSizeLarge,
          cornerRadius: NyxDimensions.avatarCornerRadiusListItem)
      }
    }
    .buttonStyle(NyxPressStyle())
    .accessibilityLabel(label)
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
  }

  /// The field, which is scrolled clear of the buttons once the keyboard is up.
  static let fieldID = "groupName"

  /// The name's field, single line, behind its placeholder while it is empty.
  private var field: some View {
    GlassTextField(
      placeholder: L10n.string(.createGroupNamePlaceholder),
      text: Binding(get: { groupName }, set: { onGroupNameChange($0) }),
      error: error.map { L10n.string($0) },
      onSubmit: {
        if Self.submitCreates(groupName: groupName, isLoading: isLoading) {
          onCreate()
        }
      },
      focus: $isFieldFocused
    )
    .id(Self.fieldID)
  }

  /// Whether Create takes a tap: not while the group is being created, nor with a blank name.
  static func canCreate(groupName: String, isLoading: Bool) -> Bool {
    !isLoading && !KotlinText.isBlank(groupName)
  }

  /// Whether the keyboard's Done creates the group: when Create would take a tap, so not while the
  /// group is being created. A tap on Create leaves the keyboard up, and Android's `onDone`, which
  /// checks the name alone, starts a second create there (see parity.md, Platform differences,
  /// Create group).
  static func submitCreates(groupName: String, isLoading: Bool) -> Bool {
    canCreate(groupName: groupName, isLoading: isLoading)
  }
}

#Preview("CreateGroupModal") {
  ZStack {
    NyxPalette.dark.background.color.ignoresSafeArea()
    CreateGroupModal(
      groupName: "", profileInitials: "", picture: nil, isLoading: false, error: nil,
      onGroupNameChange: { _ in }, onPictureChosen: { _ in }, onCancel: {}, onCreate: {})
  }
  .nyxTheme()
}

#Preview("CreateGroupModal, error") {
  ZStack {
    NyxPalette.dark.background.color.ignoresSafeArea()
    CreateGroupModal(
      groupName: "Book club", profileInitials: "BC", picture: nil, isLoading: false,
      error: .createGroupErrorFailed, onGroupNameChange: { _ in }, onPictureChosen: { _ in },
      onCancel: {}, onCreate: {})
  }
  .nyxTheme()
}
