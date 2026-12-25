import NyxDesignSystem
import NyxDomain
import NyxFoundation
import NyxL10n
import NyxTestSupport
import SwiftUI
import Testing

@testable import FeatureOnboarding

/// The use cases a `WelcomeViewModel` takes, stubbed, and the view model built over them, its
/// screen shown unless `appeared` is false. The languages are stubbed before the screen shows,
/// because the view model loads them then.
@MainActor
struct WelcomeFixture {
  let getStartDestination = StubNoParamsUseCase(
    GetStartDestinationUseCase.Result(destination: .welcome))
  let getAvailableLanguages: StubNoParamsUseCase<GetAvailableLanguagesUseCase.Result>
  let setLanguage = StubUseCase<SetLanguageUseCase.Params, SetLanguageUseCase.Result>(.success)
  let errorHandler = RecordingErrorHandler()
  let flow = RestoreFlowStore()
  let viewModel: WelcomeViewModel

  init(
    languages: GetAvailableLanguagesUseCase.Result = .success(languages: []),
    appeared: Bool = true
  ) {
    getAvailableLanguages = StubNoParamsUseCase(languages)
    viewModel = WelcomeViewModel(
      getStartDestinationUseCase: getStartDestination,
      getAvailableLanguagesUseCase: getAvailableLanguages,
      setLanguageUseCase: setLanguage,
      flow: flow,
      globalErrorHandler: errorHandler
    )
    if appeared { viewModel.onAppear() }
  }
}

/// When `WelcomeViewModel` loads the languages: as its screen first appears, not as it is made,
/// since SwiftUI may build a view model for every evaluation of the screen's parent and keep only
/// the first. Android loads them in `init`, which its `ViewModelStore` runs once.
@MainActor
struct WelcomeViewModelAppearTests {
  @Test("should run nothing, and show no banner, for a view model whose screen never appears")
  func buildingRunsNothing() async {
    // Given languages that fail to load
    let fixture = WelcomeFixture(languages: .error(message: "store unavailable"), appeared: false)

    // When the view model is only built
    await advanceUntilIdle(fixture.viewModel)

    // Then
    #expect(fixture.getAvailableLanguages.callCount == 0)
    #expect(fixture.viewModel.runningJobCount == 0)
    #expect(fixture.viewModel.error == nil)
    #expect(fixture.errorHandler.errors.isEmpty)
  }

  @Test("should load the languages once, however many times the screen appears")
  func loadsOnce() async {
    // Given
    let english = Language(code: "en", displayName: "English", isSelected: true)
    let fixture = WelcomeFixture(languages: .success(languages: [english]), appeared: false)

    // When the screen appears, and appears again
    fixture.viewModel.onAppear()
    await advanceUntilIdle(fixture.viewModel)
    fixture.viewModel.onAppear()
    await advanceUntilIdle(fixture.viewModel)

    // Then
    #expect(fixture.getAvailableLanguages.callCount == 1)
    #expect(fixture.viewModel.state.availableLanguages == [english])
    #expect(fixture.viewModel.state.currentLanguage == english)
  }

  @Test("should load once and raise no banner for a failed load, however often the screen appears")
  func failedLoadRaisesNoBanner() async {
    // Given
    let fixture = WelcomeFixture(languages: .error(message: "store unavailable"))
    await advanceUntilIdle(fixture.viewModel)

    // When the screen appears again
    fixture.viewModel.onAppear()
    await advanceUntilIdle(fixture.viewModel)

    // Then
    #expect(fixture.getAvailableLanguages.callCount == 1)
    #expect(fixture.errorHandler.errors.isEmpty)
  }
}

/// Where `WelcomeViewModel.onSetupClicked()` sends the user: nyx-android's
/// `WelcomeViewModelSetupTest`, which keeps the start destination to route mapping and the
/// cancellation rethrow under test.
@MainActor
struct WelcomeViewModelSetupTests {
  @Test("finished onboarding sends setup to login")
  func finishedOnboardingSendsToLogin() async {
    // Given
    let fixture = WelcomeFixture()
    fixture.getStartDestination.stub(GetStartDestinationUseCase.Result(destination: .login))
    let viewModel = fixture.viewModel

    // When
    viewModel.onSetupClicked()
    await advanceUntilIdle(viewModel)

    // Then
    let state = viewModel.state
    #expect(state.navigationDestination == .login)
    #expect(state.shouldNavigateToSetup)
    #expect(!state.isLoading)
    #expect(viewModel.error == nil)
  }

  @Test("a plain setup forgets a restore chosen and abandoned earlier")
  func setupForgetsTheChosenRestore() async {
    let fixture = WelcomeFixture()
    fixture.flow.choose(.fromFile)
    let viewModel = fixture.viewModel

    viewModel.onSetupClicked()
    await advanceUntilIdle(viewModel)

    #expect(fixture.flow.mode == nil)
  }

  @Test("unfinished onboarding sends setup to pin set-up")
  func unfinishedOnboardingSendsToPinSetup() async {
    // Given
    let fixture = WelcomeFixture()
    fixture.getStartDestination.stub(GetStartDestinationUseCase.Result(destination: .welcome))
    let viewModel = fixture.viewModel

    // When
    viewModel.onSetupClicked()
    await advanceUntilIdle(viewModel)

    // Then
    let state = viewModel.state
    #expect(state.navigationDestination == .pinCodeSetUp)
    #expect(state.shouldNavigateToSetup)
    #expect(!state.isLoading)
    #expect(viewModel.error == nil)
  }

  @Test("should disable the setup button inside the tap, before the check's job runs")
  func setupLoadsAtOnce() async {
    // Given
    let fixture = WelcomeFixture()
    let viewModel = fixture.viewModel
    await advanceUntilIdle(viewModel)

    // When
    viewModel.onSetupClicked()

    // Then the button's guard is set within the tap, as Android's immediate dispatch sets it
    #expect(viewModel.state.isLoading)
    #expect(fixture.getStartDestination.callCount == 0)

    await advanceUntilIdle(viewModel)
    #expect(!viewModel.state.isLoading)
    #expect(fixture.getStartDestination.callCount == 1)
  }

  @Test("should close the modal and move the selection inside the tap")
  func languageSelectedAtOnce() async {
    // Given
    let english = Language(code: "en", displayName: "English", isSelected: true)
    let spanish = Language(code: "es", displayName: "Español", isSelected: false)
    let fixture = WelcomeFixture(languages: .success(languages: [english, spanish]))
    let viewModel = fixture.viewModel
    await advanceUntilIdle(viewModel)
    viewModel.onLanguageButtonClicked()

    // When
    viewModel.onLanguageSelected("es")

    // Then
    #expect(!viewModel.state.showLanguageModal)
    #expect(viewModel.state.currentLanguage?.code == "es")
    #expect(fixture.setLanguage.calls.isEmpty)

    await advanceUntilIdle(viewModel)
    #expect(fixture.setLanguage.calls == [SetLanguageUseCase.Params(languageCode: "es")])
  }

  @Test("cancellation is rethrown rather than handled as a failed check")
  func cancellationIsRethrown() async {
    // Given
    let fixture = WelcomeFixture()
    fixture.getStartDestination.stub(throwing: CancellationError())
    let viewModel = fixture.viewModel

    // When
    viewModel.onSetupClicked()
    await advanceUntilIdle(viewModel)

    // Then - no fallback navigation and no error: the catch-all branch never ran
    let state = viewModel.state
    #expect(state.navigationDestination == nil)
    #expect(!state.shouldNavigateToSetup)
    #expect(viewModel.error == nil)
    #expect(fixture.errorHandler.errors.isEmpty)
  }
}

/// nyx-android's `WelcomeViewModelTest`, which is `@Ignore`d there because Mockito could not stub
/// the use cases before the view model's `init` ran. Here the stubs are in place before the screen
/// appears, which starts the load, so the cases run. Two expectations follow the view model rather than the ignored test: a picked
/// language comes back marked as selected, and the language button opens the modal even when the
/// languages failed to load.
@MainActor
struct WelcomeViewModelTests {
  private static let english = Language(code: "en", displayName: "English", isSelected: true)
  private static let spanish = Language(code: "es", displayName: "Español", isSelected: false)
  private static let french = Language(code: "fr", displayName: "Français", isSelected: false)
  private static let german = Language(code: "de", displayName: "Deutsch", isSelected: false)

  /// `language` as the view model marks it once picked.
  private static func selected(_ language: Language) -> Language {
    Language(code: language.code, displayName: language.displayName, isSelected: true)
  }

  @Test("setup button click navigates to pin setup for new users")
  func setupNavigatesToPinSetup() async {
    // Given - New user (fresh app installation)
    let fixture = WelcomeFixture()
    fixture.getStartDestination.stub(GetStartDestinationUseCase.Result(destination: .welcome))

    // When - User taps "Set up" button
    fixture.viewModel.onSetupClicked()
    await advanceUntilIdle(fixture.viewModel)

    // Then - Should navigate to PIN setup
    let state = fixture.viewModel.state
    #expect(!state.isLoading, "Should not be loading after completion")
    #expect(state.shouldNavigateToSetup, "Should trigger navigation")
    #expect(state.navigationDestination == .pinCodeSetUp, "Should navigate to PIN setup")
    #expect(fixture.getStartDestination.callCount == 1)
  }

  @Test("finished onboarding redirects to login screen")
  func finishedOnboardingRedirectsToLogin() async {
    // Given - Onboarding already finished on this device
    let fixture = WelcomeFixture()
    fixture.getStartDestination.stub(GetStartDestinationUseCase.Result(destination: .login))

    // When - User taps setup button
    fixture.viewModel.onSetupClicked()
    await advanceUntilIdle(fixture.viewModel)

    // Then - Should redirect to login instead of PIN setup
    let state = fixture.viewModel.state
    #expect(state.shouldNavigateToSetup, "Should trigger navigation")
    #expect(state.navigationDestination == .login, "Should redirect to login")
  }

  @Test("use case error provides fallback navigation to continue setup")
  func useCaseErrorFallsBack() async {
    // Given - GetStartDestinationUseCase returns error
    let fixture = WelcomeFixture()
    fixture.getStartDestination.stub(
      GetStartDestinationUseCase.Result(
        destination: .welcome, error: "Network initialization failed", checkFailed: true))

    // When - User taps setup button
    fixture.viewModel.onSetupClicked()
    await advanceUntilIdle(fixture.viewModel)

    // Then - Should provide fallback navigation (business outcome)
    let state = fixture.viewModel.state
    #expect(state.shouldNavigateToSetup, "Should still allow setup")
    #expect(state.navigationDestination == .pinCodeSetUp, "Should fallback to PIN setup")
  }

  @Test("use case exception provides fallback navigation to continue setup")
  func useCaseExceptionFallsBack() async {
    // Given - GetStartDestinationUseCase throws exception
    let fixture = WelcomeFixture()
    fixture.getStartDestination.stub(throwing: KotlinException("Initialization crashed"))

    // When - User taps setup button
    fixture.viewModel.onSetupClicked()
    await advanceUntilIdle(fixture.viewModel)

    // Then - Should provide fallback navigation (business outcome)
    let state = fixture.viewModel.state
    #expect(state.shouldNavigateToSetup, "Should still allow setup")
    #expect(state.navigationDestination == .pinCodeSetUp, "Should fallback to PIN setup")
  }

  @Test("over a key vault that cannot be checked setup does not start; the next tap checks again")
  func undecidedCheckStartsNoSetup() async {
    let fixture = WelcomeFixture()
    fixture.getStartDestination.stub(
      GetStartDestinationUseCase.Result(destination: .undecided, checkFailed: true))

    fixture.viewModel.onSetupClicked()
    await advanceUntilIdle(fixture.viewModel)

    #expect(!fixture.viewModel.state.shouldNavigateToSetup)
    #expect(!fixture.viewModel.state.isLoading)
    #expect(fixture.viewModel.error != nil)

    fixture.getStartDestination.stub(GetStartDestinationUseCase.Result(destination: .login))
    fixture.viewModel.onSetupClicked()
    await advanceUntilIdle(fixture.viewModel)
    #expect(fixture.viewModel.state.navigationDestination == .login)
  }

  @Test("navigation state is properly reset after handling")
  func navigationResetsAfterHandling() async {
    // Given - Successful setup navigation
    let fixture = WelcomeFixture()
    fixture.getStartDestination.stub(GetStartDestinationUseCase.Result(destination: .welcome))
    fixture.viewModel.onSetupClicked()
    await advanceUntilIdle(fixture.viewModel)

    // Verify navigation was triggered
    let navigatingState = fixture.viewModel.state
    #expect(navigatingState.shouldNavigateToSetup, "Should trigger navigation")
    #expect(navigatingState.navigationDestination != nil, "Should have destination")

    // When - Navigation is handled (UI consumed the navigation event)
    fixture.viewModel.onNavigationHandled()

    // Then - Navigation state should be reset
    let resetState = fixture.viewModel.state
    #expect(!resetState.shouldNavigateToSetup, "Should reset navigation trigger")
    #expect(resetState.navigationDestination == nil, "Should clear navigation destination")
  }

  @Test("error state can be cleared independently")
  func errorClearsIndependently() async {
    // Given - Error occurred and was handled
    let fixture = WelcomeFixture()
    fixture.getStartDestination.stub(
      GetStartDestinationUseCase.Result(
        destination: .welcome, error: "Some initialization warning", checkFailed: true))
    fixture.viewModel.onSetupClicked()
    await advanceUntilIdle(fixture.viewModel)

    // Verify error was set
    #expect(fixture.viewModel.error != nil, "Should have error state")

    // When - UI clears the error
    fixture.viewModel.clearUiError()

    // Then - Error should be cleared
    #expect(fixture.viewModel.error == nil, "Should clear error state")
  }

  @Test("multiple setup clicks are handled correctly")
  func multipleSetupClicks() async {
    // Given - User taps setup button multiple times quickly
    let fixture = WelcomeFixture()
    fixture.getStartDestination.stub(GetStartDestinationUseCase.Result(destination: .welcome))

    // When - User taps setup button multiple times
    fixture.viewModel.onSetupClicked()
    fixture.viewModel.onSetupClicked()
    fixture.viewModel.onSetupClicked()
    await advanceUntilIdle(fixture.viewModel)

    // Then - Should handle gracefully (no crashes, navigation still works)
    let state = fixture.viewModel.state
    #expect(!state.isLoading, "Should finish loading")
    #expect(state.shouldNavigateToSetup, "Should trigger navigation")
    #expect(state.navigationDestination == .pinCodeSetUp, "Should navigate to PIN setup")
    // Use case should be called (potentially multiple times, which is fine)
    #expect(fixture.getStartDestination.callCount >= 1)
  }

  @Test("business logic validates correct navigation flow decision")
  func navigationFlowDecision() async {
    // Given - Various destination scenarios
    let fixture = WelcomeFixture()
    let testCases: [(StartDestination, WelcomeDestination)] = [
      (.welcome, .pinCodeSetUp),  // Normal new user
      (.login, .login),  // Onboarding already finished
    ]

    for (input, expected) in testCases {
      // Reset ViewModel state
      fixture.viewModel.onNavigationHandled()

      // Given - Specific destination result
      fixture.getStartDestination.stub(GetStartDestinationUseCase.Result(destination: input))

      // When - User taps setup
      fixture.viewModel.onSetupClicked()
      await advanceUntilIdle(fixture.viewModel)

      // Then - Should navigate to correct destination
      #expect(
        fixture.viewModel.state.navigationDestination == expected,
        "Destination \(input) should map to \(expected)")
    }
  }

  @Test("language button click shows language modal")
  func languageButtonShowsModal() async {
    // Given - Available languages use case returns languages
    let availableLanguages = [Self.english, Self.spanish]
    let fixture = WelcomeFixture(languages: .success(languages: availableLanguages))

    // When - User clicks language button
    fixture.viewModel.onLanguageButtonClicked()
    await advanceUntilIdle(fixture.viewModel)

    // Then - Should show language modal with available languages
    let state = fixture.viewModel.state
    #expect(state.showLanguageModal, "Should show language modal")
    #expect(state.availableLanguages == availableLanguages, "Should have available languages")
    #expect(state.currentLanguage == availableLanguages[0], "Should set current language")
    #expect(fixture.getAvailableLanguages.callCount == 1)
  }

  @Test("language modal dismiss hides modal")
  func modalDismissHides() async {
    // Given - Language modal is shown
    let fixture = WelcomeFixture()
    fixture.viewModel.onLanguageButtonClicked()
    await advanceUntilIdle(fixture.viewModel)

    // When - User dismisses modal
    fixture.viewModel.onLanguageModalDismissed()

    // Then - Should hide modal
    #expect(!fixture.viewModel.state.showLanguageModal, "Should hide language modal")
  }

  @Test("language selection changes current language and hides modal")
  func languageSelection() async {
    // Given - Available languages and modal is shown
    let availableLanguages = [Self.english, Self.spanish, Self.french]
    let fixture = WelcomeFixture(languages: .success(languages: availableLanguages))
    fixture.viewModel.onLanguageButtonClicked()
    await advanceUntilIdle(fixture.viewModel)

    // When - User selects Spanish
    let spanishLanguage = availableLanguages[1]
    fixture.viewModel.onLanguageSelected(spanishLanguage.code)
    await advanceUntilIdle(fixture.viewModel)

    // Then - Should set language and hide modal
    let state = fixture.viewModel.state
    #expect(!state.showLanguageModal, "Should hide modal after selection")
    #expect(
      state.currentLanguage == Self.selected(spanishLanguage), "Should update current language")
    #expect(fixture.setLanguage.calls == [SetLanguageUseCase.Params(languageCode: "es")])
  }

  @Test("get available languages error is handled gracefully")
  func languagesErrorHandled() async {
    // Given - Get available languages fails
    let fixture = WelcomeFixture(languages: .error(message: "Language service unavailable"))

    // When - User clicks language button
    fixture.viewModel.onLanguageButtonClicked()
    await advanceUntilIdle(fixture.viewModel)

    // Then - The modal opens on the click, with no languages
    let state = fixture.viewModel.state
    #expect(state.showLanguageModal, "Should show the modal the button opened")
    #expect(state.availableLanguages.isEmpty, "Should have empty language list")
    #expect(state.currentLanguage == nil, "Should not have current language")
  }

  @Test("set language error is handled gracefully")
  func setLanguageErrorHandled() async {
    // Given - Available languages work but set language fails
    let availableLanguages = [Self.english, Self.french]
    let fixture = WelcomeFixture(languages: .success(languages: availableLanguages))
    fixture.setLanguage.stub(.error(message: "Failed to save language preference"))
    fixture.viewModel.onLanguageButtonClicked()
    await advanceUntilIdle(fixture.viewModel)

    // When - User selects French but it fails
    fixture.viewModel.onLanguageSelected(availableLanguages[1].code)
    await advanceUntilIdle(fixture.viewModel)

    // Then - Should handle error gracefully
    // Modal should be hidden regardless of error
    #expect(!fixture.viewModel.state.showLanguageModal, "Should hide modal even on error")

    // Error should be handled by error handler
    #expect(fixture.errorHandler.errors.count == 1)
  }

  @Test("language functionality does not interfere with setup flow")
  func languageDoesNotInterfereWithSetup() async {
    // Given - Language operations and setup navigation
    let availableLanguages = [Self.english, Self.german]
    let fixture = WelcomeFixture(languages: .success(languages: availableLanguages))
    fixture.getStartDestination.stub(GetStartDestinationUseCase.Result(destination: .welcome))

    // When - User changes language then clicks setup
    fixture.viewModel.onLanguageButtonClicked()
    await advanceUntilIdle(fixture.viewModel)

    fixture.viewModel.onLanguageSelected(availableLanguages[1].code)
    await advanceUntilIdle(fixture.viewModel)

    fixture.viewModel.onSetupClicked()
    await advanceUntilIdle(fixture.viewModel)

    // Then - Setup flow should work normally
    let state = fixture.viewModel.state
    #expect(!state.showLanguageModal, "Modal should be hidden")
    #expect(state.shouldNavigateToSetup, "Should navigate to setup")
    #expect(state.navigationDestination == .pinCodeSetUp, "Should navigate to PIN setup")

    // Both language and setup use cases should be called
    #expect(fixture.setLanguage.calls == [SetLanguageUseCase.Params(languageCode: "de")])
    #expect(fixture.getStartDestination.callCount == 1)
  }

  @Test("multiple language selections work correctly")
  func multipleLanguageSelections() async {
    // Given - Available languages
    let availableLanguages = [Self.english, Self.spanish, Self.french]
    let fixture = WelcomeFixture(languages: .success(languages: availableLanguages))

    // When - User makes multiple language selections
    fixture.viewModel.onLanguageButtonClicked()
    await advanceUntilIdle(fixture.viewModel)
    fixture.viewModel.onLanguageSelected(availableLanguages[1].code)  // Spanish
    await advanceUntilIdle(fixture.viewModel)

    fixture.viewModel.onLanguageButtonClicked()
    await advanceUntilIdle(fixture.viewModel)
    fixture.viewModel.onLanguageSelected(availableLanguages[2].code)  // French
    await advanceUntilIdle(fixture.viewModel)

    // Then - Should handle multiple selections correctly
    let state = fixture.viewModel.state
    #expect(!state.showLanguageModal, "Modal should be hidden after final selection")
    #expect(
      state.currentLanguage == Self.selected(availableLanguages[2]),
      "Should have final selected language")
    #expect(state.availableLanguages.filter(\.isSelected).map(\.code) == ["fr"])

    // Both language changes should be called
    #expect(
      fixture.setLanguage.calls == [
        SetLanguageUseCase.Params(languageCode: "es"),
        SetLanguageUseCase.Params(languageCode: "fr"),
      ])
  }
}

/// The search of the welcome screen's language picker: Kotlin's `contains(query, ignoreCase = true)`
/// on the names, as `WelcomeContent` hands the languages, through `LanguageSelectionModal.options`,
/// and the rule to NyxDesignSystem's `LanguageSelectionModal`.
@MainActor
struct LanguageSelectionModalTests {
  private static let languages = [
    Language(code: "sr", displayName: "Srpski"),
    Language(code: "ru", displayName: "Русский"),
    Language(code: "en", displayName: "English", isSelected: true),
    Language(code: "el", displayName: "Ελληνικά"),
    Language(code: "tr", displayName: "Türkçe"),
  ]

  private func codes(_ query: String) -> [String] {
    LanguageSelectionModal.filter(
      LanguageSelectionModal.options(Self.languages), query: query,
      matches: KotlinText.containsIgnoringCase
    ).map(\.code)
  }

  @Test("should list every language for an empty query")
  func emptyQuery() {
    #expect(codes("") == ["sr", "ru", "en", "el", "tr"])
  }

  @Test("should keep the languages whose name contains the query, ignoring case")
  func matchesIgnoringCase() {
    #expect(codes("ENG") == ["en"])
    #expect(codes("рус") == ["ru"])
    #expect(codes("ΕΛΛ") == ["el"])
    #expect(codes("s") == ["sr", "en"])
    #expect(codes("x").isEmpty)
  }

  @Test("should not trim the query, as Android does not")
  func keepsSpaces() {
    #expect(codes(" english").isEmpty)
  }
}
