import Foundation
import NyxFoundation
import NyxOnion
import NyxTor

/// `WhistleSocketFactory` over `TorHttp`: `ws://<onion host>/ws` on a session whose isolation key is
/// the whistle DID, so each whistle has its own circuit and its own SOCKS login. The session's
/// fixed headers, dial policy and refusal of any host but an onion service are `TorHttp`'s: the
/// upgrade request carries `User-Agent: nyx` and `Accept-Language: en` only, and the host is handed
/// to Tor unresolved. A dial the policy refuses throws, and nothing leaves the device.
public final class TorWhistleSocketFactory: WhistleSocketFactory {
  private let torHttp: TorHttp
  private let onionHosts: OnionHosts

  public init(torHttp: TorHttp, onionHosts: OnionHosts) {
    self.torHttp = torHttp
    self.onionHosts = onionHosts
  }

  public func open(whistleDid: String, attempt: Int) async throws -> any WhistleSocket {
    let hosts = onionHosts.hosts
    guard !hosts.isEmpty else { throw WhistleNoOnionHostError() }
    let session = try await torHttp.session(for: whistleDid)
    let host = hosts[((attempt % hosts.count) + hosts.count) % hosts.count]
    guard let url = URL(string: "ws://\(host)/ws") else { throw WhistleNoOnionHostError() }
    let socket = OnionWebSocket(
      task: try session.webSocketTask(with: url), session: session,
      pingInterval: AppConstants.Whistle.pingInterval)
    socket.start()
    return socket
  }

  public func release(whistleDid: String) {
    torHttp.release(whistleDid)
  }
}
