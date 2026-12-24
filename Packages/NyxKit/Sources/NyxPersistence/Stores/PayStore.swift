import Foundation
import GRDB
import NyxDomain

/// `pay_tokens`, `pay_pending_issue`, `pay_funded` and `pay_codes`: the wallet of the payment
/// tokens (`docs/protocols/pay.md`). It lives in the encrypted database, so it is closed until the
/// PIN opens it.
///
/// Nothing here logs, and no description names a token, a code or a DID.
public struct PayStore: Sendable {
  /// A batch asked for and not answered: what the engine sends again, and what it unblinds the
  /// answer with.
  public struct Pending: Sendable, Equatable {
    public let epoch: String
    public let state: Data
    public let request: Data

    public init(epoch: String, state: Data, request: Data) {
      self.epoch = epoch
      self.state = state
      self.request = request
    }
  }

  /// A token of the wallet that has not been spent.
  public struct Token: Sendable, Equatable {
    public let id: Int64
    public let epoch: String
    public let bytes: Data
  }

  /// A token set aside for one mark before the `fund` frame that carries it is written.
  /// `resumed` says an earlier frame already carried it for the same mark, so the mediator's
  /// `spent` for it means the mark stands.
  public struct Reservation: Sendable, Equatable {
    public let mark: PayMark
    public let token: Token
    public let resumed: Bool
  }

  /// A mark that stands for a month, with the socket it was put on.
  public struct FundedMark: Sendable, Equatable {
    public let mark: PayMark
    public let socket: MarkSocket

    public init(mark: PayMark, socket: MarkSocket) {
      self.mark = mark
      self.socket = socket
    }
  }

  /// What `pay_funded.socket` holds for the main socket; every other value is a mailbox DID.
  private static let mainSocket = "main"

  /// What it holds for the mark of an invite of ours, which went out on the main socket and is not
  /// renewed: most invites are over before the month is.
  private static let inviteSocket = "invite"

  private let database: NyxDatabase

  public init(database: NyxDatabase) {
    self.database = database
  }

  // MARK: - Batches

  /// The epochs the wallet has a batch for, spent or not.
  public func epochsWithBatch() async throws -> Set<String> {
    try await database.read { db in
      Set(try String.fetchAll(db, sql: "SELECT DISTINCT epoch FROM pay_tokens"))
    }
  }

  /// The batch's blinding state and request, stored before the request is sent. A second call for
  /// the same epoch keeps the first, so the bytes that were sent are the ones sent again.
  public func savePending(_ pending: Pending) async throws {
    try await database.write { db in
      try db.execute(
        sql: "INSERT OR IGNORE INTO pay_pending_issue (epoch, state, request) VALUES (?, ?, ?)",
        arguments: [pending.epoch, pending.state, pending.request])
    }
  }

  public func pending() async throws -> [Pending] {
    try await database.read { db in
      try Row.fetchAll(
        db, sql: "SELECT epoch, state, request FROM pay_pending_issue ORDER BY epoch"
      )
      .map { Pending(epoch: $0["epoch"], state: $0["state"], request: $0["request"]) }
    }
  }

  public func dropPending(epoch: String) async throws {
    try await database.write { db in
      try db.execute(sql: "DELETE FROM pay_pending_issue WHERE epoch = ?", arguments: [epoch])
    }
  }

  /// Keeps the tokens of a batch and ends its pending request, in one step.
  public func completeIssue(epoch: String, tokens: [Data]) async throws {
    try await database.write { db in
      for token in tokens {
        try db.execute(
          sql: "INSERT INTO pay_tokens (epoch, token, state) VALUES (?, ?, 0)",
          arguments: [epoch, token])
      }
      try db.execute(sql: "DELETE FROM pay_pending_issue WHERE epoch = ?", arguments: [epoch])
    }
  }

  // MARK: - Tokens

  public func freshCount(epoch: String) async throws -> Int {
    try await database.read { db in
      try Int.fetchOne(
        db, sql: "SELECT COUNT(*) FROM pay_tokens WHERE epoch = ? AND state = 0",
        arguments: [epoch]) ?? 0
    }
  }

  /// Up to `limit` unspent tokens of `epoch`, oldest first. They stay in the wallet until
  /// `markSpent` says the mediator took them.
  public func freshTokens(epoch: String, limit: Int) async throws -> [Token] {
    try await database.read { db in
      try Row.fetchAll(
        db,
        sql: "SELECT id, token FROM pay_tokens WHERE epoch = ? AND state = 0 ORDER BY id LIMIT ?",
        arguments: [epoch, limit]
      ).map { Token(id: $0["id"], epoch: epoch, bytes: $0["token"]) }
    }
  }

  /// How many tokens of `epoch` this device was issued or given, spent ones included.
  public func tokenCount(epoch: String) async throws -> Int {
    try await database.read { db in
      try Int.fetchOne(
        db, sql: "SELECT COUNT(*) FROM pay_tokens WHERE epoch = ?", arguments: [epoch]) ?? 0
    }
  }

  /// How many unspent tokens of `epoch` no mark holds.
  public func freeCount(epoch: String) async throws -> Int {
    try await database.read { db in
      try Int.fetchOne(
        db, sql: "SELECT COUNT(*) FROM pay_tokens WHERE epoch = ? AND state = 0 AND did IS NULL",
        arguments: [epoch]) ?? 0
    }
  }

  /// Takes up to `count` unreserved tokens of `epoch` out of the wallet, oldest first, to hand them
  /// to another device. The rows stay spent, with no bytes, so the month is still known as issued.
  public func takeFree(epoch: String, count: Int) async throws -> [Data] {
    try await database.write { db in
      let rows = try Row.fetchAll(
        db,
        sql: """
          SELECT id, token FROM pay_tokens \
          WHERE epoch = ? AND state = 0 AND did IS NULL ORDER BY id LIMIT ?
          """,
        arguments: [epoch, count])
      for row in rows {
        try db.execute(
          sql: "UPDATE pay_tokens SET state = 1, token = x'' WHERE id = ?",
          arguments: [row["id"] as Int64])
      }
      return rows.map { $0["token"] as Data }
    }
  }

  /// Keeps the tokens another device of the account gave for `epoch`. One the wallet already holds
  /// is not added twice.
  public func addTokens(epoch: String, tokens: [Data]) async throws {
    try await database.write { db in
      for token in tokens {
        let held =
          try Bool.fetchOne(
            db,
            sql: "SELECT EXISTS (SELECT 1 FROM pay_tokens WHERE epoch = ? AND token = ?)",
            arguments: [epoch, token]) ?? false
        if held { continue }
        try db.execute(
          sql: "INSERT INTO pay_tokens (epoch, token, state) VALUES (?, ?, 0)",
          arguments: [epoch, token])
      }
    }
  }

  /// How many different DIDs this device marked for `epoch`: what the other devices of the account
  /// are likely to need as well. Invites are left out: they are this device's alone.
  public func markedDidCount(epoch: String) async throws -> Int {
    try await database.read { db in
      try Int.fetchOne(
        db, sql: "SELECT COUNT(DISTINCT did) FROM pay_funded WHERE epoch = ? AND socket <> ?",
        arguments: [epoch, Self.inviteSocket]) ?? 0
    }
  }

  /// Spends the tokens `ids`: the row stays, with no bytes, so the month is still known as issued.
  public func markSpent(ids: [Int64]) async throws {
    try await database.write { db in
      for id in ids {
        try db.execute(
          sql: "UPDATE pay_tokens SET state = 1, token = x'', did = NULL, kind = NULL WHERE id = ?",
          arguments: [id])
      }
    }
  }

  /// Sets a fresh token of `epoch` aside for each of `marks`, in order, as far as the wallet
  /// has tokens: the token a mark was set aside with before, if there is one, else the oldest one
  /// no mark holds. The choice is stored in the same step, so a frame written after it carries
  /// the same token on every attempt, and no two requests take the same one.
  public func reserve(marks: [PayMark], epoch: String) async throws -> [Reservation] {
    try await database.write { db in
      var reservations: [Reservation] = []
      for mark in marks {
        let held = try Row.fetchOne(
          db,
          sql: """
            SELECT id, token FROM pay_tokens \
            WHERE epoch = ? AND state = 0 AND did = ? AND kind = ?
            """,
          arguments: [epoch, mark.did, mark.kind.rawValue])
        if let held {
          reservations.append(
            Reservation(
              mark: mark, token: Token(id: held["id"], epoch: epoch, bytes: held["token"]),
              resumed: true))
          continue
        }
        guard
          let free = try Row.fetchOne(
            db,
            sql: """
              SELECT id, token FROM pay_tokens \
              WHERE epoch = ? AND state = 0 AND did IS NULL ORDER BY id LIMIT 1
              """,
            arguments: [epoch])
        else { break }
        let id: Int64 = free["id"]
        try db.execute(
          sql: "UPDATE pay_tokens SET did = ?, kind = ? WHERE id = ?",
          arguments: [mark.did, mark.kind.rawValue, id])
        reservations.append(
          Reservation(
            mark: mark, token: Token(id: id, epoch: epoch, bytes: free["token"]), resumed: false))
      }
      return reservations
    }
  }

  /// Gives the tokens `ids` back to the wallet, for a frame the mediator did not take.
  public func release(ids: [Int64]) async throws {
    try await database.write { db in
      for id in ids {
        try db.execute(
          sql: "UPDATE pay_tokens SET did = NULL, kind = NULL WHERE id = ? AND state = 0",
          arguments: [id])
      }
    }
  }

  /// Whether the wallet ever held a batch, which makes the next one a renewal.
  public func hasEverHeldBatch() async throws -> Bool {
    try await database.read { db in
      try Bool.fetchOne(db, sql: "SELECT EXISTS (SELECT 1 FROM pay_tokens)") ?? false
    }
  }

  /// Forgets what a month before `epoch` held: its batch and its marks. The month before stays,
  /// so a renewal is still known as one.
  public func purge(before epoch: String) async throws {
    try await database.write { db in
      try db.execute(
        sql: "DELETE FROM pay_tokens WHERE epoch < ?", arguments: [Self.previous(epoch)])
      try db.execute(sql: "DELETE FROM pay_funded WHERE epoch < ?", arguments: [epoch])
    }
  }

  private static func previous(_ epoch: String) -> String {
    guard let current = PayEpoch(id: epoch) else { return epoch }
    let year = current.month == 1 ? current.year - 1 : current.year
    let month = current.month == 1 ? 12 : current.month - 1
    return PayEpoch(year: year, month: month)?.id ?? epoch
  }

  // MARK: - Marks

  /// Records that `marks` stand for `epoch`, put on `socket`. A mark whose socket is not known is
  /// not recorded: nothing may renew it later. With `ofInvites` the marks are those of open invites,
  /// which `fundedMarks` leaves out until `keepInviteMark(did:)`.
  public func recordFunded(
    _ marks: [PayMark], epoch: String, on socket: MarkSocket, ofInvites: Bool = false
  ) async throws {
    let stored: String
    switch socket {
    case .main where ofInvites: stored = Self.inviteSocket
    case .main: stored = Self.mainSocket
    case .mailbox(let did): stored = did
    case .unknown: return
    }
    try await database.write { db in
      for mark in marks {
        try db.execute(
          sql: "INSERT OR IGNORE INTO pay_funded (did, kind, epoch, socket) VALUES (?, ?, ?, ?)",
          arguments: [mark.did, mark.kind.rawValue, epoch, stored])
      }
    }
  }

  /// The invite of `did` became a chat: its marks are the main socket's, like those of any chat.
  public func keepInviteMark(did: String) async throws {
    try await database.write { db in
      try db.execute(
        sql: "UPDATE pay_funded SET socket = ? WHERE did = ? AND socket = ?",
        arguments: [Self.mainSocket, did, Self.inviteSocket])
    }
  }

  /// The marks put on `epoch` that renew, each with the socket it was put on.
  public func fundedMarks(epoch: String) async throws -> [FundedMark] {
    try await database.read { db in
      try Row.fetchAll(
        db,
        sql: """
          SELECT did, kind, socket FROM pay_funded WHERE epoch = ? AND socket <> ? ORDER BY rowid
          """,
        arguments: [epoch, Self.inviteSocket]
      ).compactMap { row in
        guard let kind = PayMarkKind(rawValue: row["kind"]) else { return nil }
        let socket: String = row["socket"]
        return FundedMark(
          mark: PayMark(did: row["did"], kind: kind),
          socket: socket == Self.mainSocket ? .main : .mailbox(socket))
      }
    }
  }

  /// Forgets that `marks` stand for `epoch`: the mediator said they do not.
  public func forgetFunded(_ marks: [PayMark], epoch: String) async throws {
    try await database.write { db in
      for mark in marks {
        try db.execute(
          sql: "DELETE FROM pay_funded WHERE did = ? AND kind = ? AND epoch = ?",
          arguments: [mark.did, mark.kind.rawValue, epoch])
      }
    }
  }

  /// Forgets every mark that names `did` or was put on the socket of the mailbox `did`, in every
  /// epoch: the DID is gone, or its chat moved on, and no renewal may put its marks anywhere.
  public func forgetFunded(did: String) async throws {
    try await database.write { db in
      try db.execute(
        sql: "DELETE FROM pay_funded WHERE did = ? OR socket = ?", arguments: [did, did])
    }
  }

  /// Puts the marks of `peer` on the socket of the mailbox `via` (the main socket when it is nil),
  /// and forgets those of `oldOwn`: the chat or group moved onto the mailbox, where its marks renew
  /// and never on the main socket, or moved back to the account, where they renew on the main one.
  public func moveFunded(peer: String, oldOwn: String, via: String?) async throws {
    try await database.write { db in
      try db.execute(
        sql: "UPDATE pay_funded SET socket = ? WHERE did = ?",
        arguments: [via ?? Self.mainSocket, peer])
      try db.execute(sql: "DELETE FROM pay_funded WHERE did = ?", arguments: [oldOwn])
    }
  }

  public func isFunded(_ mark: PayMark, epoch: String) async throws -> Bool {
    try await database.read { db in
      try Bool.fetchOne(
        db,
        sql: "SELECT EXISTS (SELECT 1 FROM pay_funded WHERE did = ? AND kind = ? AND epoch = ?)",
        arguments: [mark.did, mark.kind.rawValue, epoch]) ?? false
    }
  }

  // MARK: - Codes

  public func addCode(_ code: String, kind: String) async throws {
    try await database.write { db in
      try db.execute(
        sql: "INSERT OR REPLACE INTO pay_codes (code, kind) VALUES (?, ?)",
        arguments: [code, kind])
    }
  }

  /// The codes the person redeemed, as `(kind, code)`, the oldest first. A slot is a code the
  /// person made for someone else: it is never a credential, so it is not here.
  public func codes() async throws -> [PayCredential] {
    try await database.read { db in
      try Row.fetchAll(
        db, sql: "SELECT kind, code FROM pay_codes WHERE kind <> 'slot' ORDER BY rowid"
      )
      .map { PayCredential(kind: $0["kind"], value: $0["code"]) }
    }
  }

  /// The codes the person made for the people of a family plan, the oldest first.
  public func slotCodes() async throws -> [String] {
    try await database.read { db in
      try String.fetchAll(db, sql: "SELECT code FROM pay_codes WHERE kind = 'slot' ORDER BY rowid")
    }
  }

  public func dropCodes(kind: String) async throws {
    try await database.write { db in
      try db.execute(sql: "DELETE FROM pay_codes WHERE kind = ?", arguments: [kind])
    }
  }

  public func dropCode(_ code: String, kind: String) async throws {
    try await database.write { db in
      try db.execute(
        sql: "DELETE FROM pay_codes WHERE code = ? AND kind = ?", arguments: [code, kind])
    }
  }
}
