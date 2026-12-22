import Foundation

/// The small file that makes a batch of staged items a share: written last by the extension, read
/// first by the app.
///
/// A file is named by its own name inside the batch's directory, never by a path: `<index>.<ext>`,
/// which the extension makes up. The display name is text for the composer's chip and nothing
/// else.
public struct ShareManifest: Codable, Sendable, Equatable {
  /// The version this build writes and reads.
  public static let currentVersion = 1

  /// Which of the composer's two doors an item enters by: the photo picker's or the document
  /// picker's.
  public enum Route: String, Codable, Sendable, Equatable {
    case media
    case document
  }

  /// One staged file.
  public struct Item: Codable, Sendable, Equatable {
    /// The file's name in the batch's directory.
    public var file: String
    public var route: Route
    /// The name the sender suggested, for the chip; nil when it gave none.
    public var name: String?
    /// The media type of the file's type, nil when it has none.
    public var mediaType: String?

    public init(file: String, route: Route, name: String? = nil, mediaType: String? = nil) {
      self.file = file
      self.route = route
      self.name = name
      self.mediaType = mediaType
    }
  }

  public var version: Int
  /// The shared text, as the first draft of the message, or nil when there was none.
  public var text: String?
  public var items: [Item]

  public init(text: String?, items: [Item]) {
    self.version = Self.currentVersion
    self.text = text
    self.items = items
  }
}
