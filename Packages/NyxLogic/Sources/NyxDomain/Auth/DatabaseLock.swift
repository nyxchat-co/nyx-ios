/// The chats on this phone are in a database this build has no way to read, such as a newer build's.
/// They are left as they are, for a build that can.
public struct ChatsUnreadableError: Error, Equatable {
  public init() {}
}

/// Lets the session open the encrypted database at a PIN and take the SQLCipher passphrase out of
/// the database layer when it locks.
/// `AuthenticationStateManager` calls it. The data layer's database handle is the one
/// implementation.
public protocol DatabaseLock: Sendable {
  /// Opens the database with the key gate's passphrase, when it is not open. Idempotent. Runs off
  /// the main actor.
  ///
  /// - Throws: `KeyGateClosedError` while the gate is closed; `ChatsUnreadableError` when this
  ///   build cannot read the database; otherwise what opening throws.
  func openForSession() async throws

  /// Ends every observation without an error, waits a bounded time for the transactions that are
  /// running, closes the connections and wipes the passphrase the database kept. Every access
  /// afterwards fails with the database's `closed` error until the next `openForSession()`. Never
  /// throws, and wipes the passphrase whatever an earlier step did. Idempotent.
  func closeForLock() async
}
