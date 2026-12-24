import NyxDesignSystem
import NyxDomain
import NyxFoundation
import NyxL10n
import PhotosUI
import SwiftUI

/// Onboarding step 3: the display name.
///
/// The screen keeps the name while it is typed, at most `AppConstants.Validation.maxDisplayNameLength` characters, and hands it to the view
/// model on "Next", which stays off until the name holds more than spaces. "Next" ends onboarding:
/// once the profile is stored and the session has started the screen calls `onSetupComplete`, the
/// move to `HOME` with the stack cleared; there is no way back. When onboarding completed but the
/// session did not start (the database could not open), the screen calls `onSessionStartFailed`
/// instead, which takes the user to the login.
public struct AboutYouScreen: View {
  @State private var viewModel: AboutYouViewModel
  @State private var displayName = ""
  private let onSetupComplete: () -> Void
  private let onSessionStartFailed: () -> Void

  public init(
    viewModel: AboutYouViewModel, onSetupComplete: @escaping () -> Void,
    onSessionStartFailed: @escaping () -> Void
  ) {
    _viewModel = State(initialValue: viewModel)
    self.onSetupComplete = onSetupComplete
    self.onSessionStartFailed = onSessionStartFailed
  }

  public var body: some View {
    AboutYouContent(
      displayName: $displayName,
      showNoScreenLockWarning: viewModel.state.showNoScreenLockWarning,
      picture: viewModel.state.picture,
      isEncodingPicture: viewModel.state.isEncodingPicture,
      showPictureNotice: viewModel.state.showPictureNotice,
      pictureFailed: viewModel.state.pictureFailed,
      pictureActions: PictureActions(
        onChosen: viewModel.onPictureChosen,
        onNoticeAccepted: viewModel.onPictureNoticeAccepted,
        onNoticeDismissed: viewModel.onPictureNoticeDismissed,
        onFailedDismissed: viewModel.onPictureFailedDismissed)
    ) {
      viewModel.updateDisplayName(displayName)
      viewModel.saveUserInfo()
    }
    .onboardingStepChrome()
    .onChange(of: viewModel.state.setupComplete, initial: true) { _, setupComplete in
      if setupComplete { onSetupComplete() }
    }
    .onChange(of: viewModel.state.sessionStartFailed) { _, failed in
      if failed { onSessionStartFailed() }
    }
  }
}

/// What the picture part of the screen reports.
struct PictureActions {
  var onChosen: (Data) -> Void = { _ in }
  var onNoticeAccepted: () -> Void = {}
  var onNoticeDismissed: () -> Void = {}
  var onFailedDismissed: () -> Void = {}
}

/// `AboutYouScreen` drawn around a name, so a preview can show any.
struct AboutYouContent: View {
  @Environment(\.nyxTheme) private var theme
  /// The most UTF-16 code units the name takes, Kotlin's `String.length`.
  static let maxLength = AppConstants.Validation.maxDisplayNameLength
  /// The name field, which is scrolled clear of Next when the keyboard comes up.
  static let nameFieldID = "displayName"
  /// The padding at the sides, 40 points.
  static let horizontalPadding: CGFloat = .ui(40)
  @Binding var displayName: String
  /// Whether the phone has no passcode: a warning above Next, never a gate.
  var showNoScreenLockWarning = false
  /// The picture the person chose, or nil: a silhouette shows until then.
  var picture: Data?
  var isEncodingPicture = false
  var showPictureNotice = false
  var pictureFailed = false
  var pictureActions = PictureActions()
  let onNextClicked: () -> Void

  /// Whether `name` is a name "Next" takes: more than whitespace.
  static func canContinue(with name: String) -> Bool {
    !KotlinText.trim(name).isEmpty
  }

  var body: some View {
    ZStack {
      ScrollingScreenColumn(alignment: .center, liftedID: Self.nameFieldID) {
        screen
      }
      .background(theme.colors.background.color.ignoresSafeArea())
      .floatingBottomAction {
        GlassButton(
          L10n.string(.aboutYouNext),
          size: .large,
          fillsWidth: true,
          enabled: Self.canContinue(with: displayName),
          icon: nil,
          action: onNextClicked
        )
      }
      .modalBlur(showPictureNotice || pictureFailed)

      InfoModal(
        isVisible: pictureFailed,
        title: L10n.string(.settingsProfileChangePicture),
        message: L10n.string(.settingsProfilePictureFailed),
        primaryButtonText: L10n.string(.biometricSettingsModalOk),
        onPrimaryClick: pictureActions.onFailedDismissed,
        onDismiss: pictureActions.onFailedDismissed
      )

      InfoModal(
        isVisible: showPictureNotice,
        title: L10n.string(.settingsProfilePictureNoticeTitle),
        message: L10n.string(.settingsProfilePictureNoticeBody),
        primaryButtonText: L10n.string(.settingsProfileSave),
        secondaryButtonText: L10n.string(.settingsProfileCancel),
        onPrimaryClick: pictureActions.onNoticeAccepted,
        onSecondaryClick: pictureActions.onNoticeDismissed,
        onDismiss: pictureActions.onNoticeDismissed,
        icon: .user, iconUsesContentColor: true
      )
    }
  }

  private var screen: some View {
    VStack(spacing: 0) {
      OnboardingHeader(
        title: L10n.string(.aboutYouTitle),
        subtitle: L10n.string(.aboutYouSubtitle)
      )

      VStack(spacing: 0) {
        pictureChooser

        nameField

        // A warning, not a gate: Next stays as it is.
        if showNoScreenLockWarning {
          NoScreenLockCard()
            .padding(.top, NyxDimensions.sectionGap)
        }

        Spacer(minLength: 0)
      }
      .padding(.horizontal, Self.horizontalPadding)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
  }

  private var pictureChooser: some View {
    PictureChooser(
      name: displayName, picture: picture, isEncoding: isEncodingPicture,
      onChosen: pictureActions.onChosen)
  }

  private var nameField: some View {
    GlassTextField(
      placeholder: L10n.string(.displayNamePlaceholder),
      text: $displayName
    )
    .id(Self.nameFieldID)
    .onChange(of: displayName) { oldValue, newValue in
      // A change past the limit is refused, as Android drops it in `onValueChange`.
      if KotlinText.length(newValue) > Self.maxLength {
        displayName = oldValue
      }
    }
  }
}

/// The optional profile picture: a silhouette until one is chosen, then the photo. The tile is
/// the button that opens the picker, for choosing and for changing.
private struct PictureChooser: View {
  let name: String
  let picture: Data?
  let isEncoding: Bool
  let onChosen: (Data) -> Void
  @State private var isPickingPhoto = false
  @State private var photo: PhotosPickerItem?

  var body: some View {
    let label = L10n.string(picture == nil ? .aboutYouAddPicture : .settingsProfileChangePicture)
    Button {
      isPickingPhoto = true
    } label: {
      if picture == nil {
        SilhouetteAvatar(
          size: NyxDimensions.avatarSizeLarge,
          cornerRadius: NyxDimensions.avatarCornerRadiusListItem)
      } else {
        AvatarImage(
          name: name,
          seed: AvatarGradient.ownSeed,
          pictureData: picture,
          size: NyxDimensions.avatarSizeLarge,
          cornerRadius: NyxDimensions.avatarCornerRadiusListItem)
      }
    }
    .buttonStyle(NyxPressStyle())
    .disabled(isEncoding)
    .accessibilityLabel(label)
    .padding(.bottom, .ui(24))
    .photosPicker(isPresented: $isPickingPhoto, selection: $photo, matching: .images)
    .onChange(of: photo) { _, item in
      guard let item else { return }
      photo = nil
      Task {
        if let bytes = try? await item.loadTransferable(type: Data.self) {
          onChosen(bytes)
        }
      }
    }
  }
}

#Preview("AboutYouScreen") {
  AboutYouContent(displayName: .constant(""), onNextClicked: {})
    .nyxTheme()
}

#Preview("AboutYouScreen, named") {
  AboutYouContent(displayName: .constant("Jane"), onNextClicked: {})
    .nyxTheme()
}
