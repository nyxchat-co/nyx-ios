import NyxDomain
import NyxFoundation
import NyxPersistence

/// What a session's start finishes of the account's level: a change that was not carried through,
/// by a kill, a level that was not stored, a takeover that failed or a version that told nothing.
/// A linked device takes over the level it holds for its main device; the main device tells its own
/// when it has not told it. Nothing here brings a link up at Maximum, where what is queued waits for
/// a frame.
public struct AccountLevelCatchUp: Sendable {
  private let devices: DeviceStore
  private let level: @Sendable () -> PrivacyLevel
  private let takeOver: @Sendable (PrivacyLevel) async -> Void
  private let tell: @Sendable () async -> Void
  private let log = NyxLog(.persistence)

  public init(
    devices: DeviceStore, level: @escaping @Sendable () -> PrivacyLevel,
    takeOver: @escaping @Sendable (PrivacyLevel) async -> Void,
    tell: @escaping @Sendable () async -> Void
  ) {
    self.devices = devices
    self.level = level
    self.takeOver = takeOver
    self.tell = tell
  }

  public func run() async {
    do {
      let own = try await devices.ownDevices()
      if own.contains(where: \.main) {
        // The takeover compares under its own lock, and raises only
        if let index = try await devices.mainLevel(), PrivacyLevel.allCases.indices.contains(index)
        {
          await takeOver(PrivacyLevel.allCases[index])
        }
      } else if !own.isEmpty,
        try await devices.sentLevel() != PrivacyLevel.allCases.firstIndex(of: level())
      {
        await tell()
      }
    } catch {
      log.warning("The level of the account was not looked at: \(errorTypeName(error))")
    }
  }
}
