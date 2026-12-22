/// Whether the composer of an ordinary chat, a direct or a group one, blocks the keyboards of
/// other apps and does not autocorrect: nyx-android's `IncognitoKeyboardSettingRepository`, whose
/// composer asks the keyboard not to learn from what is typed, which iOS cannot ask. One setting
/// for the whole app, off by default. A whistle composer does both always, whatever this says.
///
/// Synchronous on purpose, as the other preference-backed settings are: a single flag read when a
/// chat opens and written from a tap. Both throw, as the secure preferences under it do.
public protocol IncognitoKeyboardSettingRepository: Sendable {
  /// Whether an ordinary chat's composer is incognito; false until the user turns it on.
  func isEnabled() throws -> Bool

  func setEnabled(_ enabled: Bool) throws
}

/// Whether an ordinary chat's composer is incognito; off until the user turns it on: nyx-android's
/// `GetIncognitoKeyboardEnabledUseCase`.
public struct GetIncognitoKeyboardEnabledUseCase: NoParamsSyncUseCase {
  private let repository: any IncognitoKeyboardSettingRepository

  public init(repository: any IncognitoKeyboardSettingRepository) {
    self.repository = repository
  }

  public func callAsFunction() throws -> Bool { try repository.isEnabled() }
}

/// Turns the incognito keyboard of ordinary chats on or off: nyx-android's
/// `SetIncognitoKeyboardEnabledUseCase`.
public struct SetIncognitoKeyboardEnabledUseCase: SyncUseCase {
  private let repository: any IncognitoKeyboardSettingRepository

  public init(repository: any IncognitoKeyboardSettingRepository) {
    self.repository = repository
  }

  public func callAsFunction(_ enabled: Bool) throws {
    try repository.setEnabled(enabled)
  }
}
