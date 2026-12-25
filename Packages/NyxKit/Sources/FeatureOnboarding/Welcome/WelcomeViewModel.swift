import NyxDomain
import NyxFoundation
import Observation

/// Where the welcome screen's "Set up" sends the user: the routes of nyx-android's `Destinations`
/// that `WelcomeViewModel` picks, with the Android route names as raw values.
public enum WelcomeDestination: String, Sendable, Hashable, CaseIterable {
  /// Onboarding has not finished on this device: start with the PIN (`PIN_CODE_SET_UP`).
  case pinCodeSetUp = "pin_code_set_up"
  /// Onboarding finished earlier on this device: unlock instead of setting up again (`LOGIN`).
  case login
}

/// What the welcome screen shows.
public struct WelcomeUiState: Sendable, Hashable {
  public var isLoading: Bool
  /// True once "Set up" has a destination, until the screen has navigated
  /// (`WelcomeViewModel.onNavigationHandled()`).
  public var shouldNavigateToSetup: Bool
  public var navigationDestination: WelcomeDestination?
  public var showLanguageModal: Bool
  public var availableLanguages: [Language]
  public var currentLanguage: Language?

  public init(
    isLoading: Bool = false,
    shouldNavigateToSetup: Bool = false,
    navigationDestination: WelcomeDestination? = nil,
    showLanguageModal: Bool = false,
    availableLanguages: [Language] = [],
    currentLanguage: Language? = nil
  ) {
    self.isLoading = isLoading
    self.shouldNavigateToSetup = shouldNavigateToSetup
    self.navigationDestination = navigationDestination
    self.showLanguageModal = showLanguageModal
    self.availableLanguages = availableLanguages
    self.currentLanguage = currentLanguage
  }
}

/// The welcome screen's logic.
///
/// It loads the languages for the language modal, picks where "Set up" leads, and selects the
/// app's language.
///
/// Android loads the languages in the view model's `init`, which runs once per back stack entry.
/// Here they load when the screen first appears (`onAppear()`) and building the view model does
/// nothing: SwiftUI runs a screen's initializer on every evaluation of its parent and keeps only
/// the first `@State` value, so each discarded view model would otherwise run the load, and show
/// its failure as a banner, too.
///
/// Android also keeps the picked language in a `SavedStateHandle`, so the pick survives the
/// activity being recreated for the new locale. On iOS a language change redraws the screen in
/// place and this view model lives on, so the pick is in `state` and nothing else keeps it.
@MainActor
@Observable
public final class WelcomeViewModel: BaseViewModel {
  public private(set) var state = WelcomeUiState()

  private let getStartDestinationUseCase: any NoParamsUseCase<GetStartDestinationUseCase.Result>
  private let getAvailableLanguagesUseCase: any NoParamsUseCase<GetAvailableLanguagesUseCase.Result>
  private let setLanguageUseCase: any UseCase<SetLanguageUseCase.Params, SetLanguageUseCase.Result>
  private let flow: RestoreFlowStore

  /// Whether the screen has appeared, so the languages have started loading.
  @ObservationIgnored private var hasAppeared = false

  public init(
    getStartDestinationUseCase: any NoParamsUseCase<GetStartDestinationUseCase.Result>,
    getAvailableLanguagesUseCase: any NoParamsUseCase<GetAvailableLanguagesUseCase.Result>,
    setLanguageUseCase: any UseCase<SetLanguageUseCase.Params, SetLanguageUseCase.Result>,
    flow: RestoreFlowStore,
    globalErrorHandler: (any ErrorHandler)? = nil
  ) {
    self.getStartDestinationUseCase = getStartDestinationUseCase
    self.getAvailableLanguagesUseCase = getAvailableLanguagesUseCase
    self.setLanguageUseCase = setLanguageUseCase
    self.flow = flow
    super.init(logCategory: .onboarding, globalErrorHandler: globalErrorHandler)
  }

  /// The screen has appeared: loads the languages the first time, as Android's `init` does, and
  /// does nothing on later calls.
  public func onAppear() {
    guard !hasAppeared else { return }
    hasAppeared = true
    loadLanguages()
  }

  /// "Set up": decides where onboarding goes from here. A failed check still goes on to the PIN
  /// setup, with nothing to tell, unless the device has a key vault: then the screen stays, with the
  /// error in a banner, and the next tap checks again.
  ///
  /// `isLoading`, which disables the button, is set before the job is launched: Android sets it
  /// inside the tap (`Dispatchers.Main.immediate`), and a `Task` starts a main-actor turn later,
  /// which would leave a second tap a turn to start a second check.
  ///
  /// A restore chosen earlier and abandoned by backing out of the PIN setup is forgotten, so a
  /// plain setup never lands on a restore screen.
  public func onSetupClicked() {
    flow.clear()
    state.isLoading = true
    launchWithErrorHandling(showGlobalBanner: true) { [self] in
      do {
        let result = try await getStartDestinationUseCase()

        if let error = result.error {
          handleError(KotlinException(error), showGlobalBanner: false)
        }

        // `.login`: onboarding already finished on this device, so unlock instead of setting up
        // again.
        let destination: WelcomeDestination
        switch result.destination {
        case .login: destination = .login
        case .welcome: destination = .pinCodeSetUp
        case .undecided:
          state.isLoading = false
          handleError(AppError.unknownError())
          return
        }

        state.isLoading = false
        state.shouldNavigateToSetup = true
        state.navigationDestination = destination
      } catch let cancellation as CancellationError {
        // A cancelled job is not a failed setup check; launchWithErrorHandling ends it quietly.
        throw cancellation
      } catch {
        state.isLoading = false
        state.shouldNavigateToSetup = true
        state.navigationDestination = .pinCodeSetUp
        handleError(error, showGlobalBanner: false)
      }
    }
  }

  /// Resets the navigation once the screen has navigated.
  public func onNavigationHandled() {
    state.shouldNavigateToSetup = false
    state.navigationDestination = nil
  }

  /// Clears the error the screen has shown.
  public func clearUiError() {
    clearError()
  }

  /// Shows the language modal.
  public func onLanguageButtonClicked() {
    state.showLanguageModal = true
  }

  public func onLanguageModalDismissed() {
    state.showLanguageModal = false
  }

  /// Selects the language `languageCode`: the modal closes and the selection moves at once, then
  /// the app's language is set. A failure shows as a banner. The modal and the selection change
  /// inside the tap, as Android's job does up to its first suspension
  /// (`Dispatchers.Main.immediate`), before the job is launched.
  public func onLanguageSelected(_ languageCode: String) {
    let updatedLanguages = state.availableLanguages.map { language in
      var marked = language
      marked.isSelected = KotlinText.equals(language.code, languageCode)
      return marked
    }
    let newCurrentLanguage = updatedLanguages.first {
      KotlinText.equals($0.code, languageCode)
    }

    state.showLanguageModal = false
    state.availableLanguages = updatedLanguages
    state.currentLanguage = newCurrentLanguage

    launchWithErrorHandling { [self] in
      switch try await setLanguageUseCase(SetLanguageUseCase.Params(languageCode: languageCode)) {
      case .success:
        // Every screen reads its strings through the localizer, so the new language shows at
        // once.
        break
      case .error(let message):
        log.error("Language change failed")
        handleError(KotlinException(message))
      }
    }
  }

  /// Loads the languages, the current one marked as selected.
  private func loadLanguages() {
    launchWithErrorHandling { [self] in
      switch try await getAvailableLanguagesUseCase() {
      case .success(let languages):
        let currentLanguageCode = languages.first(where: \.isSelected)?.code
        let updatedLanguages = languages.map { language in
          var marked = language
          marked.isSelected =
            currentLanguageCode.map { KotlinText.equals(language.code, $0) } ?? false
          return marked
        }
        state.availableLanguages = updatedLanguages
        state.currentLanguage = updatedLanguages.first(where: \.isSelected)
      case .error(let message):
        log.error("Failed to load languages")
        handleError(KotlinException(message), showGlobalBanner: false)
      }
    }
  }
}
