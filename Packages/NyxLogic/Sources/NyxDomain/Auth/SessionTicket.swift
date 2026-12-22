/// The one-time ticket a parked session comes back with (`AuthenticationStateManager.park(closeAfter:)`):
/// the data keys, sealed under a key that lives only in this process's memory, so a return inside
/// the lock deadline reopens the session with no PIN while a suspended process holds no data key.
///
/// A ticket is redeemed at most once: `redeem()` gives it up whatever it finds. It never outlives
/// its process: the key it is sealed under dies with the process, and what a dead process left is
/// removed by the next `issue(_:)` or `discard()`.
///
/// Every iOS limit of the design is in `docs/parity.md` (IA2); the Keychain implementation is the
/// data layer's `KeychainSessionTicket`.
public protocol SessionTicket: Sendable {
  /// Seals `keys` into a new ticket in place of any held before. The caller keeps `keys` and wipes
  /// them.
  ///
  /// - Throws: when the ticket cannot be stored; nothing is held then.
  func issue(_ keys: UnwrappedKeys) throws

  /// Gives the ticket up and returns the keys sealed in it, which the caller owns: nil when no
  /// ticket is held, when what is stored is not the ticket this process sealed, or when the
  /// presence check refuses a return with no PIN.
  ///
  /// - Throws: when the Keychain refuses the read; the ticket is given up all the same.
  func redeem() async throws -> UnwrappedKeys?

  /// Gives the ticket up, if one is held, and removes what a process before this one left.
  func discard()
}
