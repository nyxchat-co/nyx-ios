import Foundation
import GRDB

/// The thumbnail of a message's link preview: a row of `link_preview_thumbs`, nyx-android's
/// `LinkPreviewThumbEntity`.
///
/// A table of its own, so no message query loads the picture. Deleted with its message by the
/// foreign key.
///
/// The entity is a plain class on Android, with no equality of its own; the record is a value, equal
/// when its message id and its bytes are. The description and the mirror give the size of the
/// bytes, never the bytes.
public struct LinkPreviewThumbRecord: Codable, Sendable, Hashable, FetchableRecord,
  PersistableRecord
{
  public static let databaseTableName = "link_preview_thumbs"

  /// The message's id, the primary key.
  public var messageId: String
  /// The picture as a raw JPEG of at most 32 768 bytes.
  public var thumb: Data

  public init(messageId: String, thumb: Data) {
    self.messageId = messageId
    self.thumb = thumb
  }

  /// The columns, under Room's names.
  enum CodingKeys: String, CodingKey, CaseIterable {
    case messageId = "message_id"
    case thumb
  }
}

extension LinkPreviewThumbRecord: CustomStringConvertible, CustomReflectable {
  /// The message id and the size of the bytes.
  public var description: String {
    "LinkPreviewThumbRecord(messageId: \(messageId), thumb: \(thumb.count))"
  }

  /// The values of `description`, for `dump` and the debugger.
  public var customMirror: Mirror {
    Mirror(
      self, children: ["messageId": messageId, "thumb": thumb.count], displayStyle: .struct)
  }
}
