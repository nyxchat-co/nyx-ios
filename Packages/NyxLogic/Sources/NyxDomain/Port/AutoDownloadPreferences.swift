/// Where the automatic downloads keep their settings and their daily counts
/// (`docs/protocols/attachments.md`, "On the device"): strings by key. nyx-android's
/// `data/local/preferences/AutoDownloadPreferences.kt`, a port, so the tests keep it in memory.
///
/// A port of the domain so the data layer's settings repository and the transfer layer's daily
/// counts take the same store, as Android's data module does, though NyxAttachments does not import
/// NyxData. NyxData's `UserAutoDownloadPreferences` implements it.
public protocol AutoDownloadPreferences: Sendable {
  /// The value stored under `key`, or nil when there is none.
  ///
  /// - Throws: when the store cannot be read; never nil in place of a value it holds.
  func getString(_ key: String) throws -> String?

  /// Stores `value` under `key`.
  ///
  /// - Throws: when the store refuses the write; nothing changes then.
  func putString(_ key: String, _ value: String) throws

  /// Stores every value in one write: all of them or none.
  ///
  /// - Throws: when the store refuses the write; nothing changes then.
  func putStrings(_ values: [String: String]) throws
}
