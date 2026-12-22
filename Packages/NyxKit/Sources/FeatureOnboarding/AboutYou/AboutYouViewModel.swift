import Foundation
import NyxDomain
import NyxFoundation
import NyxL10n
import Observation

/// What the "About you" screen shows.
public struct AboutYouUiState: Sendable, Hashable {
  public var displayName: String
  public var avatar: String
  public var isLoading: Bool
  /// True once the profile is stored, onboarding is complete and the session has started: the
  /// screen opens the app.
  public var setupComplete: Bool
  /// True when onboarding is complete but the session did not start: what onboarding collected is
  /// in the permanent store and its temporary copy is gone, so the screen cannot finish again.
  /// The PIN logs in, which starts the session; the screen takes the user to the login.
  public var sessionStartFailed: Bool
  /// True when the phone has no passcode: the screen warns, and Next stays as it is.
  public var showNoScreenLockWarning: Bool
  /// The text of what went wrong; the banner shows it, this keeps it for the screen.
  public var errorKey: L10nKey?
  /// The picture the person chose, made and held until setup completes; nil while there is none.
  public var picture: Data?
  /// True while the notice about what a shared picture tells waits for the answer.
  public var showPictureNotice: Bool
  /// True when the chosen photo could not be made into a picture.
  public var pictureFailed: Bool
  /// True while a chosen photo is being made into a picture: the screen keeps its picture buttons off.
  public var isEncodingPicture = false

  public init(
    displayName: String = "",
    avatar: String = "",
    isLoading: Bool = false,
    setupComplete: Bool = false,
    sessionStartFailed: Bool = false,
    showNoScreenLockWarning: Bool = false,
    errorKey: L10nKey? = nil,
    picture: Data? = nil,
    showPictureNotice: Bool = false,
    pictureFailed: Bool = false
  ) {
    self.displayName = displayName
    self.avatar = avatar
    self.isLoading = isLoading
    self.setupComplete = setupComplete
    self.sessionStartFailed = sessionStartFailed
    self.showNoScreenLockWarning = showNoScreenLockWarning
    self.errorKey = errorKey
    self.picture = picture
    self.showPictureNotice = showPictureNotice
    self.pictureFailed = pictureFailed
  }
}

/// The "About you" screen's logic: nyx-android's `ui/aboutyou/AboutYouViewModel.kt`. It keeps the
/// display name and avatar, stores them in the onboarding store through `SaveUserProfileUseCase`,
/// then moves what onboarding collected to the permanent store (`CompleteOnboardingUseCase`) and
/// starts the session: the last onboarding step.
@MainActor
@Observable
public final class AboutYouViewModel: BaseViewModel {
  public private(set) var state = AboutYouUiState()
  /// The progress of storing the profile.
  public private(set) var saveState: OperationState<Void> = .idle
  /// The progress of completing onboarding.
  public private(set) var completionState: OperationState<Void> = .idle

  private let saveUserProfileUseCase:
    any UseCase<SaveUserProfileUseCase.Params, SaveUserProfileUseCase.Result>
  private let completeOnboardingUseCase: any NoParamsUseCase<CompleteOnboardingUseCase.Result>
  private let authStateManager: any SetupCompletionHandling
  private let makeAvatar: AvatarMaking
  /// Sets our picture through `SetProfilePictureUseCase`. A closure that resolves the session when
  /// it is called, because the session's database is not open before setup completes.
  private let setProfilePicture: (@Sendable (Data) async throws -> Bool)?
  private let pictureNotice: (any PictureNoticeRepository)?
  /// The picture that waits for the person's answer to the notice.
  @ObservationIgnored private var pendingPicture: Data?
  /// The encode of the photo just chosen; "Next" waits for it before it saves the picture.
  @ObservationIgnored private var encoding: Task<Void, Never>?
  /// The notice is read once per setup: the store that remembers it for Settings is not open before the PIN session.
  @ObservationIgnored private var noticeAccepted = false

  public init(
    saveUserProfileUseCase:
      any UseCase<SaveUserProfileUseCase.Params, SaveUserProfileUseCase.Result>,
    completeOnboardingUseCase: any NoParamsUseCase<CompleteOnboardingUseCase.Result>,
    authStateManager: any SetupCompletionHandling,
    hasSecureLockScreenUseCase: any NoParamsSyncUseCase<Bool>,
    makeAvatar: @escaping AvatarMaking = { _ in nil },
    setProfilePicture: (@Sendable (Data) async throws -> Bool)? = nil,
    pictureNotice: (any PictureNoticeRepository)? = nil,
    globalErrorHandler: (any ErrorHandler)? = nil
  ) {
    self.saveUserProfileUseCase = saveUserProfileUseCase
    self.completeOnboardingUseCase = completeOnboardingUseCase
    self.authStateManager = authStateManager
    self.makeAvatar = makeAvatar
    self.setProfilePicture = setProfilePicture
    self.pictureNotice = pictureNotice
    super.init(logCategory: .onboarding, globalErrorHandler: globalErrorHandler)
    // A state that cannot be read is no warning
    state.showNoScreenLockWarning = !((try? hasSecureLockScreenUseCase()) ?? true)
  }

  /// Takes `name` as the display name and clears the error.
  public func updateDisplayName(_ name: String) {
    state.displayName = name
    state.errorKey = nil
  }

  public func updateAvatar(_ avatar: String) {
    state.avatar = avatar
  }

  /// The person picked a photo: it is made into a picture, and the first one waits for the notice.
  /// The picture is held until setup completes.
  public func onPictureChosen(_ photo: Data) {
    guard !state.isEncodingPicture else { return }
    state.isEncodingPicture = true
    encoding = launchWithErrorHandling { [self] in
      let jpeg = await makeAvatar(photo)
      state.isEncodingPicture = false
      guard let jpeg else {
        state.pictureFailed = true
        return
      }
      if noticeAccepted {
        state.picture = jpeg
      } else {
        pendingPicture = jpeg
        state.showPictureNotice = true
      }
    }
  }

  /// The notice was accepted: the picture is held, and the notice is not shown again.
  public func onPictureNoticeAccepted() {
    noticeAccepted = true
    state.showPictureNotice = false
    if let jpeg = pendingPicture { state.picture = jpeg }
    pendingPicture = nil
  }

  public func onPictureNoticeDismissed() {
    pendingPicture = nil
    state.showPictureNotice = false
  }

  public func onPictureFailedDismissed() { state.pictureFailed = false }

  /// "Next": stores the profile and completes onboarding. A blank display name is refused here, before the use case.
  ///
  /// A second tap while the first run is in flight does nothing: it would find the PIN and the name
  /// already cleared and report a failure for a setup that succeeded.
  public func saveUserInfo() {
    guard !state.isLoading else { return }
    let currentState = state

    // Checked here first.
    if KotlinText.isBlank(currentState.displayName) {
      fail(.errorDisplayNameRequired)
      return
    }
    state.isLoading = true

    launchWithErrorHandling(showGlobalBanner: true) { [self] in
      // A failure that throws must not leave the screen loading; after a success it stays so until
      // the next screen is up, as a second run would find nothing left to save
      defer { if !state.setupComplete { state.isLoading = false } }
      state = currentState
      state.isLoading = true
      state.errorKey = nil
      saveState = .loading

      let params = SaveUserProfileUseCase.Params(
        displayName: currentState.displayName,
        avatar: currentState.avatar.isEmpty ? nil : currentState.avatar
      )

      switch try await saveUserProfileUseCase(params) {
      case .success:
        saveState = .success(())
      case .error(let message):
        state.isLoading = false
        fail(.aboutYouSaveFailed)
        saveState = .error(message: message)
        return
      }

      completionState = .loading
      switch try await completeOnboardingUseCase() {
      case .success:
        // Tell the session that setup is complete, which opens Navia. This runs before
        // `setupComplete`, which opens the app: the session and the key gate are open before the
        // app's screens read the database, as at login.
        do {
          try await authStateManager.onSetupCompleted()
        } catch {
          // The session did not start, and the keys are gone with the failed open. Finishing
          // again would find no onboarding data (the use case cleared it) and no keys, so the
          // screen goes to the login, where the PIN starts the session; the failure is shown.
          state.isLoading = false
          state.sessionStartFailed = true
          completionState = .idle
          throw error
        }

        await savePicture()
        state.setupComplete = true
        completionState = .success(())
      case .error(let message):
        state.isLoading = false
        fail(.onboardingCompleteFailed)
        completionState = .error(message: message)
      }
    }
  }

  /// The account row and the key gate exist now, so the held picture goes through the Settings use case. A
  /// failure tells the person and does not hold setup back.
  private func savePicture() async {
    await encoding?.value
    guard let jpeg = state.picture, let setProfilePicture else { return }
    try? pictureNotice?.markSeen()
    if (try? await setProfilePicture(jpeg)) != true {
      showBanner(
        .actionFailed(
          message: "Onboarding picture failed",
          messageKey: L10nKey.settingsProfilePictureFailed.rawValue))
    }
  }

  /// Keeps `key` in the state and tells the person in the banner.
  private func fail(_ key: L10nKey) {
    state.errorKey = key
    showBanner(.actionFailed(message: "Onboarding step failed", messageKey: key.rawValue))
  }
}
