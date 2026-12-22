import NyxDomain
import NyxNetwork
import NyxProtocol

/// The link previews of the app: the fetcher's, and none while all chats go through Tor ("Use Tor
/// for all chats", `docs/protocols/whistles.md`, "Messages, receipts and the ratchet"). The
/// sender's phone would fetch the linked third-party page itself, and nothing of the app's leaves
/// for the clearnet then, so the message goes out as plain text. The fetcher's own transport
/// carries the `ClearnetGate` as well, which ends a fetch that was under way when the route
/// changed; this answers before any request is built.
public struct RoutedLinkPreviewSource: LinkPreviewSource {
  private let fetcher: any LinkPreviewSource
  private let route: MediatorRouteStore

  public init(fetcher: any LinkPreviewSource, route: MediatorRouteStore) {
    self.fetcher = fetcher
    self.route = route
  }

  public func fetch(_ url: String) async throws -> LinkPreview? {
    route.isTor ? nil : try await fetcher.fetch(url)
  }
}
