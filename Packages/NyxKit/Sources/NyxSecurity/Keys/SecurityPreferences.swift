import NyxDomain
import NyxFoundation
import Security
import os

/// The device integrity findings the user has accepted: the port of nyx-android's
/// `data/local/preferences/SecurityPreferences.kt` (the EncryptedSharedPreferences file
/// `security_prefs`), with its keys.
///
/// The value sits in one Keychain item, the JSON object of every key: the account `security_prefs`
/// of the service `keychainService`, which every instance reads and changes, as every Android
/// `SecurityPreferences` shares the one file. The values last read are kept in memory and answer
/// while the device is locked, and each change is written before this returns.
///
/// A tool inside the app and a debugger are never written: their acknowledgement is held in memory,
/// for the life of the process, so the next start asks again. The item goes with a reinstall
/// (`InstallReset`), and an erase of the phone also calls `forgetAccepted()`.
public final class SecurityPreferences: Sendable {
  public static let keychainService = "com.nyx.nyxchat.security_prefs"

  /// The account of the item: the Android file's name.
  public static let account = "security_prefs"

  enum Key {
    static let acknowledgedFindings = "acknowledged_findings"
    /// One yes for everything, which does not say what it answered.
    static let legacyAcknowledgedRisk = "user_acknowledged_risk"
  }

  private static let separator: Character = ","

  private let file: KeychainPreferenceFile
  private let log: NyxLog
  private let acceptedThisRun = OSAllocatedUnfairLock(
    initialState: Set<DeviceIntegrity.Finding>())
  private let readRefused = OSAllocatedUnfairLock(initialState: false)

  /// The preferences in the Keychain's `keychainService` of `accessGroup`.
  public convenience init(accessGroup: String) {
    self.init(keychain: KeychainStore(service: Self.keychainService, accessGroup: accessGroup))
  }

  /// The preferences in `keychain`.
  public init(keychain: any KeychainStoring, log: NyxLog = NyxLog(.lock)) {
    file = KeychainPreferenceFile(keychain: keychain, account: Self.account)
    self.log = log
  }

  /// The findings accepted in this run or stored by an earlier one. A store that cannot be read
  /// gives none of an earlier run.
  public func acknowledgedFindings() -> Set<DeviceIntegrity.Finding> {
    acceptedThisRun.withLock { $0 }.union(storedFindings())
  }

  private func storedFindings() -> Set<DeviceIntegrity.Finding> {
    do {
      if try file.value(Key.legacyAcknowledgedRisk) != nil {
        try? file.edit { $0[Key.legacyAcknowledgedRisk] = nil }
      }
      let names = Self.names(in: try file.value(Key.acknowledgedFindings))
      return Set(
        DeviceIntegrity.Finding.allCases.filter {
          Self.storedName(of: $0).map(names.contains) ?? false
        })
    } catch {
      if (error as? KeychainError)?.status == errSecInteractionNotAllowed {
        readRefused.withLock { $0 = true }
      }
      log.warning("The acknowledgements were not read: \(errorTypeName(error))")
      return []
    }
  }

  /// - Throws: `KeychainError` when the acknowledgement cannot be stored.
  public func acknowledge(_ finding: DeviceIntegrity.Finding) throws {
    guard let name = Self.storedName(of: finding) else {
      acceptedThisRun.withLock { _ = $0.insert(finding) }
      return
    }
    try file.edit { values in
      var names = Self.names(in: values[Key.acknowledgedFindings])
      names.insert(name)
      values[Key.acknowledgedFindings] = .string(
        names.sorted().joined(separator: String(Self.separator)))
    }
  }

  /// Whether the device's lock has refused a read since the last call: what was accepted before was
  /// unknown to whoever asked then.
  public func takeRefusedRead() -> Bool {
    readRefused.withLock { refused in
      defer { refused = false }
      return refused
    }
  }

  /// Drops what is accepted in memory, this run's and the copy of the item, for an erase the
  /// process outlives.
  public func forgetAccepted() {
    acceptedThisRun.withLock { $0 = [] }
    file.forgetCached()
  }

  private static func names(in value: PreferenceValue?) -> Set<String> {
    Set(value?.string?.split(separator: separator).map(String.init) ?? [])
  }

  // Written to the Keychain, so these do not follow a rename of the enum. A tool or a debugger has
  // no name: it is never stored.
  private static func storedName(of finding: DeviceIntegrity.Finding) -> String? {
    switch finding {
    case .rooted: "rooted"
    case .appChanged: "app_changed"
    case .unknownSource: "unknown_source"
    case .testBuild: "test_build"
    case .emulator: "emulator"
    case .injectedTool, .debugger: nil
    }
  }
}
