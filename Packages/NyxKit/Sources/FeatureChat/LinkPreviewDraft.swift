import NyxProtocol

/// Where the preview of the first https link in the composer's draft stands: nyx-android's
/// `LinkPreviewDraft`. One state per URL: a URL is fetched once per draft, and a miss is
/// remembered too, so retyping the text around it does not fetch it again.
public enum LinkPreviewDraft: Sendable, Equatable, CustomStringConvertible {
  /// The page is being loaded; the composer shows the host with a progress mark.
  case loading(url: String)

  /// The preview is built and shown above the field, with its X. It goes with the next send.
  case ready(url: String, preview: LinkPreview)

  /// The user closed it with the X: no preview for this link in this draft.
  case dismissed(url: String)

  /// The link as typed, which is also what the sent message's `link_preview.url` says.
  public var url: String {
    switch self {
    case .loading(let url), .dismissed(let url): url
    case .ready(let url, _): url
    }
  }

  /// The built preview, once there is one.
  public var preview: LinkPreview? {
    if case .ready(_, let preview) = self { preview } else { nil }
  }

  // Fixed text only: the address is what this app keeps out of logs
  public var description: String {
    switch self {
    case .loading: "Loading"
    case .ready: "Ready"
    case .dismissed: "Dismissed"
    }
  }
}
