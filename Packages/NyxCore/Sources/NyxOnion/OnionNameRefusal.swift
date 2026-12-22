import Foundation

/// A `URLProtocol` that fails every request whose host is a `.onion` name before the system
/// resolver is asked: the port of nyx-android's `NoOnionDns`, which the app's shared client and
/// the link-preview client resolve through. The resolver would send the name to the phone's DNS
/// server, which shows the mediator's onion address, or a link in a chat, to whoever runs it. Only
/// Tor resolves an onion name, behind `TorHttp`.
///
/// `URLSession` has no resolver hook, so a session that must never see an onion name lists this
/// class first (`install(in:)`). It sees data, upload and download tasks. A WebSocket task goes
/// past URL protocols, so every WebSocket dial of the app is held to its own allow-list
/// (`PinnedSession.connect(to:)` pinned hosts, `TorSession`).
///
/// It answers `URLError.cannotFindHost`, as an unresolvable name would, and never names the host.
public final class OnionNameRefusal: URLProtocol, @unchecked Sendable {
  /// Whether `request` is for a `.onion` name.
  public override class func canInit(with request: URLRequest) -> Bool {
    guard let host = request.url?.host(percentEncoded: false) else { return false }
    return OnionHosts.isOnionName(host)
  }

  public override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

  public override func startLoading() {
    client?.urlProtocol(self, didFailWithError: URLError(.cannotFindHost))
  }

  public override func stopLoading() {}

  /// `configuration` with this protocol ahead of every other, so no request for an onion name
  /// reaches the network or the resolver.
  public static func install(in configuration: URLSessionConfiguration) {
    let others = (configuration.protocolClasses ?? []).filter { $0 != OnionNameRefusal.self }
    configuration.protocolClasses = [OnionNameRefusal.self] + others
  }
}
