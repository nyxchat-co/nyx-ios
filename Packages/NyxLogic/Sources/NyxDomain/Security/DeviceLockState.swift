/// Whether this phone has a passcode: nyx-android's `DeviceLockState` (its secure lock screen, a
/// PIN, pattern or password the system asks for). Without one, whoever holds the phone is past the
/// system lock, and the keys the system keeps for Nyx are not behind anything. A warning, never a
/// block.
///
/// Synchronous on purpose: a read of the system's state at the time, as Android's.
public protocol DeviceLockState: Sendable {
  /// True when the phone has a passcode; also true when the system cannot say, so a failed read
  /// never raises a warning the user cannot clear.
  func hasSecureLockScreen() -> Bool
}
