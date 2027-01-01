import Foundation
import NyxDomain
import NyxPersistence
import NyxProtocol
import NyxSecurity

/// The settings of the `0x04` record, as three typed maps over the keys of `BackupPrefKeys`.
struct BackupPrefs: Sendable, Equatable {
  var strings: [String: String] = [:]
  var longs: [String: Int64] = [:]
  var bools: [String: Bool] = [:]
}

/// The settings an archive carries, and nothing else: an archive is not trusted to name a key, so
/// the importer keeps only these (PIN, setup flag, attempt counters and the like never travel).
///
/// A key is carried by its code units, as Kotlin compares `String`s, where Swift's `==` takes
/// canonically equivalent text for the same.
enum BackupPrefKeys {
  static let displayName = "display_name"
  static let avatar = "avatar"
  /// The revision of the display name, which a peer holds the name under.
  static let nameRev = "name_rev"
  /// The revision of our picture, which a peer holds it under.
  static let avatarRev = "avatar_rev"
  static let language = "language_code"
  static let mediatorDid = "my_did_for_mediator"
  static let playbackSpeed = "voice_playback_speed"
  static let linkPreviews = "link_previews_enabled"
  static let incognitoKeyboard = "incognito_keyboard_enabled"
  static let autoDownloadPrefix = "auto_download_rule_"
  static let lockTimeoutMs = "app_lock_timeout_ms"
  static let biometrics = "biometrics_enabled"
  static let themeMode = ThemeModeStore.key
  static let newChatTimer = NewChatTimerStore.key
  /// The privacy level, as `standard`, `medium` or `maximum`.
  static let privacyLevel = "privacy_level"

  /// The carried strings that the app keeps in the `account` table, behind the data keys, not in
  /// the Keychain's preferences.
  static let accountStrings = [displayName, avatar, nameRev, avatarRev, mediatorDid]

  static let strings =
    accountStrings + [
      language, playbackSpeed, linkPreviews, incognitoKeyboard, themeMode, newChatTimer,
      privacyLevel,
    ]

  /// What the setup of a device asks for, so a link leaves the answer given there as it is.
  static let askedInSetup = [language, themeMode]

  static func isCarriedString(_ key: String) -> Bool {
    strings.contains { same($0, key) }
      || Array(key.utf8).starts(with: Array(autoDownloadPrefix.utf8))
  }

  static func isCarriedLong(_ key: String) -> Bool { same(key, lockTimeoutMs) }

  static func isCarriedBool(_ key: String) -> Bool { same(key, biometrics) }

  /// Whether `key` is `name`, code unit for code unit.
  static func same(_ key: String, _ name: String) -> Bool {
    key.utf8.elementsEqual(name.utf8)
  }

  /// `prefs` cut down to the carried keys.
  static func filter(_ prefs: BackupPrefs) -> BackupPrefs {
    BackupPrefs(
      strings: prefs.strings.filter { isCarriedString($0.key) },
      longs: prefs.longs.filter { isCarriedLong($0.key) },
      bools: prefs.bools.filter { isCarriedBool($0.key) })
  }
}

/// Where the carried settings are read from and written to: the port of `BackupPrefsStore`.
protocol BackupPrefsStore: Sendable {
  func read() async throws -> BackupPrefs

  /// Writes `prefs`, except the display name and avatar, which the restore saves with the profile.
  /// Never the PIN and never the setup flag.
  func write(_ prefs: BackupPrefs) async throws

  /// Removes the values `write` stored under `keys`, whatever their type.
  func remove(keys: [String]) async throws
}

/// The store over the app's encrypted preferences and its account table: `UserBackupPrefsStore`.
/// The display name, avatar and mediator DID are the account's, so reading and writing them needs
/// the data keys open, as a backup and a restore have them.
struct UserBackupPrefsStore: BackupPrefsStore {
  private let preferences: SecurePreferences
  private let account: AccountStore
  /// The palette choice is applied through its store, which the screens follow.
  private let themeMode: ThemeModeStore
  /// The level is applied through the app's route store, which the network follows.
  private let level: any PrivacyLevelHolder
  /// Every raise of a chosen level goes through it (`SetPrivacyLevelUseCase.raising`).
  private let raisingLevel: @Sendable (@Sendable () -> Void) async -> Void

  init(
    preferences: SecurePreferences, account: AccountStore, themeMode: ThemeModeStore,
    level: any PrivacyLevelHolder,
    raisingLevel: @escaping @Sendable (@Sendable () -> Void) async -> Void
  ) {
    self.raisingLevel = raisingLevel
    self.preferences = preferences
    self.account = account
    self.themeMode = themeMode
    self.level = level
  }

  func read() async throws -> BackupPrefs {
    var strings: [String: String] = [:]
    for key in BackupPrefKeys.strings where !BackupPrefKeys.accountStrings.contains(key) {
      if BackupPrefKeys.same(key, BackupPrefKeys.privacyLevel) {
        strings[key] = level.privacyLevel.backupName
      } else if let value = try preferences.getString(key) {
        strings[key] = value
      }
    }
    if let row = try await account.get() {
      strings[BackupPrefKeys.displayName] = row.displayName
      strings[BackupPrefKeys.avatar] = row.avatar
      if row.nameRev > 0 { strings[BackupPrefKeys.nameRev] = String(row.nameRev) }
      if row.avatarRev > 0 { strings[BackupPrefKeys.avatarRev] = String(row.avatarRev) }
      strings[BackupPrefKeys.mediatorDid] = row.mediatorDid
    }
    for (key, value) in try preferences.getStringsWithPrefix(BackupPrefKeys.autoDownloadPrefix) {
      strings[key] = value
    }
    let timeout = try preferences.getAppLockTimeoutMs(defaultValue: -1)
    return BackupPrefs(
      strings: strings,
      longs: timeout >= 0 ? [BackupPrefKeys.lockTimeoutMs: timeout] : [:],
      bools: [BackupPrefKeys.biometrics: try preferences.getBiometricsEnabled()])
  }

  func write(_ prefs: BackupPrefs) async throws {
    for (key, value) in prefs.strings {
      if BackupPrefKeys.same(key, BackupPrefKeys.displayName)
        || BackupPrefKeys.same(key, BackupPrefKeys.avatar)
      {
        continue
      }
      if BackupPrefKeys.same(key, BackupPrefKeys.mediatorDid) {
        try await account.setMediatorDid(value)
      } else if BackupPrefKeys.same(key, BackupPrefKeys.nameRev) {
        // An archive is not trusted to name a revision: one that is not in range leaves it as it is
        if let rev = Int64(value), (1...ProfileCodec.maxRev).contains(rev) {
          try await account.setNameRev(rev)
        }
      } else if BackupPrefKeys.same(key, BackupPrefKeys.avatarRev) {
        if let rev = Int64(value), (1...ProfileCodec.maxRev).contains(rev) {
          try await account.setAvatarRev(rev)
        }
      } else if BackupPrefKeys.same(key, BackupPrefKeys.language) {
        try preferences.saveLanguageCode(value)
      } else if BackupPrefKeys.same(key, BackupPrefKeys.themeMode) {
        // An archive is not trusted to name a mode: one that is not ours leaves the choice as it is
        if let mode = ThemeMode(name: value) { try themeMode.set(mode) }
      } else if BackupPrefKeys.same(key, BackupPrefKeys.privacyLevel) {
        // A phone with no choice takes the archive's as its first; after that a file only raises
        // the level. A name that is none of ours reads as Maximum.
        let archived = PrivacyLevel(backupName: value) ?? .maximum
        if !level.isLevelChosen {
          level.chooseInitialLevel(archived)
        } else if archived > level.privacyLevel {
          await raisingLevel { [level] in level.setLevel(archived) }
        }
      } else {
        try preferences.saveString(key, value)
      }
    }
    if let timeout = prefs.longs[BackupPrefKeys.lockTimeoutMs] {
      try preferences.saveAppLockTimeoutMs(timeout)
    }
    if let biometrics = prefs.bools[BackupPrefKeys.biometrics] {
      try preferences.saveBiometricsEnabled(biometrics)
    }
  }

  /// Every key `write` stores is the preferences' own key of the same name, the mediator DID and
  /// the name revision excepted: those are columns of the account.
  func remove(keys: [String]) async throws {
    for key in keys {
      if BackupPrefKeys.same(key, BackupPrefKeys.mediatorDid) {
        try await account.setMediatorDid(nil)
      } else if BackupPrefKeys.same(key, BackupPrefKeys.nameRev) {
        try await account.setNameRev(0)
      } else if BackupPrefKeys.same(key, BackupPrefKeys.avatarRev) {
        try await account.setAvatarRev(0)
      } else {
        try preferences.removeValue(forKey: key)
      }
    }
    if keys.contains(where: { BackupPrefKeys.same($0, BackupPrefKeys.themeMode) }) {
      themeMode.reset()
    }
  }
}
