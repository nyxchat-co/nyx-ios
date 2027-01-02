import Foundation
import NyxFoundation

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

/// The phone's storage took no write: it is full, or the disk reported an error.
public struct StorageUnavailableError: Error, Equatable {
  public init() {}
}

/// Another connection held the database: nothing was read or written, and it passes.
public struct DatabaseBusyError: Error, Equatable {
  public init() {}
}

/// An error of a database that refuses its access: the lock's close, damage, a full disk, or
/// another connection that holds it.
public protocol DatabaseRefusal: Error {
  /// Whether the refusal says nothing about the message that met it, so it is tried again.
  var refusesSession: Bool { get }
  /// Whether a page of the file failed its check. The pages that are intact still read.
  var isDamage: Bool { get }
}

extension ChatsUnreadableError: DatabaseRefusal {
  public var refusesSession: Bool { true }
  public var isDamage: Bool { false }
}

extension ChatsDamagedError: DatabaseRefusal {
  public var refusesSession: Bool { true }
  public var isDamage: Bool { true }
}

extension StorageUnavailableError: DatabaseRefusal {
  public var refusesSession: Bool { true }
  public var isDamage: Bool { false }
}

extension DatabaseBusyError: DatabaseRefusal {
  public var refusesSession: Bool { true }
  public var isDamage: Bool { false }
}

/// The database refusal that `error` is or wraps: an `AppError` carries the failure it was made
/// from as its cause, and so does an error that wraps an `AppError`. A file that found no space is
/// `StorageUnavailableError` too.
public func databaseRefusal(in error: any Error) -> (any DatabaseRefusal)? {
  var current: (any Error)? = error
  for _ in 0..<8 {
    guard let candidate = current else { return nil }
    if let refusal = candidate as? any DatabaseRefusal, refusal.refusesSession { return refusal }
    if isOutOfSpace(candidate) { return StorageUnavailableError() }
    current = (candidate as? AppError)?.cause
  }
  return nil
}

private func isOutOfSpace(_ error: any Error) -> Bool {
  switch error {
  case let error as CocoaError: error.code == .fileWriteOutOfSpace
  case let error as POSIXError: error.code == .ENOSPC || error.code == .EDQUOT
  default: false
  }
}

/// Lets the session open the encrypted database at a PIN and take the SQLCipher passphrase out of
/// the database layer when it locks.
/// `AuthenticationStateManager` calls it. The data layer's database handle is the one
/// implementation.
public protocol DatabaseLock: Sendable {
  /// Opens the database with the key gate's passphrase, when it is not open. Idempotent. Runs off
  /// the main actor.
  ///
  /// A query that later meets a damaged page fails with `ChatsDamagedError`, and the session goes
  /// on with what is intact.
  ///
  /// `mustExist` is true for a phone that was set up: a file that is missing or empty is then
  /// damage, not a new database, so the chats are never replaced by an empty app. A new
  /// installation, a restore and a transfer create theirs.
  ///
  /// - Throws: `KeyGateClosedError` while the gate is closed; `ChatsUnreadableError` when this
  ///   build cannot read the database, which a newer one wrote; `ChatsDamagedError` when the file is
  ///   damaged; otherwise what opening throws.
  func openForSession(mustExist: Bool) async throws

  /// Ends every observation without an error, waits a bounded time for the transactions that are
  /// running, closes the connections and wipes the passphrase the database kept. Every access
  /// afterwards fails with the database's `closed` error until the next `openForSession()`. Never
  /// throws, and wipes the passphrase whatever an earlier step did. Idempotent.
  func closeForLock() async
}
