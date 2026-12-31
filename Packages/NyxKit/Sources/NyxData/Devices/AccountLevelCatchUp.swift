import NyxDomain
import NyxFoundation
import NyxPersistence

/// What a session's start finishes of the account's level: a change that was not carried through,
/// by a kill, a level that was not stored, a takeover that failed or a version that told nothing.
/// A linked device takes over the level it holds for its main device; the main device takes over a
/// linked device's raise it could not take, and tells its own level when it has not told it. Nothing here brings a link up at Maximum, where what is queued waits for
/// a frame.
public struct AccountLevelCatchUp: Sendable {
  private let devices: DeviceStore
  private let level: @Sendable () -> PrivacyLevel
  private let takeOver: @Sendable (PrivacyLevel) async -> PrivacyLevelResult
  private let tell: @Sendable () async -> Void
  private let log = NyxLog(.persistence)

  public init(
    devices: DeviceStore, level: @escaping @Sendable () -> PrivacyLevel,
    takeOver: @escaping @Sendable (PrivacyLevel) async -> PrivacyLevelResult,
    tell: @escaping @Sendable () async -> Void
  ) {
    self.devices = devices
    self.level = level
    self.takeOver = takeOver
    self.tell = tell
  }

  /// Takes over a linked device's raise this main device could not take. It is kept until a change
  /// made here has it in force and stored: one in force already may hold for this run of the app
  /// only.
  private func takeUntaken() async throws {
    guard let index = try await devices.untakenLevel(),
      PrivacyLevel.allCases.indices.contains(index), PrivacyLevel.allCases[index] > level()
    else { return }
    if await takeOver(PrivacyLevel.allCases[index]) == .applied {
      try await devices.forgetUntakenLevel()
    }
  }

  public func run() async {
    do {
      let own = try await devices.ownDevices()
      if own.contains(where: \.main) {
        // The takeover compares under its own lock, and raises only
        if let index = try await devices.mainLevel(), PrivacyLevel.allCases.indices.contains(index)
        {
          _ = await takeOver(PrivacyLevel.allCases[index])
        }
      } else if !own.isEmpty {
        try await takeUntaken()
        if try await devices.sentLevel() != PrivacyLevel.allCases.firstIndex(of: level()) {
          await tell()
        }
      }
    } catch {
      log.warning("The level of the account was not looked at: \(errorTypeName(error))")
    }
  }
}
