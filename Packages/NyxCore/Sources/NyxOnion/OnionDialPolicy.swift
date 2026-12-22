import Foundation
import NyxProtocol

/// Whether a request may go to Tor's SOCKS port: `http` or `ws` to one of the baked onion hosts on
/// port 80, the only target navia-tor's port accepts. The port of nyx-android's `OnionDialPolicy`
/// (OkHttp reads `ws` as `http`), the onion twin of `MediatorDialPolicy` for the clearnet socket.
public enum OnionDialPolicy {
  private static let onionPort = 80

  /// Why a request to `url` may not go to Tor, or nil. The text never names the host.
  public static func refusal(for url: URL, hosts: OnionHosts) -> String? {
    let scheme = url.scheme.map { AndroidText.lowercase($0) }
    if scheme != "http" && scheme != "ws" { return "the scheme is not http or ws" }
    if (url.port ?? onionPort) != onionPort { return "the port is not 80" }
    guard let host = url.host(percentEncoded: false), hosts.contains(AndroidText.lowercase(host))
    else { return "the host is not a baked onion host" }
    return nil
  }
}
