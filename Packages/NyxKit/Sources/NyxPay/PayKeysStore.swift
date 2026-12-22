import Foundation
import NyxDomain

/// The signed keys document the app last accepted, and its version, in the encrypted preferences.
/// The version is the floor of every later document (`min_version`): a document with a lower one
/// is a rollback and is refused.
struct PayKeysStore: Sendable {
  struct Saved: Sendable, Equatable {
    let json: String
    let version: UInt64
  }

  static let keyDocument = "pay_keys_document"
  static let keyVersion = "pay_keys_version"

  private let preferences: any AutoDownloadPreferences

  init(preferences: any AutoDownloadPreferences) {
    self.preferences = preferences
  }

  /// The document and its version, or nil when none was saved.
  func saved() throws -> Saved? {
    guard let json = try preferences.getString(Self.keyDocument),
      let text = try preferences.getString(Self.keyVersion), let version = UInt64(text)
    else { return nil }
    return Saved(json: json, version: version)
  }

  /// The highest version accepted so far, 0 when none was.
  func minVersion() throws -> UInt64 {
    try saved()?.version ?? 0
  }

  /// Keeps `json` when `version` is not below the version already kept.
  func save(json: String, version: UInt64) throws {
    guard try version >= minVersion() else { return }
    try preferences.putString(Self.keyDocument, json)
    try preferences.putString(Self.keyVersion, String(version))
  }
}
