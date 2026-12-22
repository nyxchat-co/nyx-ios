import NyxDomain
import NyxProtocol
import NyxSecurity
import NyxTestSupport
import Testing

@testable import NyxData

/// `AutoDownloadSettingsRepositoryImpl` (`docs/protocols/attachments.md`, "On the device"), ported
/// from nyx-android's `AutoDownloadSettingsRepositoryImplTest` over the same in-memory preferences:
/// the defaults until a cell is set, each cell kept on the device on its own, a value this build
/// does not know read as the default, and nothing to set for a whistle thread. The keys and the
/// encrypted preferences the app stores them in follow.
@Suite(.timeLimit(.minutes(1)))
struct AutoDownloadSettingsRepositoryImplTests {
  private let preferences = InMemoryAutoDownloadPreferences()

  private func repository() -> AutoDownloadSettingsRepositoryImpl {
    AutoDownloadSettingsRepositoryImpl(preferences: preferences)
  }

  // MARK: Ported from AutoDownloadSettingsRepositoryImplTest

  @Test("should read the defaults of the table when nothing was set")
  func readsDefaults() async throws {
    let settings = try await repository().settings()

    #expect(settings == AutoDownloadSettings.defaults)
    #expect(settings.rule(type: .group, kind: .image) == .unmeteredOnly)
    #expect(settings.rule(type: .direct, kind: .video) == .never)
  }

  @Test("should keep a cell that is set, for a new process too, and only that cell")
  func keepsOneCell() async throws {
    #expect(try await repository().setRule(type: .direct, kind: .video, rule: .unmeteredOnly))

    // Read by another instance, as after a new process start
    let settings = try await repository().settings()

    #expect(settings.rule(type: .direct, kind: .video) == .unmeteredOnly)
    // The group cell of the same kind is its own
    #expect(settings.rule(type: .group, kind: .video) == .never)
    var defaultsDirect = AutoDownloadSettings.defaults.direct
    var settingsDirect = settings.direct
    defaultsDirect[.video] = nil
    settingsDirect[.video] = nil
    #expect(settingsDirect == defaultsDirect)
    #expect(settings.group == AutoDownloadSettings.defaults.group)
  }

  @Test("should set nothing for a whistle thread, which never downloads on its own")
  func whistleSetsNothing() async throws {
    let set = try await repository().setRule(type: .whistle, kind: .image, rule: .always)

    #expect(!set)
    #expect(preferences.values.isEmpty)
    #expect(try await repository().settings().rule(type: .whistle, kind: .image) == .never)
  }

  @Test("should read a value it does not know as the cell's default")
  func unknownValueReadsAsDefault() async throws {
    // A value a later build might write
    _ = try await repository().setRule(type: .group, kind: .voice, rule: .never)
    let key = try #require(preferences.values.keys.first)
    #expect(preferences.values.count == 1)
    preferences.values[key] = "WIFI_AND_ROAMING"

    #expect(try await repository().settings().rule(type: .group, kind: .voice) == .always)
  }

  // MARK: The keys and the stored values

  @Test("each cell is stored under its lower-case key, holding the rule's Kotlin name")
  func keysAndValues() async throws {
    let repository = self.repository()
    _ = try await repository.setRule(type: .direct, kind: .image, rule: .never)
    _ = try await repository.setRule(type: .group, kind: .file, rule: .unmeteredOnly)
    _ = try await repository.setRule(type: .group, kind: .video, rule: .always)

    #expect(
      preferences.values == [
        "auto_download_rule_direct_image": "NEVER",
        "auto_download_rule_group_file": "UNMETERED_ONLY",
        "auto_download_rule_group_video": "ALWAYS",
      ])
  }

  @Test("a stored name matches only exactly, case included")
  func storedNameMatchesExactly() async throws {
    preferences.values = ["auto_download_rule_direct_image": "never"]

    #expect(try await repository().settings().rule(type: .direct, kind: .image) == .always)
  }

  @Test("the settings and the writes live in the encrypted preferences")
  func storesInSecurePreferences() async throws {
    let keychain = PreferencesKeychain()
    let secure = securePreferences(keychain)
    let repository = AutoDownloadSettingsRepositoryImpl(
      preferences: UserAutoDownloadPreferences(preferences: secure))

    #expect(try await repository.setRule(type: .direct, kind: .file, rule: .always))

    #expect(keychain.values["auto_download_rule_direct_file"] == .string("ALWAYS"))
    let reread = AutoDownloadSettingsRepositoryImpl(
      preferences: UserAutoDownloadPreferences(preferences: securePreferences(keychain)))
    #expect(try await reread.settings().rule(type: .direct, kind: .file) == .always)
  }

  @Test("a cell that cannot be read throws, never its default")
  func unreadablePreferencesThrow() async throws {
    let keychain = PreferencesKeychain()
    keychain.refuseEverything(true)
    let repository = AutoDownloadSettingsRepositoryImpl(
      preferences: UserAutoDownloadPreferences(preferences: securePreferences(keychain)))

    await #expect(throws: PreferencesKeychain.refusal) {
      try await repository.settings()
    }
    await #expect(throws: PreferencesKeychain.refusal) {
      try await repository.setRule(type: .group, kind: .image, rule: .never)
    }
  }
}
