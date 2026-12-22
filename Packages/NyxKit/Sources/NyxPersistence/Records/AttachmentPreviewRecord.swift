import Foundation
import GRDB

/// The thumbnail or waveform of one attachment item (`docs/protocols/attachments.md`, "On the
/// device"): a row of `attachment_previews`, nyx-android's `AttachmentPreviewEntity`
/// (`data/local/database/entity/AttachmentPreviewEntity.kt`).
///
/// A table of its own, so a message list never loads preview bytes. Deleted with its item by the
/// foreign key.
///
/// Two records are equal when their bytes are, and the hash is the item id's. The description and
/// the mirror give the sizes of the bytes, never the bytes.
public struct AttachmentPreviewRecord: Codable, Sendable, Equatable, FetchableRecord,
  PersistableRecord
{
  public static let databaseTableName = "attachment_previews"

  /// The item's id, the primary key.
  public var attachmentId: String
  /// A baseline JPEG of at most 2 048 bytes, images and video.
  public var thumb: Data?
  /// 1 to 100 amplitude bytes, voice.
  public var waveform: Data?

  public init(attachmentId: String, thumb: Data? = nil, waveform: Data? = nil) {
    self.attachmentId = attachmentId
    self.thumb = thumb
    self.waveform = waveform
  }

  /// The columns, under Room's names.
  enum CodingKeys: String, CodingKey, CaseIterable {
    case attachmentId = "attachment_id"
    case thumb
    case waveform
  }
}

extension AttachmentPreviewRecord: Hashable {
  public func hash(into hasher: inout Hasher) {
    hasher.combine(attachmentId)
  }
}

extension AttachmentPreviewRecord: CustomStringConvertible, CustomReflectable {
  /// The item id and the sizes of the bytes.
  public var description: String {
    "AttachmentPreviewRecord(attachmentId: \(attachmentId), thumb: \(Self.size(of: thumb)), "
      + "waveform: \(Self.size(of: waveform)))"
  }

  /// The byte count of `bytes`, or `nil`.
  static func size(of bytes: Data?) -> String {
    bytes.map { "\($0.count)" } ?? "nil"
  }

  /// The values of `description`, for `dump` and the debugger.
  public var customMirror: Mirror {
    Mirror(
      self,
      children: [
        "attachmentId": attachmentId, "thumb": thumb?.count as Any,
        "waveform": waveform?.count as Any,
      ],
      displayStyle: .struct)
  }
}
