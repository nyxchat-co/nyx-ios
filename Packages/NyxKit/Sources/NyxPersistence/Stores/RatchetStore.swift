import Foundation
import GRDB

/// The ratchet tables (`ratchet_accounts`, `ratchet_sessions`, `ratchet_peers`): nyx-android's
/// `RatchetDao`, one method per DAO method, with its SQL.
///
/// Every read-modify-write on a blob (encrypt, decrypt, a new account after `bundle`) runs inside
/// one transaction of `RatchetService`, so a returned blob is stored before anything leaves or any
/// handler runs.
public struct RatchetStore: Sendable {
  private let database: NyxDatabase

  public init(database: NyxDatabase) {
    self.database = database
  }

  // MARK: - Accounts

  public func getAccount(_ ourDid: String) async throws -> RatchetAccountRecord? {
    try await database.read { db in
      try RatchetAccountRecord.fetchOne(
        db, sql: "SELECT * FROM ratchet_accounts WHERE our_did = :ourDid",
        arguments: ["ourDid": ourDid])
    }
  }

  /// Writes `account`, replacing the one of its DID.
  public func putAccount(_ account: RatchetAccountRecord) async throws {
    try await database.write { db in try account.insert(db, onConflict: .replace) }
  }

  @discardableResult
  public func deleteAccount(_ ourDid: String) async throws -> Int {
    try await execute(
      "DELETE FROM ratchet_accounts WHERE our_did = :ourDid", ["ourDid": ourDid])
  }

  // MARK: - Sessions

  /// The sessions of the pair, the one that most recently decrypted something first, then the
  /// newest.
  public func sessionsOf(ourDid: String, peerDid: String) async throws -> [RatchetSessionRecord] {
    try await database.read { db in
      try RatchetSessionRecord.fetchAll(
        db,
        sql: """
          SELECT * FROM ratchet_sessions WHERE our_did = :ourDid AND peer_did = :peerDid \
          ORDER BY last_rx_at DESC, created_at DESC
          """,
        arguments: ["ourDid": ourDid, "peerDid": peerDid])
    }
  }

  /// Whether a frame or an `init` of `peerDid` to `ourDid` was ever taken. A session made only to
  /// send says nothing, and one renewed by their own `init` has opened nothing yet.
  public func heardFrom(ourDid: String, peerDid: String) async throws -> Bool {
    try await database.read { db in
      try Bool.fetchOne(
        db,
        sql: """
          SELECT EXISTS(SELECT 1 FROM ratchet_sessions WHERE our_did = :ourDid \
          AND peer_did = :peerDid AND last_rx_at > 0) OR EXISTS(SELECT 1 FROM ratchet_peers \
          WHERE our_did = :ourDid AND peer_did = :peerDid AND last_init_time > 0)
          """,
        arguments: ["ourDid": ourDid, "peerDid": peerDid]) ?? false
    }
  }

  public func sessionCount(ourDid: String, peerDid: String) async throws -> Int {
    try await database.read { db in
      try Int.fetchOne(
        db,
        sql:
          "SELECT COUNT(*) FROM ratchet_sessions WHERE our_did = :ourDid AND peer_did = :peerDid",
        arguments: ["ourDid": ourDid, "peerDid": peerDid]) ?? 0
    }
  }

  /// Writes `session`, replacing the one with its id.
  public func putSession(_ session: RatchetSessionRecord) async throws {
    try await database.write { db in try session.insert(db, onConflict: .replace) }
  }

  @discardableResult
  public func updateSession(sessionId: String, session: Data) async throws -> Int {
    try await execute(
      "UPDATE ratchet_sessions SET session = :session WHERE session_id = :sessionId",
      ["session": session, "sessionId": sessionId])
  }

  @discardableResult
  public func updateSessionAfterReceive(sessionId: String, session: Data, lastRxAt: Int64)
    async throws -> Int
  {
    try await execute(
      """
      UPDATE ratchet_sessions SET session = :session, last_rx_at = :lastRxAt \
      WHERE session_id = :sessionId
      """,
      ["session": session, "lastRxAt": lastRxAt, "sessionId": sessionId])
  }

  @discardableResult
  public func deleteSessionsOf(ourDid: String, peerDid: String) async throws -> Int {
    try await execute(
      "DELETE FROM ratchet_sessions WHERE our_did = :ourDid AND peer_did = :peerDid",
      ["ourDid": ourDid, "peerDid": peerDid])
  }

  /// The oldest sessions of a pair beyond `keep`, so the pair holds at most `keep` after a new
  /// one.
  @discardableResult
  public func trimSessions(ourDid: String, peerDid: String, keep: Int) async throws -> Int {
    try await execute(
      """
      DELETE FROM ratchet_sessions WHERE session_id IN (\
      SELECT session_id FROM ratchet_sessions WHERE our_did = :ourDid AND peer_did = :peerDid \
      ORDER BY last_rx_at DESC, created_at DESC LIMIT -1 OFFSET :keep)
      """,
      ["ourDid": ourDid, "peerDid": peerDid, "keep": keep])
  }

  @discardableResult
  public func deleteSessionsOfDid(_ ourDid: String) async throws -> Int {
    try await execute(
      "DELETE FROM ratchet_sessions WHERE our_did = :ourDid", ["ourDid": ourDid])
  }

  // MARK: - Peers

  public func getPeer(ourDid: String, peerDid: String) async throws -> RatchetPeerRecord? {
    try await database.read { db in
      try RatchetPeerRecord.fetchOne(
        db,
        sql: "SELECT * FROM ratchet_peers WHERE our_did = :ourDid AND peer_did = :peerDid",
        arguments: ["ourDid": ourDid, "peerDid": peerDid])
    }
  }

  /// Writes `peer`, replacing the one of its pair.
  public func putPeer(_ peer: RatchetPeerRecord) async throws {
    try await database.write { db in try peer.insert(db, onConflict: .replace) }
  }

  /// The peers a session was made for whose resend or first frame is still owed.
  public func peersWithOwedWork() async throws -> [RatchetPeerRecord] {
    try await database.read { db in
      try RatchetPeerRecord.fetchAll(
        db, sql: "SELECT * FROM ratchet_peers WHERE resend_owed = 1 OR hello_owed = 1")
    }
  }

  @discardableResult
  public func clearResendOwed(ourDid: String, peerDid: String) async throws -> Int {
    try await execute(
      """
      UPDATE ratchet_peers SET resend_owed = 0, resend_have_until = NULL \
      WHERE our_did = :ourDid AND peer_did = :peerDid
      """,
      ["ourDid": ourDid, "peerDid": peerDid])
  }

  /// Owes `peerDid` a resend of what `ourDid` sent it and has no delivery for. The count is the
  /// rows changed: 0 when the pair has no peer row.
  @discardableResult
  public func oweResend(ourDid: String, peerDid: String) async throws -> Int {
    try await execute(
      "UPDATE ratchet_peers SET resend_owed = 1 WHERE our_did = :ourDid AND peer_did = :peerDid",
      ["ourDid": ourDid, "peerDid": peerDid])
  }

  @discardableResult
  public func clearHelloOwed(ourDid: String, peerDid: String) async throws -> Int {
    try await execute(
      "UPDATE ratchet_peers SET hello_owed = 0 WHERE our_did = :ourDid AND peer_did = :peerDid",
      ["ourDid": ourDid, "peerDid": peerDid])
  }

  @discardableResult
  public func deletePeer(ourDid: String, peerDid: String) async throws -> Int {
    try await execute(
      "DELETE FROM ratchet_peers WHERE our_did = :ourDid AND peer_did = :peerDid",
      ["ourDid": ourDid, "peerDid": peerDid])
  }

  /// Drops every session of every DID of ours with `peerDid`, and the key pinned for it: a device
  /// its root removed.
  public func deletePairsWith(peerDid: String) async throws {
    try await database.write { db in
      try db.execute(
        sql: "DELETE FROM ratchet_sessions WHERE peer_did = :peerDid",
        arguments: ["peerDid": peerDid])
      try db.execute(
        sql: "DELETE FROM ratchet_peers WHERE peer_did = :peerDid", arguments: ["peerDid": peerDid])
    }
  }

  @discardableResult
  public func deletePeersOfDid(_ ourDid: String) async throws -> Int {
    try await execute("DELETE FROM ratchet_peers WHERE our_did = :ourDid", ["ourDid": ourDid])
  }

  private func execute(_ sql: String, _ arguments: StatementArguments) async throws -> Int {
    try await database.write { db in
      try db.execute(sql: sql, arguments: arguments)
      return db.changesCount
    }
  }
}
