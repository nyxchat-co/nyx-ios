import Foundation
import NyxDomain
import NyxProtocol

/// The other devices of the account, as payments see them: one subscription, held by the main
/// device, covers them all (navia's `docs/protocol.md`, 7.7, `tokens`).
public protocol PayDevices: Sendable {
  /// Whether this device is the account's main device; an account of one device is its own main.
  func isMain() async -> Bool

  /// The ids of the linked devices of the account. Only the main device has any.
  func linked() async -> [String]

  /// Queues `items` for the linked device `deviceId` and sends them.
  func send(to deviceId: String, _ items: [SyncItem]) async
}

/// An account of one device.
public struct PayAlone: PayDevices {
  public init() {}

  public func isMain() async -> Bool { true }
  public func linked() async -> [String] { [] }
  public func send(to deviceId: String, _ items: [SyncItem]) async {}
}

/// How many tokens the main device has given each linked device for each month, kept in the
/// encrypted preferences so a restart does not give them again.
struct PayGiven: Sendable {
  private static let prefix = "pay_given_"

  private let preferences: any AutoDownloadPreferences

  init(preferences: any AutoDownloadPreferences) {
    self.preferences = preferences
  }

  func count(device: String, epoch: String) -> Int {
    ((try? preferences.getString(Self.prefix + device + "/" + epoch)) ?? nil).flatMap { Int($0) }
      ?? 0
  }

  func set(_ count: Int, device: String, epoch: String) {
    try? preferences.putString(Self.prefix + device + "/" + epoch, String(count))
  }
}
