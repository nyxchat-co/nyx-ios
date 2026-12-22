/// What the user can do with a received item outside the app (`docs/protocols/attachments.md`, "On
/// the device"). Viewing in the app is not one of them, and nothing is ever saved to the photo
/// library on its own. The raw value is the Kotlin name.
public enum ExportAction: String, Sendable, Hashable, CaseIterable {
  /// "Save to device": into a document the user picks the place of.
  case save = "SAVE"

  /// "Open with": in another app, files only.
  case openWith = "OPEN_WITH"

  /// "Share": to another app.
  case share = "SHARE"
}

/// The confirmation an "Open with" or a "Share" asks for before it hands the item over.
/// The raw value is the Kotlin name.
public enum ExportWarning: String, Sendable, Hashable, CaseIterable {
  /// No confirmation: images, video and voice notes cannot fetch anything when they open.
  case none = "NONE"

  /// A file: "The other app may connect to the internet and reveal your IP address and when you
  /// opened this file."
  case otherApp = "OTHER_APP"

  /// An OOXML or ODF document: `otherApp`, then "Office documents often load content from the
  /// internet when they open."
  case officeDocument = "OFFICE_DOCUMENT"
}

/// What an item offers: the `actions`, the `warning` an "Open with" or a "Share" of it asks the
/// user to confirm first, and the document a "Save to device" of it creates (`save`), there when
/// `actions` holds `ExportAction.save`. `none` offers nothing.
public struct ExportOptions: Sendable, Hashable {
  public var actions: Set<ExportAction>
  public var warning: ExportWarning
  public var save: SaveDocument?

  public init(actions: Set<ExportAction>, warning: ExportWarning, save: SaveDocument? = nil) {
    self.actions = actions
    self.warning = warning
    self.save = save
  }

  /// Nothing offered.
  public static let none = ExportOptions(actions: [], warning: .none)
}

/// The document "Save to device" creates (`docs/protocols/attachments.md`, "Descriptor:
/// `navia-media/1.0/attachment`"): the name it suggests and the type it is created as, both from
/// what the item's bytes are, so a file never lands with an extension its content does not have.
///
/// Its description is its type name only, so a save never leaks the name or the type into a log.
public struct SaveDocument: Sendable, Hashable, CustomStringConvertible,
  CustomDebugStringConvertible
{
  /// The sanitised stem with the extension of the bytes' type, or `.bin`.
  public var fileName: String
  /// That type, or `application/octet-stream` for `.bin`.
  public var mediaType: String

  public init(fileName: String, mediaType: String) {
    self.fileName = fileName
    self.mediaType = mediaType
  }

  public var description: String { "SaveDocument" }

  public var debugDescription: String { description }
}

/// An item handed to another app for "Open with" or "Share": a copy of its content, readable by
/// that app until it returns, for 10 minutes at most. The UI starts `action` on
/// `contentUri` and reports back once the other app returns, so the copy goes at once.
///
/// Its description names the action only, so a hand-off never leaks the URI, the type or the name
/// into a log.
public struct ExportHandoff: Sendable, Hashable, CustomStringConvertible,
  CustomDebugStringConvertible
{
  /// `ExportAction.openWith` or `ExportAction.share`.
  public var action: ExportAction
  /// The copy's URL, as text; it names a random file, never the item.
  public var contentUri: String
  /// The type the item claims, which is on the attachments protocol list.
  public var mediaType: String
  /// The item's sanitised file name, for the UI only; the copy is not named by it.
  public var displayName: String

  public init(action: ExportAction, contentUri: String, mediaType: String, displayName: String) {
    self.action = action
    self.contentUri = contentUri
    self.mediaType = mediaType
    self.displayName = displayName
  }

  public var description: String { "ExportHandoff(action=\(action.rawValue))" }

  public var debugDescription: String { description }
}

/// What the export use case is asked. Each item is named by its local id, never its blob id.
///
/// Its description is Kotlin's: the case and its values, except the document URI of `save`.
public enum ExportAttachmentRequest: Sendable, Hashable, CustomStringConvertible,
  CustomDebugStringConvertible
{
  /// What the item offers, for the UI to show.
  case options(attachmentId: String)

  /// "Open with" or "Share", after the user confirmed the item's `ExportOptions.warning`.
  case deliver(attachmentId: String, action: ExportAction)

  /// "Save to device" into `documentUri`, the document the user created.
  case save(attachmentId: String, documentUri: String)

  /// The other app returned from `ticket`.
  case finished(ticket: ExportHandoff)

  public var description: String {
    switch self {
    case .options(let attachmentId): "Options(attachmentId=\(attachmentId))"
    case .deliver(let attachmentId, let action):
      "Deliver(attachmentId=\(attachmentId), action=\(action.rawValue))"
    case .save(let attachmentId, _): "Save(attachmentId=\(attachmentId))"
    case .finished(let ticket): "Finished(ticket=\(ticket))"
    }
  }

  public var debugDescription: String { description }
}

/// What the export use case answers.
public enum ExportAttachmentResult: Sendable, Hashable {
  /// What the item offers.
  case offered(options: ExportOptions)

  /// The copy is ready: the UI starts `ticket` and reports back when the other app returns.
  case handedOff(ticket: ExportHandoff)

  /// The content is in the user's document.
  case saved

  /// The hand-off's copy is gone.
  case finished

  /// Nothing was exported, for `reason`.
  case refused(reason: ExportRefusal)
}

/// Why an export did not happen. The raw value is the Kotlin name.
public enum ExportRefusal: String, Sendable, Hashable, CaseIterable {
  /// The item does not offer this action: its conversation, its kind, its type or its bytes
  ///.
  case notOffered = "NOT_OFFERED"

  /// The item is not on this device: gone, not downloaded, expired, corrupt or refused.
  case notAvailable = "NOT_AVAILABLE"

  /// The session is locked: nothing is decrypted until the next PIN.
  case locked = "LOCKED"

  /// Its content did not open, or the copy could not be written.
  case failed = "FAILED"
}
