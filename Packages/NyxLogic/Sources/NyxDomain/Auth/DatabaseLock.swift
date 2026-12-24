/// The chats on this phone are in a database this build has no way to read, such as a newer build's.
/// They are left as they are, for a build that can.
public struct ChatsUnreadableError: Error, Equatable {
  public init() {}
}

/// The database file with the chats on this phone is damaged. It is left as it is: what a page
/// that fails its check held is lost, and the pages that are intact may still read at the next PIN.
public struct ChatsDamagedError: Error, Equatable {
  public init() {}
}

/// An error of a database that refuses its access, and so ends the session as the lock does.
public protocol DatabaseRefusal: Error {
  var refusesSession: Bool { get }
}

extension ChatsUnreadableError: DatabaseRefusal {
  public var refusesSession: Bool { true }
}

extension ChatsDamagedError: DatabaseRefusal {
  public var refusesSession: Bool { true }
}

/// Lets the session open the encrypted database at a PIN and take the SQLCipher passphrase out of
/// the database layer when it locks.
/// `AuthenticationStateManager` calls it. The data layer's database handle is the one
/// implementation.
public protocol DatabaseLock: Sendable {
  /// Opens the database with the key gate's passphrase, when it is not open. Idempotent. Runs off
  /// the main actor.
  ///
  /// `mustExist` is true for a phone that was set up: a file that is missing or empty is then
  /// damage, not a new database, so the chats are never replaced by an empty app. A new
  /// installation, a restore and a transfer create theirs.
  ///
  /// `onDamaged` is called once, on any thread, when a later query finds the open database damaged;
  /// every query after that fails as the lock's does, until the database is closed and opened
  /// again.
  ///
  /// - Throws: `KeyGateClosedError` while the gate is closed; `ChatsUnreadableError` when this
  ///   build cannot read the database, which a newer one wrote; `ChatsDamagedError` when the file is
  ///   damaged; otherwise what opening throws.
  func openForSession(mustExist: Bool, onDamaged: @escaping @Sendable () -> Void) async throws

  /// Ends every observation without an error, waits a bounded time for the transactions that are
  /// running, closes the connections and wipes the passphrase the database kept. Every access
  /// afterwards fails with the database's `closed` error until the next `openForSession()`. Never
  /// throws, and wipes the passphrase whatever an earlier step did. Idempotent.
  func closeForLock() async
}
