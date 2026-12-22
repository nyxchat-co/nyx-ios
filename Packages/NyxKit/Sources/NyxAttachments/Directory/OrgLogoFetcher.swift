import CoreGraphics
import Foundation
import NyxFoundation
import NyxNetwork
import NyxProtocol
import os

/// Fetches an organisation's logo, the way nothing else in the app is fetched.
///
/// The logo bytes are not signed (`docs/protocols/whistles.md`, "Signed directory"), so what
/// arrives is untrusted, and a request for one names the organisation the device is looking at. So:
/// - **Where.** The directory lists a logo as a URL, and only an `https` URL at the mediator origin
///   (`MediatorOriginConfig`), host and port, is taken; any other URL fails before a connection
///   opens. The request itself goes over Tor to the mediator's onion service
///   (`DirectoryTransport`), by the path of that URL: never to the mediator's clearnet host from the
///   phone's own address, which would show the mediator the organisation next to the address a
///   whistle connects from.
/// - **No redirect.** None is followed; a `3xx` is a failure.
/// - **Size.** At most `maxBytes`: a `Content-Length` over it is refused before a byte is read, and
///   a body is read no further than one byte past it.
/// - **Format.** JPEG or PNG by the first bytes, whatever `Content-Type` says; anything else is
///   refused before it reaches a decoder.
/// - **Decoder.** The bytes go through `HardenedImageDecoder`, behind its caps and its timeout, and
///   only its pixels come back.
/// - **Missing logos.** A `404` is remembered for the life of the process, so a logo the mediator
///   does not have is not asked for again; nothing else is, and the app lock leaves it alone.
/// - **Nothing on disk.** The request is never cached by the URL loading system. The decoded
///   picture is kept in memory, by URL and size (`OrgLogoCache`), so a picture that comes back
///   into view is not asked for again; the app lock empties it.
///
/// Android restricts the logos of organisations this way and leaves a person's picture to its
/// image loader; iOS sends the avatars through here too, so no picture is fetched from a host
/// the mediator does not own (`docs/parity.md`).
///
/// A failure of any kind is nil, with nothing logged but its reason: no URL reaches a log.
public final class OrgLogoFetcher: Sendable {
  /// The most a logo may be: 256 KiB.
  public static let maxBytes = 256 * 1024

  /// The longest side a logo is decoded to: the decoder's own cap on an image's side is far past
  /// anything an avatar is drawn at.
  static let maxSide = 1_024

  /// Why a logo was not shown. The reason only, never the URL.
  enum Refusal: String, Error, Sendable {
    /// The URL is not `https` on the mediator origin.
    case refused
    /// Anything but a `200`: a redirect included.
    case status
    /// A `404`: the mediator has no logo at the URL.
    case notFound
    /// More than `maxBytes`.
    case tooLarge
    /// Not a JPEG or a PNG, or not decodable.
    case format
  }

  private let transport: any DirectoryTransport
  private let originConfig: MediatorOriginConfig
  private let decoder: HardenedImageDecoder
  private let cache: OrgLogoCache
  private let log: NyxLog

  /// The app's fetcher, over `transport`, keeping what it fetches in `cache`.
  public convenience init(
    transport: any DirectoryTransport, originConfig: MediatorOriginConfig,
    decoder: HardenedImageDecoder, cache: OrgLogoCache
  ) {
    self.init(
      transport: transport, originConfig: originConfig, decoder: decoder, cache: cache,
      log: NyxLog(.whistles))
  }

  init(
    transport: any DirectoryTransport, originConfig: MediatorOriginConfig,
    decoder: HardenedImageDecoder, cache: OrgLogoCache = OrgLogoCache(), log: NyxLog
  ) {
    self.transport = transport
    self.originConfig = originConfig
    self.decoder = decoder
    self.cache = cache
    self.log = log
  }

  /// The longest side a logo asked at `maxPixelSize` is decoded to.
  private static func side(_ maxPixelSize: Int) -> Int {
    min(max(1, maxPixelSize), maxSide)
  }

  /// The logo at `url` as `logo(at:maxPixelSize:)` would give it, when it was fetched before and is
  /// still in memory; nil otherwise. Sends nothing.
  public func cachedLogo(at url: URL, maxPixelSize: Int) -> CGImage? {
    cache.image(for: url, side: Self.side(maxPixelSize))
  }

  /// The logo at `url`, decoded to at most `maxPixelSize` pixels along its longer side, or nil for
  /// any refusal or failure. One fetched before, and still in memory, is not fetched again.
  public func logo(at url: URL, maxPixelSize: Int) async -> CGImage? {
    if let kept = cachedLogo(at: url, maxPixelSize: maxPixelSize) { return kept }
    if cache.isMissing(url) { return nil }
    do {
      let image = try await fetch(url, side: Self.side(maxPixelSize))
      cache.put(image, for: url, side: Self.side(maxPixelSize))
      return image
    } catch let refusal as Refusal {
      if refusal == .notFound { cache.markMissing(url) }
      log.warning("Organisation logo not shown: \(refusal.rawValue)")
      return nil
    } catch {
      return nil
    }
  }

  private func fetch(_ url: URL, side: Int) async throws -> CGImage {
    guard let target = allowed(url),
      let parts = URLComponents(url: target, resolvingAgainstBaseURL: false)
    else { throw Refusal.refused }
    let path = parts.percentEncodedPath + (parts.percentEncodedQuery.map { "?\($0)" } ?? "")

    let bytes = try await transport.get(path: path, headers: ["Accept": "image/jpeg, image/png"]) {
      response, stream in
      if response.statusCode == 404 { throw Refusal.notFound }
      guard response.statusCode == 200 else { throw Refusal.status }
      if response.expectedContentLength > Int64(Self.maxBytes) { throw Refusal.tooLarge }

      var bytes = [UInt8]()
      for try await byte in stream {
        // One byte past the cap is enough to know
        if bytes.count >= Self.maxBytes { throw Refusal.tooLarge }
        bytes.append(byte)
      }
      return bytes
    }
    guard let source = ImageSource.of(Data(bytes)) else { throw Refusal.format }
    guard
      case .decoded(let image) = try await decoder.decode(
        source, kind: .image, targetWidth: side, targetHeight: side)
    else { throw Refusal.format }
    return image
  }

  /// `url` when it is `https` on the mediator origin, host and port: the origin of the build, and no
  /// other.
  private func allowed(_ url: URL) -> URL? {
    guard let origin = originConfig.origin.flatMap({ URL(string: $0) }),
      let origin = Self.httpsOrigin(origin), let candidate = Self.httpsOrigin(url),
      origin == candidate
    else { return nil }
    return url
  }

  private struct Origin: Equatable {
    let host: String
    let port: Int
  }

  private static func httpsOrigin(_ url: URL) -> Origin? {
    guard url.scheme?.lowercased() == "https", url.user == nil, url.password == nil,
      let host = url.host(percentEncoded: false), !host.isEmpty
    else { return nil }
    return Origin(host: host.lowercased(), port: url.port ?? 443)
  }
}
