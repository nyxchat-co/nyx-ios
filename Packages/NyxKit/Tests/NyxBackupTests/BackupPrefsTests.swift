import Foundation
import NyxData
import NyxDomain
import NyxFixtures
import NyxPersistence
import NyxProtocol
import NyxSecurity
import NyxTestSupport
import Testing
import os

@testable import NyxBackup

/// The settings an archive carries and the flag a restore sets, held to the answers nyx-android's
/// own `BackupPrefs`, `UserBackupPrefsStore` and `UserRestoreMarker` give in
/// `backup_archive_fixture.json`, over the app's encrypted preferences in an in-memory Keychain and
/// its account in a real database (the display name, avatar and mediator DID).
/// `themeMode` is the port of nyx-android's `ThemeModeBackupTest`.
@Suite(.timeLimit(.minutes(1)))
final class BackupPrefsTests {
  private let keychain = MemoryKeychain()
  private let kit: BackupKit
  private let level = HeldLevel()

  /// The privacy level as the app's route store holds it: Maximum, not chosen, until one is.
  private final class HeldLevel: PrivacyLevelHolder {
    private let held = OSAllocatedUnfairLock(initialState: (PrivacyLevel.maximum, false))
    var privacyLevel: PrivacyLevel { held.withLock { $0.0 } }
    var isLevelChosen: Bool { held.withLock { $0.1 } }
    func setLevel(_ new: PrivacyLevel) -> Bool {
      held.withLock { $0 = (new, true) }
      return true
    }
    func chooseInitialLevel(_ new: PrivacyLevel) -> Bool { setLevel(new) }
  }

  init() throws {
    kit = try BackupKit()
  }

  deinit {
    kit.close()
  }

  private var preferences: SecurePreferences { SecurePreferences(keychain: keychain) }

  private var account: AccountStore { AccountStore(database: kit.database) }

  /// The palette's store sits over the same Keychain item the export reads, as in the app.
  private func themeStore(_ preferences: SecurePreferences) -> ThemeModeStore {
    ThemeModeStore(preferences: UserAutoDownloadPreferences(preferences: preferences))
  }

  private func store(_ preferences: SecurePreferences) -> UserBackupPrefsStore {
    UserBackupPrefsStore(
      preferences: preferences, account: account, themeMode: themeStore(preferences),
      level: level, raisingLevel: { $0() })
  }

  private func fixture(_ name: String) throws -> JSONObject {
    let root = try JSONObject(
      parsing: String(decoding: Fixtures.data("backup_archive_fixture.json"), as: UTF8.self))
    return try #require(root.optJSONObject(name))
  }

  private func prefs(_ object: JSONObject?) throws -> BackupPrefs {
    let object = try #require(object)
    var result = BackupPrefs()
    for entry in try #require(object.optJSONObject("strings")).entries {
      result.strings[entry.name] = try #require(entry.value.stringValue)
    }
    for entry in try #require(object.optJSONObject("longs")).entries {
      result.longs[entry.name] = try #require(entry.value.integerValue)
    }
    for entry in try #require(object.optJSONObject("bools")).entries {
      guard case .bool(let flag) = entry.value else {
        Issue.record("a bool")
        continue
      }
      result.bools[entry.name] = flag
    }
    return result
  }

  @Test("the filter keeps the carried keys and drops every other, by code units")
  func filters() throws {
    let filters = try #require(try fixture("prefs").optJSONArray("filters"))
    for index in 0..<filters.count {
      let item = try #require(filters.optJSONObject(index))
      let name = try item.getString("name")
      let filtered = BackupPrefKeys.filter(try prefs(item.optJSONObject("input")))
      #expect(filtered == (try prefs(item.optJSONObject("filtered"))), "case \(name)")
    }
  }

  @Test("the level left through the offer of Standard stays on the phone")
  func returnLevelIsNotCarried() {
    var prefs = BackupPrefs()
    prefs.strings["privacy_level_return"] = "tor:1700000000000"

    #expect(BackupPrefKeys.filter(prefs) == BackupPrefs())
  }

  @Test("the store reads the carried settings and nothing else, with Android's defaults")
  func reads() async throws {
    let read = try #require(try fixture("prefs").optJSONObject("read"))
    let stored = try #require(read.optJSONObject("stored"))
    for entry in stored.entries {
      switch entry.value {
      case .string(let text) where entry.name == BackupPrefKeys.displayName:
        try await account.setDisplayName(text)
      case .string(let text) where entry.name == BackupPrefKeys.avatar:
        try await account.setAvatar(text)
      case .string(let text) where entry.name == BackupPrefKeys.mediatorDid:
        try await account.setMediatorDid(text)
      case .string(let text): try preferences.saveString(entry.name, text)
      case .integer(let number): try preferences.saveLong(entry.name, number)
      case .bool(let flag): try preferences.saveBiometricsEnabled(flag)
      default: Issue.record("unexpected value")
      }
    }
    // The stored lock timeout and the biometrics flag have their own methods
    try preferences.saveAppLockTimeoutMs(
      try #require(stored.opt("app_lock_timeout_ms")?.integerValue))

    #expect(
      try await store(preferences).read()
        == (try prefs(read.optJSONObject("prefs"))))
    // The profile is in the account, not in the Keychain's item
    #expect(try preferences.getString(BackupPrefKeys.displayName) == nil)
  }

  @Test("the store reads Android's defaults from an empty account and preferences")
  func readsDefaults() async throws {
    let empty = SecurePreferences(keychain: MemoryKeychain())

    #expect(
      try await store(empty).read()
        == (try prefs(try fixture("prefs").optJSONObject("read_defaults"))))
  }

  @Test(
    "the store writes the carried settings, except the profile, and never the setup flag"
  )
  func writes() async throws {
    let write = try #require(try fixture("prefs").optJSONObject("write"))
    let carried = try prefs(write.optJSONObject("prefs"))

    try await store(preferences).write(carried)

    #expect(try preferences.getLanguageCode() == "sr")
    #expect(try await account.get() == AccountRecord(mediatorDid: "did:peer:me"))
    #expect(try preferences.getString("my_did_for_mediator") == nil)
    #expect(try preferences.getString("voice_playback_speed") == "1.5")
    #expect(try preferences.getString("link_previews_enabled") == "false")
    #expect(try preferences.getString("auto_download_rule_direct_image") == "WIFI")
    #expect(try preferences.getAppLockTimeoutMs(defaultValue: -1) == 60_000)
    #expect(try !preferences.getBiometricsEnabled())
    // The display name and the avatar are saved with the profile, the flag never
    #expect(try !preferences.isSetupComplete())
    // Android's calls, in the fixture, are the keys written above
    let calls = try #require(write.optJSONArray("calls"))
    #expect(calls.count == 7)
  }

  @Test("the palette choice travels, and a restore takes only a mode of ours")
  func themeMode() async throws {
    let themeMode = themeStore(preferences)
    let store = UserBackupPrefsStore(
      preferences: preferences, account: account, themeMode: themeMode, level: level,
      raisingLevel: { $0() })
    #expect(BackupPrefKeys.isCarriedString(BackupPrefKeys.themeMode))
    #expect(try await store.read().strings[BackupPrefKeys.themeMode] == nil)

    try preferences.saveString(BackupPrefKeys.themeMode, "SYSTEM")
    #expect(try await store.read().strings[BackupPrefKeys.themeMode] == "SYSTEM")

    for mode in ThemeMode.allCases {
      try await store.write(BackupPrefs(strings: [BackupPrefKeys.themeMode: mode.rawValue]))
      #expect(themeMode.mode == mode)
      #expect(try await store.read().strings[BackupPrefKeys.themeMode] == mode.rawValue)
    }
    try await store.write(BackupPrefs(strings: [BackupPrefKeys.themeMode: "DARK"]))
    for name in ["PURPLE", "", "light"] {
      try await store.write(BackupPrefs(strings: [BackupPrefKeys.themeMode: name]))
      #expect(themeMode.mode == .dark, "\(name.debugDescription) leaves the choice")
    }

    try await store.remove(keys: [BackupPrefKeys.themeMode])
    #expect(themeMode.mode == ThemeMode.default)
    #expect(try await store.read().strings[BackupPrefKeys.themeMode] == nil)
  }

  @Test("the privacy level travels under its backup name")
  func privacyLevelTravels() async throws {
    let store = store(preferences)
    #expect(try await store.read().strings[BackupPrefKeys.privacyLevel] == "maximum")
    #expect(PrivacyLevel.allCases.map(\.backupName) == ["standard", "medium", "maximum"])
  }

  @Test("an archive's level is a first choice when there is none, and only raises a chosen one")
  func archivedLevel() async throws {
    let archives: [String?] = ["standard", "medium", "maximum", "Medium", "", nil]
    let holders: [PrivacyLevel?] = [nil, .standard, .maximum]
    let expected: [[PrivacyLevel?]] = [
      [.standard, .standard, .maximum],
      [.tor, .tor, .maximum],
      [.maximum, .maximum, .maximum],
      [.maximum, .maximum, .maximum],
      [.maximum, .maximum, .maximum],
      [nil, .standard, .maximum],
    ]
    for (row, archived) in archives.enumerated() {
      for (column, holder) in holders.enumerated() {
        let held = HeldLevel()
        let raised = OSAllocatedUnfairLock(initialState: [String]())
        if let holder { held.setLevel(holder) }
        let store = UserBackupPrefsStore(
          preferences: preferences, account: account, themeMode: themeStore(preferences),
          level: held,
          raisingLevel: { raise in
            raised.withLock { $0.append("\(held.privacyLevel.backupName) before") }
            raise()
          })
        let strings = archived.map { [BackupPrefKeys.privacyLevel: $0] } ?? [:]
        try await store.write(BackupPrefs(strings: strings))
        let want = expected[row][column]
        // A level already chosen is raised only through the closure, which sees the one before
        let isRaise = holder.map { old in want.map { $0 > old } ?? false } ?? false
        #expect(
          raised.withLock { $0 } == (isRaise ? ["\(holder?.backupName ?? "") before"] : []),
          "\(archived.debugDescription) over \(String(describing: holder))")
        #expect(held.isLevelChosen == (want != nil || holder != nil))
        #expect(
          held.privacyLevel == (want ?? .maximum),
          "\(archived.debugDescription) over \(String(describing: holder))")
      }
    }
  }

  @Test("the incognito keyboard switch travels with the settings and is on again after a restore")
  func incognitoKeyboard() async throws {
    func switchOver(_ preferences: SecurePreferences) -> IncognitoKeyboardSettingRepositoryImpl {
      IncognitoKeyboardSettingRepositoryImpl(
        preferences: UserAutoDownloadPreferences(preferences: preferences))
    }
    try switchOver(preferences).setEnabled(true)

    let archived = try await store(preferences).read()
    let restored = SecurePreferences(keychain: MemoryKeychain())
    try await store(restored).write(BackupPrefKeys.filter(archived))

    #expect(archived.strings[BackupPrefKeys.incognitoKeyboard] == "true")
    #expect(try switchOver(restored).isEnabled())
  }

  @Test("removing the mediator DID clears the account's, and leaves the profile")
  func removesTheMediatorDid() async throws {
    try await account.setDisplayName("Alice")
    try await account.setMediatorDid("did:peer:me")

    try await store(preferences).remove(keys: [BackupPrefKeys.mediatorDid])

    #expect(try await account.get() == AccountRecord(displayName: "Alice"))
  }

  @Test("the picture revision travels as a string, is taken only in range, and an undo resets it")
  func avatarRevision() async throws {
    try await account.setAvatarRev(1_764_930_000_000)
    #expect(BackupPrefKeys.isCarriedString(BackupPrefKeys.avatarRev))
    #expect(try await store(preferences).read().strings["avatar_rev"] == "1764930000000")

    for archived in ["0", "-3", "9007199254740992", "1.5", "abc", ""] {
      try await store(preferences).write(BackupPrefs(strings: [BackupPrefKeys.avatarRev: archived]))
      #expect(try await account.get()?.avatarRev == 1_764_930_000_000, "\(archived)")
    }
    try await store(preferences).remove(keys: [BackupPrefKeys.avatarRev])
    #expect(try await account.get()?.avatarRev == 0)
    #expect(try await store(preferences).read().strings["avatar_rev"] == nil)
  }

  @Test("the name revision travels as a string, is taken only in range, and an undo resets it")
  func nameRevision() async throws {
    try await account.setNameRev(1_764_930_000_000)
    #expect(BackupPrefKeys.isCarriedString(BackupPrefKeys.nameRev))
    #expect(try await store(preferences).read().strings["name_rev"] == "1764930000000")

    for archived in ["0", "-3", "9007199254740992", "1.5", "abc", ""] {
      try await store(preferences).write(BackupPrefs(strings: [BackupPrefKeys.nameRev: archived]))
      #expect(try await account.get()?.nameRev == 1_764_930_000_000, "\(archived)")
    }
    try await store(preferences).write(
      BackupPrefs(strings: [BackupPrefKeys.nameRev: "9007199254740991"]))
    #expect(try await account.get()?.nameRev == 9_007_199_254_740_991)

    try await store(preferences).remove(keys: [BackupPrefKeys.nameRev])
    #expect(try await account.get()?.nameRev == 0)
    #expect(try await store(preferences).read().strings["name_rev"] == nil)
  }

  @Test("the marker starts clear, is set by set and cleared by clear, as Android's")
  func marker() throws {
    let expected = try fixture("restore_marker")
    let marker = UserRestoreMarker(preferences: preferences)

    #expect(try marker.isPending() == expected.optBoolean("initial", fallback: true))
    try marker.set()
    #expect(try marker.isPending() == expected.optBoolean("after_set", fallback: false))
    #expect(try preferences.getLong("restore_pending", defaultValue: -1) == 1)
    try marker.clear()
    #expect(try marker.isPending() == expected.optBoolean("after_clear", fallback: true))
    #expect(try preferences.getLong("restore_pending", defaultValue: -1) == 0)
    #expect(try expected.optJSONArray("writes")?.count == 2)
  }

  @Test("a flag that cannot be read throws, and the recovery counts it as pending")
  func unreadableMarkerIsPending() throws {
    try UserRestoreMarker(preferences: preferences).set()
    keychain.failReads = true
    // An instance that has not read the item yet has nothing in memory to answer from
    let marker = UserRestoreMarker(preferences: preferences)

    #expect(throws: (any Error).self) { try marker.isPending() }
    #expect(RestoreRecoveryImpl(importer: kit.importer(), marker: marker).isPending())
  }
}
