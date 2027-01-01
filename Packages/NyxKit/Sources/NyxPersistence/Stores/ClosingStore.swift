import Foundation
import GRDB

/// A row of `device_closings`: the closing a linked device signed for one of its DIDs. `via` is the
/// DID of ours whose socket presents it, `account` marks the device's account DID and `link` its
/// DID of our link pair, and `owedAt` is when it is next to be presented; nil while the device is
/// on the account.
public struct DeviceClosingRecord: Codable, Equatable, Sendable, FetchableRecord,
  PersistableRecord, CustomStringConvertible
{
  public static let databaseTableName = "device_closings"

  public var did: String
  public var ownDeviceId: String
  public var via: String
  public var sig: Data
  public var account: Bool
  public var link: Bool
  public var owedAt: Int64?

  enum CodingKeys: String, CodingKey {
    case did
    case ownDeviceId = "own_device_id"
    case via, sig, account, link
    case owedAt = "owed_at"
  }

  public init(
    did: String, ownDeviceId: String, via: String, sig: Data, account: Bool, link: Bool,
    owedAt: Int64? = nil
  ) {
    self.did = did
    self.ownDeviceId = ownDeviceId
    self.via = via
    self.sig = sig
    self.account = account
    self.link = link
    self.owedAt = owedAt
  }

  public var description: String { "DeviceClosingRecord([REDACTED])" }
}

/// The closings the main device holds for the DIDs of its linked devices. A row outlives the device
/// it belongs to: what was presented is presented again about a week later.
public struct ClosingStore: Sendable {
  private let database: NyxDatabase

  public init(database: NyxDatabase) {
    self.database = database
  }

  /// Kept as first held: a closing filed again must not lose when it is owed.
  public func put(_ closing: DeviceClosingRecord) async throws {
    try await database.write { db in try closing.insert(db, onConflict: .ignore) }
  }

  /// The closing of a DID the device reported itself takes the place of one it gave as its
  /// account's.
  public func putReported(_ closing: DeviceClosingRecord) async throws {
    try await database.write { db in
      try db.execute(
        sql: "DELETE FROM device_closings WHERE did = ? AND account = 1", arguments: [closing.did])
      try closing.insert(db, onConflict: .ignore)
    }
  }

  public func closings(ownDeviceId: String) async throws -> [DeviceClosingRecord] {
    try await database.read { db in
      try DeviceClosingRecord.fetchAll(
        db, sql: "SELECT * FROM device_closings WHERE own_device_id = ? ORDER BY did",
        arguments: [ownDeviceId])
    }
  }

  /// Every closing of each device that is owed one, those that are not owed with them.
  public func closingsOfOwingDevices() async throws -> [DeviceClosingRecord] {
    try await database.read { db in
      try DeviceClosingRecord.fetchAll(
        db,
        sql: """
          SELECT * FROM device_closings WHERE own_device_id IN \
          (SELECT own_device_id FROM device_closings WHERE owed_at IS NOT NULL) \
          ORDER BY own_device_id, did
          """)
    }
  }

  public func owe(_ dids: [String], at: Int64) async throws {
    try await database.write { db in
      for did in dids {
        try db.execute(
          sql: "UPDATE device_closings SET owed_at = ? WHERE did = ?", arguments: [at, did])
      }
    }
  }

  /// The closings that went on the root `old` of ours go on `new`: the devices of the root moved
  /// with it.
  public func move(from old: String, to new: String) async throws {
    try await database.write { db in
      try db.execute(
        sql: "UPDATE device_closings SET via = ? WHERE via = ?", arguments: [new, old])
    }
  }

  private static let cutPrefix = "closings-cut:"

  /// The person chose to cut the removed device `ownDeviceId` off at once.
  public func choose(ownDeviceId: String) async throws {
    try await database.write { db in
      try db.execute(
        sql: "INSERT OR REPLACE INTO sync_revs (key, rev) VALUES (?, 1)",
        arguments: [Self.cutPrefix + ownDeviceId])
    }
  }

  /// The removed devices the person chose to cut off at once.
  public func chosen() async throws -> Set<String> {
    try await database.read { db in
      try Set(
        String.fetchAll(
          db,
          sql: """
            SELECT substr(key, length(:prefix) + 1) FROM sync_revs \
            WHERE substr(key, 1, length(:prefix)) = :prefix
            """,
          arguments: ["prefix": Self.cutPrefix]))
    }
  }

  private static let askedPrefix = "closings-asked:"

  /// When the linked device was last asked for the closings that are missing; the mark is never
  /// exported or sent.
  public func askedAt(ownDeviceId: String) async throws -> Int64? {
    try await database.read { db in
      try Int64.fetchOne(
        db, sql: "SELECT rev FROM sync_revs WHERE key = ?",
        arguments: [Self.askedPrefix + ownDeviceId])
    }
  }

  public func noteAsked(ownDeviceId: String, at: Int64) async throws {
    try await database.write { db in
      try db.execute(
        sql: "INSERT OR REPLACE INTO sync_revs (key, rev) VALUES (?, ?)",
        arguments: [Self.askedPrefix + ownDeviceId, at])
    }
  }
}
