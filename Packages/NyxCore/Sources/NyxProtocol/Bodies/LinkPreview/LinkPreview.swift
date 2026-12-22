/// The preview of a link in a message: what the sender's phone read from the page, sent in the body
/// next to the text (`docs/protocols/whistles.md`, "Messages, receipts and the ratchet"). Receivers
/// never fetch the page.
///
/// Equal when every field is, the thumbnail by its bytes.
public struct LinkPreview: Sendable, Hashable {
  /// The page, an https URL that occurs verbatim in the message text.
  public var url: String
  /// The page's title, at most `LinkPreviewCodec.maxTitleCodePoints` code points; never blank.
  public var title: String
  /// The page's description (Android's `description`, which `CustomStringConvertible` keeps this
  /// type from naming), at most `LinkPreviewCodec.maxDescriptionCodePoints` code points.
  public var pageDescription: String?
  /// A baseline JPEG of at most `LinkPreviewCodec.maxThumbBytes` bytes and 256 px, or nil. The
  /// bytes come from a peer or from a page, so they are decoded only by the hardened decoder. A
  /// preview read back from the database has no bytes here, the picture being in its own table.
  public var thumb: [UInt8]?
  /// Whether the preview has a thumbnail, held or kept in the database; true whenever `thumb` is
  /// set at creation.
  public var hasThumb: Bool

  public init(
    url: String, title: String, pageDescription: String? = nil, thumb: [UInt8]? = nil,
    hasThumb: Bool? = nil
  ) {
    self.url = url
    self.title = title
    self.pageDescription = pageDescription
    self.thumb = thumb
    self.hasThumb = hasThumb ?? (thumb != nil)
  }

  /// This preview with `thumb` in place of its own: `hasThumb` follows the new bytes.
  public func withThumb(_ thumb: [UInt8]?) -> LinkPreview {
    LinkPreview(
      url: url, title: title, pageDescription: pageDescription, thumb: thumb,
      hasThumb: thumb != nil)
  }
}

extension LinkPreview: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
  /// Fixed text only: the address and the page's words are what this app keeps out of logs.
  public var description: String {
    "LinkPreview(hasDescription=\(pageDescription != nil), hasThumb=\(hasThumb))"
  }

  public var debugDescription: String { description }

  /// The values of `description`, for `dump` and the debugger.
  public var customMirror: Mirror {
    Mirror(
      self, children: ["hasDescription": pageDescription != nil, "hasThumb": hasThumb],
      displayStyle: .struct)
  }
}
