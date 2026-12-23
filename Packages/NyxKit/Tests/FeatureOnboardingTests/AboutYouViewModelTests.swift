import Foundation
import NyxDomain
import NyxFoundation
import NyxL10n
import NyxTestSupport
import Testing

@testable import FeatureOnboarding

/// The display-name step: nyx-android's `AboutYouViewModelTest`.
@MainActor
struct AboutYouViewModelTests {
  private let saveUserProfileUseCase = StubUseCase<
    SaveUserProfileUseCase.Params, SaveUserProfileUseCase.Result
  >(.success)
  private let completeOnboardingUseCase = StubNoParamsUseCase<CompleteOnboardingUseCase.Result>(
    .success)
  private let authStateManager = RecordingSetupCompletion()
  private let hasSecureLockScreen = StubNoParamsSyncUseCase(true)
  private let errorHandler = RecordingErrorHandler()
  private let aboutYouViewModel: AboutYouViewModel

  init() {
    aboutYouViewModel = Self.makeViewModel(
      saveUserProfileUseCase, completeOnboardingUseCase, authStateManager, hasSecureLockScreen,
      errorHandler)
  }

  private static func makeViewModel(
    _ save: StubUseCase<SaveUserProfileUseCase.Params, SaveUserProfileUseCase.Result>,
    _ complete: StubNoParamsUseCase<CompleteOnboardingUseCase.Result>,
    _ setup: RecordingSetupCompletion, _ lock: StubNoParamsSyncUseCase<Bool>,
    _ errors: RecordingErrorHandler
  ) -> AboutYouViewModel {
    AboutYouViewModel(
      saveUserProfileUseCase: save, completeOnboardingUseCase: complete,
      authStateManager: setup, hasSecureLockScreenUseCase: lock, globalErrorHandler: errors)
  }

  /// A view model with a picture maker and the Settings picture use case behind a recorder.
  private func pictureViewModel(
    _ recorder: PictureRecorder, makes jpeg: Data? = Data([1, 2, 3])
  ) -> AboutYouViewModel {
    AboutYouViewModel(
      saveUserProfileUseCase: saveUserProfileUseCase,
      completeOnboardingUseCase: completeOnboardingUseCase, authStateManager: authStateManager,
      hasSecureLockScreenUseCase: hasSecureLockScreen, makeAvatar: { _ in jpeg },
      setProfilePicture: { jpeg in recorder.save(jpeg) }, globalErrorHandler: errorHandler)
  }

  private func advanceUntilIdle() async {
    #expect(await NyxTestSupport.advanceUntilIdle(aboutYouViewModel))
  }

  private static func params(_ displayName: String, avatar: String? = nil)
    -> SaveUserProfileUseCase.Params
  {
    SaveUserProfileUseCase.Params(displayName: displayName, avatar: avatar)
  }

  @Test("display name updates correctly and clears validation errors")
  func displayNameClearsValidation() async {
    aboutYouViewModel.saveUserInfo()  // This will trigger validation error
    await advanceUntilIdle()
    #expect(
      aboutYouViewModel.state.errorKey != nil,
      "Should have validation error for empty name")

    aboutYouViewModel.updateDisplayName("John Doe")

    let state = aboutYouViewModel.state
    #expect(state.displayName == "John Doe", "Should update display name")
    #expect(state.errorKey == nil, "Should clear validation error on update")
  }

  @Test("avatar updates correctly")
  func avatarUpdates() {
    aboutYouViewModel.updateAvatar("https://example.com/avatar.jpg")
    #expect(
      aboutYouViewModel.state.avatar == "https://example.com/avatar.jpg", "Should update avatar")
  }

  @Test("save with valid display name succeeds")
  func saveSucceeds() async {
    saveUserProfileUseCase.stub(.success)

    aboutYouViewModel.updateDisplayName("Jane Smith")
    aboutYouViewModel.saveUserInfo()
    await advanceUntilIdle()

    let state = aboutYouViewModel.state
    #expect(state.isLoading, "Should stay busy until the next screen shows")
    #expect(state.setupComplete, "Should indicate setup complete")
    #expect(state.errorKey == nil, "Should have no error")
    #expect(aboutYouViewModel.saveState.isSuccess, "Save state should be success")
    #expect(saveUserProfileUseCase.calls == [Self.params("Jane Smith")])
  }

  @Test("a second tap while the save runs does nothing")
  func secondTapIsIgnored() async {
    aboutYouViewModel.updateDisplayName("Jane Smith")
    aboutYouViewModel.saveUserInfo()
    aboutYouViewModel.saveUserInfo()
    await advanceUntilIdle()

    #expect(saveUserProfileUseCase.calls == [Self.params("Jane Smith")])
    #expect(aboutYouViewModel.state.setupComplete)
  }

  @Test("next works without a picture and never touches the picture use case")
  func nextWithoutPicture() async {
    let recorder = PictureRecorder()
    let model = pictureViewModel(recorder)

    model.updateDisplayName("Jane")
    model.saveUserInfo()
    #expect(await NyxTestSupport.advanceUntilIdle(model))

    #expect(model.state.setupComplete)
    #expect(recorder.events.isEmpty)
  }

  @Test("a picked picture is held until setup completes, then saved through the Settings use case")
  func pictureHeldUntilSetupCompletes() async {
    let recorder = PictureRecorder()
    let model = pictureViewModel(recorder)
    authStateManager.onCall = { recorder.log("setup") }

    model.onPictureChosen(Data([9]))
    #expect(await NyxTestSupport.advanceUntilIdle(model))
    model.onPictureNoticeAccepted()
    #expect(recorder.events.isEmpty, "Nothing is stored before setup completes")

    model.updateDisplayName("Jane")
    model.saveUserInfo()
    #expect(await NyxTestSupport.advanceUntilIdle(model))

    #expect(recorder.events == ["setup", "picture 3"])
    #expect(model.state.setupComplete)
  }

  @Test("a pick still encoding when Next runs is the one that gets saved")
  func nextWaitsForTheEncode() async {
    let recorder = PictureRecorder()
    let encoder = ControlledEncoder()
    let model = AboutYouViewModel(
      saveUserProfileUseCase: saveUserProfileUseCase,
      completeOnboardingUseCase: completeOnboardingUseCase, authStateManager: authStateManager,
      hasSecureLockScreenUseCase: hasSecureLockScreen, makeAvatar: { await encoder.make($0) },
      setProfilePicture: { jpeg in recorder.save(jpeg) }, globalErrorHandler: errorHandler)

    // The first pick is kept; the second is still encoding when Next runs
    model.onPictureChosen(Data([1]))
    while !model.state.showPictureNotice { await Task.yield() }
    model.onPictureNoticeAccepted()
    model.onPictureChosen(Data([2]))
    while !encoder.isWaiting { await Task.yield() }
    #expect(model.state.isEncodingPicture)

    model.updateDisplayName("Jane")
    model.saveUserInfo()
    await Task.yield()
    encoder.finish(Data([7, 7]))
    #expect(await NyxTestSupport.advanceUntilIdle(model))

    #expect(recorder.events == ["picture 2"])
    #expect(model.state.setupComplete)
  }

  @Test("a picture that cannot be saved does not hold setup back")
  func failedPictureDoesNotBlockSetup() async {
    let recorder = PictureRecorder(saves: false)
    let model = pictureViewModel(recorder)

    model.onPictureChosen(Data([9]))
    #expect(await NyxTestSupport.advanceUntilIdle(model))
    model.onPictureNoticeAccepted()
    model.updateDisplayName("Jane")
    model.saveUserInfo()
    #expect(await NyxTestSupport.advanceUntilIdle(model))

    #expect(model.state.setupComplete)
    #expect(errorHandler.errors.count == 1, "Should tell the person in the banner")
  }

  @Test("the notice comes before the picture is kept, the first time only")
  func noticeBeforePicture() async {
    let model = pictureViewModel(PictureRecorder())

    model.onPictureChosen(Data([9]))
    #expect(await NyxTestSupport.advanceUntilIdle(model))
    #expect(model.state.showPictureNotice)
    #expect(model.state.picture == nil)

    model.onPictureNoticeAccepted()
    #expect(model.state.picture == Data([1, 2, 3]))

    model.onPictureChosen(Data([8]))
    #expect(await NyxTestSupport.advanceUntilIdle(model))
    #expect(!model.state.showPictureNotice)
  }

  @Test("save with valid display name and avatar succeeds")
  func saveWithAvatarSucceeds() async {
    saveUserProfileUseCase.stub(.success)

    aboutYouViewModel.updateDisplayName("John Avatar")
    aboutYouViewModel.updateAvatar("https://example.com/john.jpg")
    aboutYouViewModel.saveUserInfo()
    await advanceUntilIdle()

    let state = aboutYouViewModel.state
    #expect(state.setupComplete, "Should indicate setup complete")
    #expect(state.isLoading, "Should stay busy until the next screen shows")
    #expect(state.errorKey == nil, "Should have no error")
    #expect(aboutYouViewModel.saveState.isSuccess, "Save state should be success")
    #expect(
      saveUserProfileUseCase.calls == [
        Self.params("John Avatar", avatar: "https://example.com/john.jpg")
      ])
  }

  @Test("save with empty display name shows validation error")
  func emptyNameRefused() async {
    aboutYouViewModel.saveUserInfo()
    await advanceUntilIdle()

    let state = aboutYouViewModel.state
    #expect(!state.isLoading, "Should not be loading")
    #expect(!state.setupComplete, "Should not indicate success")
    #expect(state.errorKey == .errorDisplayNameRequired, "Should show validation error")
    #expect(errorHandler.errors.count == 1, "Should tell the person in the banner")
    #expect(aboutYouViewModel.saveState.isIdle, "Save state should remain idle")
    // Should not call use case with invalid input
    #expect(saveUserProfileUseCase.calls.isEmpty)
  }

  @Test("save with blank display name shows validation error")
  func blankNameRefused() async {
    aboutYouViewModel.updateDisplayName("   ")
    aboutYouViewModel.saveUserInfo()
    await advanceUntilIdle()

    let state = aboutYouViewModel.state
    #expect(
      state.errorKey == .errorDisplayNameRequired, "Should show validation error for blank name")
    #expect(!state.setupComplete, "Should not indicate success")
    // Should not call use case
    #expect(saveUserProfileUseCase.calls.isEmpty)
  }

  @Test("save error is handled gracefully")
  func saveErrorHandled() async {
    saveUserProfileUseCase.stub(.error(message: "Database connection failed"))

    aboutYouViewModel.updateDisplayName("Error Test")
    aboutYouViewModel.saveUserInfo()
    await advanceUntilIdle()

    let state = aboutYouViewModel.state
    #expect(!state.isLoading, "Should not be loading")
    #expect(!state.setupComplete, "Should not indicate success")
    #expect(state.errorKey == .aboutYouSaveFailed, "Should show error message")
    #expect(
      errorHandler.errors.first?.kind == .actionFailed, "Should tell the person in the banner")
    #expect(
      aboutYouViewModel.saveState.errorMessage == "Database connection failed",
      "Should have correct error message")
  }

  @Test("empty avatar string is converted to null for use case")
  func emptyAvatarIsNil() async {
    saveUserProfileUseCase.stub(.success)

    aboutYouViewModel.updateDisplayName("No Avatar User")
    aboutYouViewModel.updateAvatar("")  // Empty string
    aboutYouViewModel.saveUserInfo()
    await advanceUntilIdle()

    // Empty string converted to nil
    #expect(saveUserProfileUseCase.calls == [Self.params("No Avatar User", avatar: nil)])
  }

  @Test("multiple display name updates work correctly")
  func multipleUpdates() {
    aboutYouViewModel.updateDisplayName("J")
    #expect(aboutYouViewModel.state.displayName == "J", "Should update to single character")

    aboutYouViewModel.updateDisplayName("Jo")
    #expect(aboutYouViewModel.state.displayName == "Jo", "Should update to two characters")

    aboutYouViewModel.updateDisplayName("John")
    #expect(aboutYouViewModel.state.displayName == "John", "Should update to full name")

    aboutYouViewModel.updateDisplayName("Joh")
    aboutYouViewModel.updateDisplayName("Jo")
    aboutYouViewModel.updateDisplayName("J")
    aboutYouViewModel.updateDisplayName("")
    #expect(aboutYouViewModel.state.displayName == "", "Should handle backspacing to empty")
  }

  @Test("validation error clears when valid name is entered after invalid")
  func validationClearsOnValidName() async {
    aboutYouViewModel.saveUserInfo()  // Empty name
    await advanceUntilIdle()
    #expect(aboutYouViewModel.state.errorKey != nil, "Should have validation error")

    aboutYouViewModel.updateDisplayName("Valid Name")

    let state = aboutYouViewModel.state
    #expect(state.errorKey == nil, "Should clear validation error on valid input")
    #expect(state.displayName == "Valid Name", "Should update display name")
  }

  @Test("use case validation error is handled separately from UI validation")
  func useCaseValidationSeparate() async {
    let longName = "Very Long Display Name That Exceeds Maximum Character Limit"
    saveUserProfileUseCase.stub(.error(message: "Display name is too long"))

    aboutYouViewModel.updateDisplayName(longName)
    aboutYouViewModel.saveUserInfo()
    await advanceUntilIdle()

    let state = aboutYouViewModel.state
    #expect(state.errorKey == .aboutYouSaveFailed, "Should show use case error")
    #expect(!state.setupComplete, "Should not indicate success")
  }

  @Test("business logic validates complete profile setup flow")
  func completeFlow() async {
    saveUserProfileUseCase.stub(.success)

    aboutYouViewModel.updateDisplayName("Complete User")
    #expect(aboutYouViewModel.state.displayName == "Complete User", "Should store display name")
    #expect(aboutYouViewModel.state.errorKey == nil, "Should have no validation error")

    aboutYouViewModel.updateAvatar("https://example.com/complete.jpg")
    #expect(
      aboutYouViewModel.state.avatar == "https://example.com/complete.jpg", "Should store avatar")

    aboutYouViewModel.saveUserInfo()
    await advanceUntilIdle()

    let finalState = aboutYouViewModel.state
    #expect(finalState.setupComplete, "Profile should be saved and setup completed")
    #expect(finalState.isLoading, "Should stay busy until the next screen shows")
    #expect(finalState.errorKey == nil, "Should have no error")
    #expect(aboutYouViewModel.saveState.isSuccess, "Save operation should succeed")

    // Verify correct data was sent to encrypted storage
    #expect(
      saveUserProfileUseCase.calls == [
        Self.params("Complete User", avatar: "https://example.com/complete.jpg")
      ])
  }

  @Test("business logic validates profile setup without avatar flow")
  func flowWithoutAvatar() async {
    saveUserProfileUseCase.stub(.success)

    aboutYouViewModel.updateDisplayName("Avatar Optional User")
    aboutYouViewModel.saveUserInfo()
    await advanceUntilIdle()

    #expect(aboutYouViewModel.state.setupComplete, "Should save without avatar")
    #expect(saveUserProfileUseCase.calls == [Self.params("Avatar Optional User")])
  }

  @Test("should complete onboarding and start the session once the profile is saved")
  func nextCompletesOnboarding() async {
    aboutYouViewModel.updateDisplayName("Ana")
    aboutYouViewModel.saveUserInfo()
    await advanceUntilIdle()

    #expect(completeOnboardingUseCase.callCount == 1)
    #expect(authStateManager.callCount == 1)
    #expect(aboutYouViewModel.state.setupComplete)
    #expect(aboutYouViewModel.completionState.isSuccess)
  }

  @Test("should not complete onboarding when the profile is not saved")
  func saveFailureSkipsCompletion() async {
    saveUserProfileUseCase.stub(.error(message: "disk full"))

    aboutYouViewModel.updateDisplayName("Ana")
    aboutYouViewModel.saveUserInfo()
    await advanceUntilIdle()

    #expect(completeOnboardingUseCase.callCount == 0)
    #expect(authStateManager.callCount == 0)
    #expect(!aboutYouViewModel.state.setupComplete)
  }

  @Test("should not start the session when completing onboarding fails")
  func completionFailureDoesNotStartSession() async {
    completeOnboardingUseCase.stub(.error(message: "PIN is required"))

    aboutYouViewModel.updateDisplayName("Ana")
    aboutYouViewModel.saveUserInfo()
    await advanceUntilIdle()

    #expect(authStateManager.callCount == 0)
    #expect(!aboutYouViewModel.state.setupComplete)
    #expect(aboutYouViewModel.state.errorKey == .onboardingCompleteFailed)
  }

  @Test("a session that does not start sends the screen to the login, where the PIN starts it")
  func sessionStartFailureLeavesForTheLogin() async {
    authStateManager.failure = TestFailure("database")

    aboutYouViewModel.updateDisplayName("Ana")
    aboutYouViewModel.saveUserInfo()
    await advanceUntilIdle()

    #expect(aboutYouViewModel.state.sessionStartFailed)
    #expect(!aboutYouViewModel.state.setupComplete)
    #expect(!aboutYouViewModel.state.isLoading)
    #expect(aboutYouViewModel.error != nil)
  }

  @Test("the session starts before setup is published as complete")
  func sessionStartsFirst() async {
    let publishedAtSessionStart = Recorder<[Bool]>()
    let viewModel = aboutYouViewModel
    authStateManager.onCall = {
      publishedAtSessionStart.append(
        [viewModel.state.setupComplete, viewModel.completionState.isSuccess])
    }

    aboutYouViewModel.updateDisplayName("Ana")
    aboutYouViewModel.saveUserInfo()
    await advanceUntilIdle()

    #expect(publishedAtSessionStart.values == [[false, false]])
  }

  @Test("should warn when the phone has no passcode, and not when it has one or it cannot be read")
  func passcodeWarning() {
    #expect(!aboutYouViewModel.state.showNoScreenLockWarning)

    hasSecureLockScreen.stub(false)
    let warned = Self.makeViewModel(
      saveUserProfileUseCase, completeOnboardingUseCase, authStateManager, hasSecureLockScreen,
      errorHandler)
    #expect(warned.state.showNoScreenLockWarning)

    hasSecureLockScreen.stub(throwing: TestFailure("unreadable"))
    let unreadable = Self.makeViewModel(
      saveUserProfileUseCase, completeOnboardingUseCase, authStateManager, hasSecureLockScreen,
      errorHandler)
    #expect(!unreadable.state.showNoScreenLockWarning)
  }
}

/// The "About you" field's rules, which nyx-android keeps in its composable.
@MainActor
struct AboutYouContentTests {
  @Test("should take a name that holds more than whitespace")
  func canContinue() {
    #expect(AboutYouContent.canContinue(with: "Jane"))
    #expect(AboutYouContent.canContinue(with: "  Jane "))
    #expect(!AboutYouContent.canContinue(with: ""))
    #expect(!AboutYouContent.canContinue(with: " \t\n"))
  }

  @Test("should count the limit in UTF-16 code units, as Kotlin's length does")
  func limit() {
    #expect(AboutYouContent.maxLength == AppConstants.Validation.maxDisplayNameLength)
    #expect(AboutYouContent.maxLength == UpdateDisplayNameUseCase.maxLength)
    // An emoji counts two units, so 13 of them pass 25
    #expect(KotlinText.length(String(repeating: "😀", count: 13)) > AboutYouContent.maxLength)
  }
}

/// What the picture closure saw, in order, with a "setup" the setup completion adds.
private final class PictureRecorder: @unchecked Sendable {
  private(set) var events: [String] = []
  private let saves: Bool

  init(saves: Bool = true) { self.saves = saves }

  func log(_ event: String) { events.append(event) }

  func save(_ jpeg: Data) -> Bool {
    events.append("picture \(jpeg.count)")
    return saves
  }
}

/// An encoder whose first call answers at once and whose second waits for `finish`.
private final class ControlledEncoder: @unchecked Sendable {
  private var calls = 0
  private var continuation: CheckedContinuation<Data?, Never>?
  var isWaiting: Bool { continuation != nil }

  func make(_ photo: Data) async -> Data? {
    calls += 1
    if calls == 1 { return Data([1]) }
    return await withCheckedContinuation { continuation = $0 }
  }

  func finish(_ jpeg: Data) {
    continuation?.resume(returning: jpeg)
    continuation = nil
  }
}
