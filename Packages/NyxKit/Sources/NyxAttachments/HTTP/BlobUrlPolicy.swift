import Foundation
import NyxFoundation
import NyxProtocol

/// Where the object of a relay grant is: the URL for a grant's `handle`, or nil when it names no
/// object. The main account's is the pinned mediator origin (`BlobUrlPolicy`), a whistle account's
/// the mediator's onion relay.
public protocol BlobRelayUrls: Sendable {
  func relayUrl(_ handle: String) -> URL?
}

/// The URLs the app follows for a blob, and nothing else (`docs/protocols/attachments.md`,
/// "Mediator control frames and transport", "Common client rules", `relay`): the port of
/// nyx-android's `data/attachments/transfer/BlobUrlPolicy.kt`. A grant comes from the mediator,
/// which the design does not trust with where the app connects: the grant's `url` is only checked
/// against `^/blob/v1/[A-Za-z0-9_-]{22}$`, and its handle is then resolved against the pinned
/// mediator origin, so no host from a grant is ever used. The relay is the one transport (`gcs`,
/// which let a grant name Google's storage host, is gone).
///
/// A mediator origin that is not HTTPS gives no relay URL, so every transfer is refused outright.
public struct BlobUrlPolicy: BlobRelayUrls, Sendable {
  private static let schemeHTTPS = "https"
  private static let relayPathPrefix = "/blob/v1/"
  private static let defaultHTTPSPort = 443

  /// A host, in lower case, and a port, the scheme's default when the URL names none: what OkHttp
  /// compares two `HttpUrl`s' origins by.
  private struct Origin: Sendable, Hashable {
    let host: String
    let port: Int
  }

  private let mediator: Origin?

  /// The app's policy: the pinned mediator origin of `originConfig`, or no relay when the build
  /// could not resolve one.
  public init(originConfig: MediatorOriginConfig) {
    self.init(mediatorOrigin: originConfig.origin)
  }

  /// A policy for `mediatorOrigin`, an HTTPS URL, or no relay for nil or one that is not HTTPS.
  init(mediatorOrigin: String?) {
    mediator = mediatorOrigin.flatMap { Self.httpsOrigin($0) }
  }

  /// `<mediator origin>/blob/v1/<handle>`, or nil when `handle` breaks its pattern or the mediator
  /// origin is missing or not HTTPS. The handle is checked before anything is built.
  public func relayUrl(_ handle: String) -> URL? {
    guard Self.isRelayHandle(handle), let mediator else { return nil }
    var components = URLComponents()
    components.scheme = Self.schemeHTTPS
    components.host = mediator.host
    components.port = mediator.port == Self.defaultHTTPSPort ? nil : mediator.port
    components.percentEncodedPath = Self.relayPathPrefix + handle
    return components.url
  }

  /// Whether a request to `url` may leave the app at all: HTTPS, to the mediator origin, by host
  /// and port. The blob session's guard asks this before every request.
  public func isAllowedOrigin(_ url: URL) -> Bool {
    guard let origin = Self.httpsOrigin(of: url) else { return false }
    return origin == mediator
  }

  /// The origin of `text` when it is an HTTPS URL with a host, as OkHttp's `toHttpUrlOrNull()`
  /// and `isHttps` read it.
  private static func httpsOrigin(_ text: String) -> Origin? {
    URL(string: text).flatMap(httpsOrigin(of:))
  }

  private static func httpsOrigin(of url: URL) -> Origin? {
    guard url.scheme?.lowercased() == schemeHTTPS,
      let host = url.host(percentEncoded: false), !host.isEmpty
    else { return nil }
    return Origin(host: host.lowercased(), port: url.port ?? defaultHTTPSPort)
  }

  /// Whether `handle` is a relay handle: 22 characters of `[A-Za-z0-9_-]`.
  public static func isRelayHandle(_ handle: String) -> Bool {
    let units = handle.utf16
    return units.count == BlobId.length && units.allSatisfy(isHandleCharacter)
  }

  /// The handle a relay grant's `url` names, when the whole of it matches
  /// `^/blob/v1/[A-Za-z0-9_-]{22}$`; nil otherwise.
  public static func relayHandleOf(_ grantUrl: String) -> String? {
    let units = Array(grantUrl.utf16)
    let prefix = Array(relayPathPrefix.utf16)
    guard units.count == prefix.count + BlobId.length,
      units.starts(with: prefix),
      units[prefix.count...].allSatisfy(isHandleCharacter)
    else { return nil }
    return String(decoding: units[prefix.count...], as: UTF16.self)
  }

  /// `[A-Za-z0-9_-]`, ASCII only, as Android's regular expression matches it.
  private static func isHandleCharacter(_ unit: UInt16) -> Bool {
    switch unit {
    case 0x41...0x5A, 0x61...0x7A, 0x30...0x39, 0x5F, 0x2D: true
    default: false
    }
  }
}
