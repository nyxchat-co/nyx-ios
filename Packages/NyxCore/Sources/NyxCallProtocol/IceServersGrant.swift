import NyxProtocol

/// One TURN server entry of a grant: the `turn:` and `turns:` URLs of one `ice_servers` member and
/// its credentials (`docs/protocols/calls.md`, "Mediator control plane").
public struct TurnServer: Sendable, Hashable, CustomStringConvertible {
  public let urls: [String]
  public let username: String
  public let credential: String

  public init(urls: [String], username: String, credential: String) {
    self.urls = urls
    self.username = username
    self.credential = credential
  }

  /// Never the credentials.
  public var description: String { "TurnServer(urls: \(urls.count))" }
}

/// The mediator's `ice-servers` reply, filtered the way the client must (`docs/protocols/calls.md`,
/// "Mediator control plane"): only `turn:` and `turns:` URLs, no STUN ever, and only a reply that
/// says `ice_transport_policy` is `relay`.
public struct IceServersGrant: Sendable, Hashable, CustomStringConvertible {
  public let servers: [TurnServer]
  public let ttlSeconds: Int64
  /// A day: no credential is given for longer, so a larger number is not a lifetime.
  private static let maxTtlSeconds: Int64 = 86_400

  public init(servers: [TurnServer], ttlSeconds: Int64) {
    self.servers = servers
    self.ttlSeconds = ttlSeconds
  }

  /// Every username the grant minted, for the release.
  public var usernames: [String] { servers.map(\.username) }

  /// Seconds after receipt when the refresh is due: `ttl_s - 120`, never below 1.
  public var refreshAfterSeconds: Int64 { max(1, ttlSeconds - 120) }

  public var description: String {
    "IceServersGrant(servers: \(servers.count), ttl: \(ttlSeconds))"
  }

  /// The grant in `body`, the body of an `ice-servers` reply, or nil when `ice_transport_policy` is
  /// not `"relay"`, no usable URL is left or a server has no credentials.
  public static func parse(body: String) -> IceServersGrant? {
    guard let object = try? JSONObject(parsing: body),
      let entries = object.optJSONArray("ice_servers")
    else { return nil }
    guard case .string("relay") = object.opt("ice_transport_policy") else { return nil }
    var ttl = object.optLong("ttl_s", fallback: CallConstants.turnTtlSeconds)
    if !(1...maxTtlSeconds).contains(ttl) { ttl = CallConstants.turnTtlSeconds }
    var servers: [TurnServer] = []
    for index in 0..<entries.count {
      guard let entry = entries.optJSONObject(index),
        let urlArray = entry.optJSONArray("urls"),
        case .string(let username) = entry.opt("username"), !username.isEmpty,
        case .string(let credential) = entry.opt("credential"), !credential.isEmpty
      else { continue }
      var urls: [String] = []
      for urlIndex in 0..<urlArray.count {
        if case .string(let url) = urlArray.opt(urlIndex), isTurnURL(url) { urls.append(url) }
      }
      if !urls.isEmpty {
        servers.append(TurnServer(urls: urls, username: username, credential: credential))
      }
    }
    guard !servers.isEmpty else { return nil }
    return IceServersGrant(servers: servers, ttlSeconds: ttl)
  }

  /// True for a `turn:` or `turns:` URL; any other scheme, STUN included, is dropped.
  public static func isTurnURL(_ url: String) -> Bool {
    let lower = url.lowercased()
    return lower.hasPrefix("turn:") || lower.hasPrefix("turns:")
  }
}
