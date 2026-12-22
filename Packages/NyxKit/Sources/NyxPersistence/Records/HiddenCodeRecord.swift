import Foundation
import GRDB

/// The row of `hidden_code`: nyx-android's `HiddenCodeEntity`, the secret code that reveals the
/// hidden chats as a salted tag. One row, `id` always 0.
///
/// `tag` is `HMAC-SHA256(HKDF(data keys, "nyx-hidden-code-v1"), salt || code)`, made inside the key
/// vault, so the code is not in the database and the tag cannot be tested without the data keys.
/// The row is device-local and is never exported (`ExportScope.excludedTables`).
///
/// Its description names no field: the tag is the check value of the code.
public struct HiddenCodeRecord: Codable, Hashable, Sendable, FetchableRecord, PersistableRecord,
  CustomStringConvertible, CustomDebugStringConvertible
{
  public static let databaseTableName = "hidden_code"

  /// The `id` of the one row.
  public static let rowId = 0

  public var id: Int
  public var salt: Data
  public var tag: Data

  public init(id: Int = HiddenCodeRecord.rowId, salt: Data, tag: Data) {
    self.id = id
    self.salt = salt
    self.tag = tag
  }

  /// The columns, in Room's order, under Room's names.
  enum CodingKeys: String, CodingKey, CaseIterable {
    case id
    case salt
    case tag
  }

  public var description: String { "HiddenCodeRecord()" }

  public var debugDescription: String { description }
}
