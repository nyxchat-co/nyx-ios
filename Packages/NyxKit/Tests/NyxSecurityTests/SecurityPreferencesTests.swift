import Foundation
import Security
import Testing

@testable import NyxSecurity

/// `SecurityPreferences`, the port of nyx-android's `SecurityPreferences`: the user's
/// acknowledgement of a device integrity warning, over one Keychain item.
struct SecurityPreferencesTests {
  private let keychain = InMemoryKeychainStore()

  private var preferences: SecurityPreferences { SecurityPreferences(keychain: keychain) }

  @Test("answers Android's default before anything is stored")
  func defaults() throws {
    #expect(try !preferences.hasUserAcknowledgedRisk())
  }

  @Test("stores the user's acknowledgement of the risk under Android's key, for every instance")
  func acknowledgedRisk() throws {
    try preferences.setUserAcknowledgedRisk(true)

    #expect(try SecurityPreferences(keychain: keychain).hasUserAcknowledgedRisk())
    let item = try #require(keychain.items["security_prefs"])
    let json = try #require(try JSONSerialization.jsonObject(with: item) as? [String: Any])
    #expect(json["user_acknowledged_risk"] as? Bool == true)
  }

  @Test("a failed read throws, never \"not acknowledged\"")
  func failedReadThrows() {
    keychain.fail(with: errSecInteractionNotAllowed)

    #expect(throws: KeychainError.self) { try preferences.hasUserAcknowledgedRisk() }
  }
}
