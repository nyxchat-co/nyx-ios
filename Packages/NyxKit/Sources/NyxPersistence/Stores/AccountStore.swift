import Foundation
import GRDB
import NyxDomain
import NyxFoundation

/// The one row of `account`, behind the data keys: the display name, the avatar and the mediator
/// DID, which `SecurePreferences` (the Keychain, readable before the PIN) no longer holds.
///
/// Each column has its own writer (the profile screens, the mediator socket), so each is set by an
/// upsert of that column alone, which never carries a stale copy of another.
///
/// Reads and writes run through `NyxDatabase`: while it is closed (before the PIN, after the lock)
/// each throws `NyxDatabaseError.closed`.
public struct AccountStore: Sendable {
  /// The `id` of the one row.
  static let rowId = 0

  private let database: NyxDatabase

  public init(database: NyxDatabase) {
    self.database = database
  }

  /// The row, or nil while nothing has been stored.
  public func get() async throws -> AccountRecord? {
    try await database.read { db in
      try AccountRecord.fetchOne(
        db, sql: "SELECT * FROM account WHERE id = :id", arguments: ["id": Self.rowId])
    }
  }

  public func setDisplayName(_ displayName: String) async throws {
    try await set(.displayName, displayName)
  }

  public func setAvatar(_ avatar: String) async throws {
    try await set(.avatar, avatar)
  }

  /// Sets the revision of the display name.
  public func setNameRev(_ nameRev: Int64) async throws {
    try await database.write { db in
      try db.execute(
        sql: """
          INSERT INTO account (id, name_rev) VALUES (:id, :value) \
          ON CONFLICT(id) DO UPDATE SET name_rev = excluded.name_rev
          """,
        arguments: ["id": Self.rowId, "value": nameRev])
    }
  }

  /// The seed of the wake padding, made at the first call and kept: every later call, from any
  /// thread, gets the same 32 bytes. The seed sits behind the data keys with the mailbox keys it
  /// pads, and no backup carries it.
  public func wakePadSeed() async throws -> Data {
    let stored = try await database.write { db -> String in
      try db.execute(
        sql: """
          INSERT INTO account (id, wake_pad_seed) VALUES (:id, :value) \
          ON CONFLICT(id) DO UPDATE SET wake_pad_seed = COALESCE(account.wake_pad_seed, excluded.wake_pad_seed)
          """,
        arguments: [
          "id": Self.rowId,
          "value": Base64Url.encode(Data((0..<32).map { _ in UInt8.random(in: .min ... .max) })),
        ])
      return try String.fetchOne(
        db, sql: "SELECT wake_pad_seed FROM account WHERE id = :id",
        arguments: ["id": Self.rowId]) ?? ""
    }
    guard let seed = Base64Url.decode(stored), seed.count == 32 else {
      throw WakePadSeedError()
    }
    return seed
  }

  /// Sets the revision of our picture.
  public func setAvatarRev(_ avatarRev: Int64) async throws {
    try await database.write { db in
      try db.execute(
        sql: """
          INSERT INTO account (id, avatar_rev) VALUES (:id, :value) \
          ON CONFLICT(id) DO UPDATE SET avatar_rev = excluded.avatar_rev
          """,
        arguments: ["id": Self.rowId, "value": avatarRev])
    }
  }

  /// Our picture, a JPEG, or nil when none is set.
  public func avatarJpeg() async throws -> Data? {
    try await database.read { db in
      try Data.fetchOne(
        db, sql: "SELECT jpeg FROM account_avatar WHERE id = :id", arguments: ["id": Self.rowId])
    }
  }

  /// Whether a picture of ours is stored.
  public func hasAvatar() async throws -> Bool {
    try await database.read { db in
      try Bool.fetchOne(
        db, sql: "SELECT EXISTS(SELECT 1 FROM account_avatar WHERE id = :id)",
        arguments: ["id": Self.rowId]) ?? false
    }
  }

  /// The reference of our picture, nil while none is set, and again when it changes.
  public func observePicture() -> AsyncThrowingStream<AttachmentImageRef?, any Error> {
    database.observe { db in
      try Int64.fetchOne(
        db,
        sql: """
          SELECT COALESCE((SELECT avatar_rev FROM account WHERE id = :id), 0) \
          FROM account_avatar WHERE id = :id
          """,
        arguments: ["id": Self.rowId]
      ).map { .avatar(of: nil, rev: $0) }
    }
  }

  /// Sets our picture to `jpeg`, or removes it when nil, together with its revision: one write.
  public func setAvatarJpeg(_ jpeg: Data?, rev: Int64) async throws {
    try await database.write { db in
      if let jpeg {
        try db.execute(
          sql: "INSERT OR REPLACE INTO account_avatar (id, jpeg) VALUES (:id, :jpeg)",
          arguments: ["id": Self.rowId, "jpeg": jpeg])
      } else {
        try db.execute(
          sql: "DELETE FROM account_avatar WHERE id = :id", arguments: ["id": Self.rowId])
      }
      try db.execute(
        sql: """
          INSERT INTO account (id, avatar_rev) VALUES (:id, :rev) \
          ON CONFLICT(id) DO UPDATE SET avatar_rev = excluded.avatar_rev
          """,
        arguments: ["id": Self.rowId, "rev": rev])
    }
  }

  /// Sets the mediator DID, or removes it when `mediatorDid` is nil.
  public func setMediatorDid(_ mediatorDid: String?) async throws {
    try await set(.mediatorDid, mediatorDid)
  }

  private enum Column: String {
    case displayName = "display_name"
    case avatar
    case mediatorDid = "mediator_did"
  }

  private func set(_ column: Column, _ value: String?) async throws {
    let name = column.rawValue
    try await database.write { db in
      try db.execute(
        sql: """
          INSERT INTO account (id, \(name)) VALUES (:id, :value) \
          ON CONFLICT(id) DO UPDATE SET \(name) = excluded.\(name)
          """,
        arguments: ["id": Self.rowId, "value": value])
    }
  }
}

/// The stored wake padding seed is not 32 bytes of base64url.
public struct WakePadSeedError: Error, Sendable, Equatable {}
