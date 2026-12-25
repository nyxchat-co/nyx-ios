/// Turns a new PIN into the record that is stored for it, and keeps the state of the key vault
/// the record stands for.
///
/// The key vault is the PIN's verifier. `protect(pin:)` makes it and loads its keys into the key
/// gate; the record it returns is a marker that says the vault is the verifier. `SecurityRepository`
/// checks the PIN against the vault at unlock and change-PIN; setup keeps the marker in the
/// onboarding store until onboarding completes.
public protocol PinProtector: Sendable {
  /// Makes the key vault for `pin`, opens the key gate with its keys, and returns the record to
  /// store for it. Runs off the main actor.
  ///
  /// - Throws: when the vault cannot be made, or `PinProtectorError.committedVault` when a vault that
  ///   finished setup is there; nothing is stored then.
  func protect(pin: String) async throws -> String

  /// Marks the vault as one that finished setup, so a later PIN setup never replaces it. Does
  /// nothing when there is no vault or it is marked already.
  ///
  /// - Throws: when the vault cannot be read or written.
  func commit() async throws

  /// Whether a vault file is there, committed or not.
  func hasVault() async -> Bool

  /// Whether a vault that finished setup is there. False when there is no vault.
  ///
  /// - Throws: when the vault file cannot be read, or is no vault this build knows.
  func hasCommittedVault() async throws -> Bool
}

/// Why `PinProtector.protect(pin:)` refused.
public enum PinProtectorError: Error, Sendable, Hashable {
  /// A vault that finished setup is there, and a committed vault is never replaced: a new PIN over
  /// it would orphan the keys of every message on the device.
  case committedVault
}
