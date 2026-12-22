/// Jailbreak detection, app integrity checks and the policy that decides what the app does about
/// their findings.
public protocol DeviceIntegrityRepository: Sendable {
  /// The result of every completed check, starting with the latest one (a clean `DeviceIntegrity`
  /// before the first check completes). A new check yields even when its findings equal the
  /// previous ones.
  ///
  /// Hot: each stream starts with the latest result and then yields every check, until the
  /// caller stops iterating.
  func observeDeviceIntegrity() -> AsyncStream<DeviceIntegrity>

  /// Runs jailbreak detection and the app integrity checks off the caller's thread and publishes
  /// the result through `observeDeviceIntegrity()` before returning. A call within the check
  /// interval of the previous check returns without checking again. Safe to call from the main
  /// actor.
  func checkDeviceIntegrity() async throws

  /// Whether the security policy lets the user keep using the app with the latest findings.
  ///
  /// Debug builds always allow it. Release builds allow `ThreatLevel.none` and `ThreatLevel.low`,
  /// allow `ThreatLevel.medium` once the user has acknowledged the risk (`acknowledgeRisk()`), and
  /// withhold it for `ThreatLevel.high` and `ThreatLevel.critical`.
  func isAppUsageAllowed() -> Bool

  /// Records that the user accepted the risk of running on this device. The acknowledgement is
  /// persisted, outlives the process and covers every later medium-level finding.
  ///
  /// - Throws: when the acknowledgement cannot be stored; the caller keeps the warning up then.
  func acknowledgeRisk() throws
}
