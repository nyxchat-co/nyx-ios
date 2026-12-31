import Foundation
import NyxDesignSystem
import NyxDomain
import NyxFoundation
import NyxTestSupport
import Testing
import os

@testable import FeatureSettings

/// The use cases a `SettingsViewModel` takes, stubbed as nyx-android's test stubs its mocks in
/// `setUp`: a stored user, biometrics available, a one-minute lock, English and Serbian with
/// English selected, and notifications allowed.
@MainActor
struct SettingsFixture {
  static let name = "Mark Anderson"
  static let english = Language(code: "en", displayName: "English", isSelected: true)
  static let serbian = Language(code: "sr", displayName: "Srpski")

  static func user(displayName: String = name, biometricsEnabled: Bool = false) -> User {
    User(displayName: displayName, avatar: nil, biometricsEnabled: biometricsEnabled)
  }

  let getUserProfile = StubNoParamsUseCase(
    GetUserProfileUseCase.Result.success(SettingsFixture.user()))
  let updateDisplayName = StubUseCase<
    UpdateDisplayNameUseCase.Params, UpdateDisplayNameUseCase.Result
  >(.success)
  let getBiometricAvailability = StubNoParamsUseCase(
    GetBiometricAvailabilityUseCase.Result.available)
  let setBiometricsEnabled = StubUseCase<
    SetBiometricsEnabledUseCase.Params, SetBiometricsEnabledUseCase.Result
  >(.success)
  let biometricVault = FakeBiometricVault()
  let getAppLockTimeout = StubNoParamsSyncUseCase(AppLockTimeout.oneMinute)
  let setAppLockTimeout = StubUseCase<
    SetAppLockTimeoutUseCase.Params, SetAppLockTimeoutUseCase.Result
  >(.success)
  let getAvailableLanguages = StubNoParamsUseCase(
    GetAvailableLanguagesUseCase.Result.success(
      languages: [SettingsFixture.english, SettingsFixture.serbian]))
  let setLanguage = StubUseCase<SetLanguageUseCase.Params, SetLanguageUseCase.Result>(.success)
  let getNotificationAccess = StubNoParamsUseCase(
    NotificationAccess(notificationsEnabled: true, fullScreenIntentBlocked: false))
  let getLinkPreviewEnabled = StubNoParamsSyncUseCase(false)
  let setLinkPreviewEnabled = RecordingSyncUseCase<Bool>()
  let getIncognitoKeyboardEnabled = StubNoParamsSyncUseCase(false)
  let setIncognitoKeyboardEnabled = RecordingSyncUseCase<Bool>()
  let getMediaQuality = StubNoParamsSyncUseCase(MediaQuality.standard)
  let setMediaQuality = RecordingSyncUseCase<MediaQuality>()
  let hasSecureLockScreen = StubNoParamsSyncUseCase(true)
  let validatePin = StubUseCase<ValidatePinUseCase.Params, ValidatePinUseCase.Result>(.success)
  let errorHandler = RecordingErrorHandler()
  let doubleTapStore = DoubleTapStore(preferences: MemoryPreferences())
  let newChatTimerStore = NewChatTimerStore(preferences: MemoryPreferences())
  let messageTextSizeStore = MessageTextSizeStore(preferences: MemoryPreferences())
  let screenSecurityStore = ScreenSecurityStore(preferences: MemoryPreferences())

  /// A view model over the stubs, not yet on screen.
  func makeViewModel(
    savedState: SettingsSavedState = SettingsSavedState(),
    setProfilePicture: SetProfilePictureUseCase? = nil
  ) -> SettingsViewModel {
    SettingsViewModel(
      getUserProfileUseCase: getUserProfile,
      updateDisplayNameUseCase: updateDisplayName,
      getBiometricAvailabilityUseCase: getBiometricAvailability,
      setBiometricsEnabledUseCase: setBiometricsEnabled,
      biometricVault: biometricVault,
      getAppLockTimeoutUseCase: getAppLockTimeout,
      setAppLockTimeoutUseCase: setAppLockTimeout,
      getAvailableLanguagesUseCase: getAvailableLanguages,
      setLanguageUseCase: setLanguage,
      privacyLevel: { .standard },
      getNotificationAccessUseCase: getNotificationAccess,
      getLinkPreviewEnabledUseCase: getLinkPreviewEnabled,
      setLinkPreviewEnabledUseCase: setLinkPreviewEnabled,
      getIncognitoKeyboardEnabledUseCase: getIncognitoKeyboardEnabled,
      setIncognitoKeyboardEnabledUseCase: setIncognitoKeyboardEnabled,
      getMediaQualityUseCase: getMediaQuality,
      setMediaQualityUseCase: setMediaQuality,
      hasSecureLockScreenUseCase: hasSecureLockScreen,
      doubleTapStore: doubleTapStore,
      newChatTimerStore: newChatTimerStore,
      messageTextSizeStore: messageTextSizeStore,
      screenSecurityStore: screenSecurityStore,
      pinStepUp: PinStepUpTesting.stepUp(validate: validatePin),
      setProfilePicture: setProfilePicture,
      makeAvatar: { $0 },
      savedState: savedState,
      globalErrorHandler: errorHandler
    )
  }

  /// A view model whose screen has appeared and loaded: Android's `viewModel()` and
  /// `advanceUntilIdle()`, as Android loads in `init`.
  func loadedViewModel(savedState: SettingsSavedState = SettingsSavedState()) async
    -> SettingsViewModel
  {
    let viewModel = makeViewModel(savedState: savedState)
    viewModel.onAppear()
    await advanceUntilIdle(viewModel)
    return viewModel
  }
}

/// A synchronous use case that records what it is handed and throws what it is told to.
final class RecordingSyncUseCase<Params: Sendable & Equatable>: SyncUseCase, @unchecked Sendable {
  private let lock = NSLock()
  private var recorded: [Params] = []
  private var failure: (any Error)?

  var calls: [Params] { lock.withLock { recorded } }

  func fail(with error: any Error) { lock.withLock { failure = error } }

  func callAsFunction(_ params: Params) throws {
    try lock.withLock {
      recorded.append(params)
      if let failure { throw failure }
    }
  }
}

/// Every event a view model sends from the moment the log is made: Android's
/// `launch { vm.events.toList(events) }`. The log ends when the view model goes, which finishes
/// its events.
@MainActor
final class SettingsEventLog {
  private(set) var events: [SettingsEvent] = []
  private(set) var isFinished = false

  init(_ viewModel: SettingsViewModel) {
    let stream = viewModel.events
    Task { @MainActor in
      for await event in stream {
        self.events.append(event)
      }
      self.isFinished = true
    }
  }

  /// Waits until `count` events are in the log, as Android's `advanceUntilIdle()` lets the
  /// collector take them.
  func waitFor(count: Int) async -> Bool {
    await waitUntil { events.count >= count }
  }

  /// Waits for the log to end, after the test has let the view model go.
  func waitForEnd() async -> Bool {
    await waitUntil { isFinished }
  }
}

/// The Settings tab: nyx-android's `SettingsViewModelTest`, case for case, with the same names.
///
/// The three things worth pinning down are the ones that write to persistent storage: renaming
/// the account, changing the lock timeout, and flipping biometric unlock. The last is the
/// subtlest: enabling has to go through a live biometric prompt first, disabling must not. The
/// Privacy section says how to allow
/// notifications and full-screen calls when the system does not let Nyx show them
/// (`docs/protocols/push.md`, "Registration").
///
/// Where Android collects the events and cancels the collector, these let the view model go,
/// which ends its events, so a test sees every event it sent. The cases after Android's pin what
/// the port adds: the load at the first appearance, the state a tap changes before its job runs,
/// and the rename kept in `SettingsSavedState`.

/// Preferences held in memory, under the double tap store of the fixture.
final class MemoryPreferences: AutoDownloadPreferences {
  private let stored = OSAllocatedUnfairLock<[String: String]>(initialState: [:])

  func getString(_ key: String) -> String? { stored.withLock { $0[key] } }
  func putString(_ key: String, _ value: String) { stored.withLock { $0[key] = value } }
  func putStrings(_ values: [String: String]) {
    stored.withLock { $0.merge(values) { _, new in new } }
  }
}
