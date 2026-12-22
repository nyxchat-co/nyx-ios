/// Derives the mediator's HTTP origin from the WebSocket URL the app is already configured with.
///
/// There is deliberately only one host in the configuration. The WebSocket URL
/// (`wss://host[:port]/ws`) is already certificate-pinned and already the mediator, and the signed
/// directory plus every organisation logo are served from that same origin
/// (`docs/protocols/whistles.md`, "Signed directory"). A second configurable base URL would let a
/// build point logos and directory at a host the pinning does not cover.
///
/// The path is dropped on purpose: `/ws` is the socket endpoint, and the directory lives at
/// `/orgs` on the origin.
public enum MediatorOrigin {
  /// `wss://host[:port]/ws` to `https://host[:port]`, `ws://…` to `http://…`.
  ///
  /// The URL is trimmed of Kotlin's whitespace and read as `java.net.URI` reads it on Android
  /// (`JavaURI`): the host as written, an IPv6 literal with its brackets, a user info dropped. The
  /// result never carries a trailing slash, so callers append `/orgs` directly.
  ///
  /// - Throws: `MediatorOriginError` when `webSocketUrl` is blank, is not a URI, has no host, or
  ///   uses a scheme other than ws or wss (http and https are accepted as they are, so a
  ///   misconfigured but harmless value still resolves).
  public static func fromWebSocketUrl(_ webSocketUrl: String) throws(MediatorOriginError) -> String
  {
    let trimmed = String(JavaText.kotlinTrim(webSocketUrl))
    guard !trimmed.isEmpty else { throw .notConfigured }

    let uri: JavaURI
    do {
      uri = try JavaURI(trimmed)
    } catch {
      throw .notAValidURI
    }

    let scheme: String
    switch uri.scheme.map(JavaText.kotlinLowercase) {
    case "wss", "https": scheme = "https"
    case "ws", "http": scheme = "http"
    default: throw .unsupportedScheme
    }

    guard let host = uri.host, !host.isEmpty else { throw .noHost }

    return uri.port == -1 ? "\(scheme)://\(host)" : "\(scheme)://\(host):\(uri.port)"
  }

  /// True when the origin of `endpoint`, the service endpoint of a DID document, is `origin`, the
  /// mediator origin of this build: the same scheme, host and port, compared without case and with
  /// a default port written out or left off alike. The path is not part of an origin and is
  /// ignored, and a WebSocket scheme stands for its HTTP one (`ws` for `http`, `wss` for `https`),
  /// as in `fromWebSocketUrl(_:)`: the organisation gateway writes its DIDs' endpoint as the
  /// mediator's socket URL (`wss://host/ws`), Android and iOS as the bare `https://host`. An
  /// endpoint with a query, a fragment or user info never matches, and neither does anything when
  /// `origin` is nil, a build whose mediator did not resolve. nyx-android's
  /// `MediatorOrigin.matches`.
  public static func matches(_ endpoint: String, origin: String?) -> Bool {
    guard let origin, let ours = originParts(origin), let theirs = originParts(endpoint) else {
      return false
    }
    return ours == theirs
  }

  /// HTTP scheme, host and effective port of the origin of `value`, or nil when it names none a DID
  /// endpoint may.
  private static func originParts(_ value: String) -> OriginParts? {
    guard let uri = try? JavaURI(String(JavaText.kotlinTrim(value))) else { return nil }
    let scheme: String
    switch uri.scheme.map(JavaText.kotlinLowercase) {
    case "https", "wss": scheme = "https"
    case "http", "ws": scheme = "http"
    default: return nil
    }
    guard let host = uri.host.map(JavaText.kotlinLowercase), !host.isEmpty else { return nil }
    if uri.rawAuthority?.contains("@") == true || uri.rawQuery != nil || uri.rawFragment != nil {
      return nil
    }
    let port = uri.port != -1 ? uri.port : (scheme == "https" ? 443 : 80)
    return OriginParts(scheme: scheme, host: host, port: port)
  }

  private struct OriginParts: Equatable {
    let scheme: String
    let host: String
    let port: Int32
  }
}

/// Why `MediatorOrigin.fromWebSocketUrl` refused a URL: nyx-android's `IllegalArgumentException`s,
/// one case per message. None carries the URL.
public enum MediatorOriginError: Error, Equatable, Sendable, CustomStringConvertible {
  /// The URL is empty or whitespace.
  case notConfigured

  /// `java.net.URI` refuses it. This includes the `NumberFormatException` Android's parser lets
  /// through for an IPv6 literal with an IPv4 part beyond an `int`, which reaches Android's caller
  /// as an `IllegalArgumentException` of its own.
  case notAValidURI

  /// A scheme other than ws, wss, http or https, or none.
  case unsupportedScheme

  /// No host, as for `wss:///ws`, or an authority that is a registry name rather than a host.
  case noHost

  public var description: String {
    switch self {
    case .notConfigured: "WebSocket URL is not configured"
    case .notAValidURI: "WebSocket URL is not a valid URI"
    case .unsupportedScheme: "Unsupported WebSocket scheme"
    case .noHost: "WebSocket URL has no host"
    }
  }
}

/// The mediator origin this build resolved, or nil when it could not be resolved: nyx-android's
/// `MediatorOriginConfig`.
///
/// A holder rather than a bare optional, and deliberately not something that throws where the app
/// is put together: the WebSocket URL comes from the build's configuration, so a build without one
/// would otherwise fail every screen, including those that have nothing to do with whistles. A nil
/// origin degrades to "the directory is unavailable", which is a state the UI already handles.
public struct MediatorOriginConfig: Sendable, Hashable {
  public let origin: String?

  public init(origin: String?) {
    self.origin = origin
  }
}
