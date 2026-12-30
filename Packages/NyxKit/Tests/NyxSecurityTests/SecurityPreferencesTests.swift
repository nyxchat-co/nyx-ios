import Foundation
import NyxDomain
import Security
import Testing

@testable import NyxSecurity

/// `SecurityPreferences`, the port of nyx-android's `SecurityPreferences`: the device integrity
/// findings the user accepted, over one Keychain item.
struct SecurityPreferencesTests {
  private let keychain = InMemoryKeychainStore()

  private var preferences: SecurityPreferences { SecurityPreferences(keychain: keychain) }

  @Test("the stored names are fixed, under Android's key, for every instance")
  func storedNames() throws {
    #expect(preferences.acknowledgedFindings().isEmpty)

    for finding in DeviceIntegrity.Finding.allCases {
      try preferences.acknowledge(finding)
    }

    let stored = try storedValues()["acknowledged_findings"] as? String
    #expect(
      stored?.split(separator: ",").sorted() == [
        "app_changed", "emulator", "rooted", "test_build", "unknown_source",
      ])
  }

  @Test("a tool or a debugger is asked about again at the next start, a jailbroken phone is not")
  func nextStart() throws {
    let running = preferences

    for finding in DeviceIntegrity.Finding.allCases {
      try running.acknowledge(finding)
    }

    #expect(running.acknowledgedFindings() == Set(DeviceIntegrity.Finding.allCases))
    #expect(
      preferences.acknowledgedFindings()
        == [.rooted, .appChanged, .unknownSource, .testBuild, .emulator])

    running.forgetAccepted()
    #expect(!running.acknowledgedFindings().contains(.debugger))
  }

  @Test("a name that is not known is ignored")
  func unknownName() throws {
    try keychain.write(
      Data(
        #"{"acknowledged_findings":"rooted,injected_tool,debugger,from_a_newer_version"}"#.utf8),
      account: "security_prefs")

    #expect(preferences.acknowledgedFindings() == [.rooted])
  }

  @Test("the old yes to everything accepts nothing and is removed")
  func legacyYes() throws {
    try keychain.write(
      Data(#"{"user_acknowledged_risk":true}"#.utf8), account: "security_prefs")

    #expect(preferences.acknowledgedFindings().isEmpty)
    #expect(try storedValues()["user_acknowledged_risk"] == nil)
  }

  @Test("a store that cannot be read accepts nothing from an earlier run")
  func unreadable() throws {
    try preferences.acknowledge(.rooted)
    keychain.fail(with: errSecInteractionNotAllowed)

    // A new instance, which holds nothing in memory, as after a restart
    #expect(preferences.acknowledgedFindings().isEmpty)
    #expect(throws: KeychainError.self) { try preferences.acknowledge(.testBuild) }
  }

  @Test("a read the lock refused is told once, apart from an empty store and another failure")
  func refusedRead() {
    let empty = preferences
    #expect(empty.acknowledgedFindings().isEmpty)
    #expect(!empty.takeRefusedRead())

    let failing = preferences
    keychain.fail(with: errSecMissingEntitlement)
    #expect(failing.acknowledgedFindings().isEmpty)
    #expect(!failing.takeRefusedRead())

    keychain.fail(with: errSecInteractionNotAllowed)
    #expect(failing.acknowledgedFindings().isEmpty)
    #expect(failing.takeRefusedRead())
    #expect(!failing.takeRefusedRead())
  }

  @Test("after an erase nothing accepted answers, not the copy in memory either")
  func forgotten() throws {
    let running = preferences
    try running.acknowledge(.rooted)
    try running.acknowledge(.debugger)
    try keychain.delete(account: "security_prefs")

    running.forgetAccepted()
    keychain.fail(with: errSecInteractionNotAllowed)

    #expect(running.acknowledgedFindings().isEmpty)
  }

  private func storedValues() throws -> [String: Any] {
    let item = keychain.items["security_prefs"] ?? Data()
    return try JSONSerialization.jsonObject(with: item) as? [String: Any] ?? [:]
  }
}
