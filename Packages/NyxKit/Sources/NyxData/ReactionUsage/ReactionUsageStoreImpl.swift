import Foundation
import NyxDomain

/// The usage of reaction emoji in the encrypted user preferences, which a logout or a device wipe
/// clears with the rest.
///
/// One key, `reaction_usage`, holding a JSON array of `{"emoji", "score", "updatedAtMs"}`. A value
/// that does not decode reads as no history.
public struct ReactionUsageStoreImpl: ReactionUsageStore {
  static let key = "reaction_usage"

  private let preferences: any AutoDownloadPreferences

  public init(preferences: any AutoDownloadPreferences) {
    self.preferences = preferences
  }

  public func load() throws -> [ReactionUsage] {
    guard let stored = try preferences.getString(Self.key) else { return [] }
    return (try? JSONDecoder().decode([ReactionUsage].self, from: Data(stored.utf8))) ?? []
  }

  public func save(_ usage: [ReactionUsage]) throws {
    let data = try JSONEncoder().encode(usage)
    try preferences.putString(Self.key, String(decoding: data, as: UTF8.self))
  }
}
