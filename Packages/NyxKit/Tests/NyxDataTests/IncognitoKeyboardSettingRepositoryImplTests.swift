import NyxDomain
import NyxTestSupport
import Testing

@testable import NyxData

/// `IncognitoKeyboardSettingRepositoryImpl`, over the in-memory preferences of the auto-download
/// settings: nyx-android's `KeyboardAndLinkPreviewSettingsTest` cases for the keyboard switch (off
/// before the user chooses, kept as `true`, a damaged entry reading as off), the key and the two
/// texts it keeps, and a failed read or write let through.
@Suite
struct IncognitoKeyboardSettingRepositoryImplTests {
  private let preferences = InMemoryAutoDownloadPreferences()

  private func repository() -> IncognitoKeyboardSettingRepositoryImpl {
    IncognitoKeyboardSettingRepositoryImpl(preferences: preferences)
  }

  @Test("the incognito keyboard is off until the user turns it on")
  func offByDefault() throws {
    #expect(try repository().isEnabled() == false)
    #expect(preferences.values.isEmpty)
  }

  @Test("the switch is kept for a new instance, under incognito_keyboard_enabled")
  func keepsTheSwitch() throws {
    try repository().setEnabled(true)
    #expect(preferences.values == ["incognito_keyboard_enabled": "true"])
    #expect(try repository().isEnabled())

    try repository().setEnabled(false)
    #expect(preferences.values == ["incognito_keyboard_enabled": "false"])
    #expect(try repository().isEnabled() == false)
  }

  @Test("anything but true, in exactly those letters, reads as off")
  func aDamagedEntryReadsAsOff() throws {
    for damaged in ["", "TRUE", "True", "1", "yes", " true", "true\n", "tru\u{E9}", "false"] {
      preferences.values = ["incognito_keyboard_enabled": damaged]
      #expect(try repository().isEnabled() == false, "entry: \(damaged.debugDescription)")
    }
  }

  @Test("the switch is not the link preview switch")
  func ownKey() throws {
    try LinkPreviewSettingRepositoryImpl(preferences: preferences).setEnabled(true)

    #expect(try repository().isEnabled() == false)
  }

  @Test("a preferences read that throws is thrown, and so is a write")
  func failuresAreLetThrough() {
    let failing = IncognitoKeyboardSettingRepositoryImpl(preferences: ThrowingPreferences())

    #expect(throws: ThrowingPreferences.Failure.self) { try failing.isEnabled() }
    #expect(throws: ThrowingPreferences.Failure.self) { try failing.setEnabled(true) }
  }

  @Test("the use cases read and write the repository")
  func useCases() throws {
    let repository = repository()

    #expect(try GetIncognitoKeyboardEnabledUseCase(repository: repository)() == false)
    try SetIncognitoKeyboardEnabledUseCase(repository: repository)(true)
    #expect(try GetIncognitoKeyboardEnabledUseCase(repository: repository)())
  }
}

/// The switch over the app's real preferences, which a device wipe clears.
@Suite
struct IncognitoKeyboardSettingWipeTests {
  @Test("the switch lives in the encrypted preferences, and a wipe gives back the default")
  func aWipeClearsTheSwitch() throws {
    let keychain = PreferencesKeychain()
    let secure = securePreferences(keychain)
    let repository = IncognitoKeyboardSettingRepositoryImpl(
      preferences: UserAutoDownloadPreferences(preferences: secure))
    try repository.setEnabled(true)
    #expect(keychain.values["incognito_keyboard_enabled"] == .string("true"))
    #expect(try repository.isEnabled())

    try secure.clearUserData()

    #expect(keychain.values["incognito_keyboard_enabled"] == nil)
    #expect(try repository.isEnabled() == false)
  }
}
