import Foundation
import NyxAttachments
import NyxDomain
import NyxNetwork
import NyxProtocol

/// Builds a link preview from a page: the sender's phone fetches it, once, when the user types a
/// link (`docs/protocols/whistles.md`, "Messages, receipts and the ratchet"). Receivers never call
/// this. Nyx-android's `LinkPreviewFetcher`.
///
/// Every error is a nil: no preview, and the message goes as plain text. Nothing here logs a URL,
/// a title or any of the page.
///
/// - **Its own transport.** Nothing is shared with the app's HTTP clients, whose sessions log
///   URLs and keep cookies. The host of each request is resolved here, through `resolver`, and the
///   transport connects only to an address that answer holds (`GuardedDns` refuses any that is not
///   public), so the address that was vetted is the address that is dialled. No cookie, cache or
///   `Referer`; the `User-Agent` of a messenger's preview client (`LinkRequest.userAgent`).
/// - **The URL.** `LinkUrlPolicy`, for the page, for every redirect and for the image. At most
///   `maxRedirects` redirects are followed, by hand, each one re-resolved and re-checked; a fourth
///   is refused.
/// - **The page.** A 200 of `text/html` or `application/xhtml+xml`, read to at most `maxHTMLBytes`
///   while streaming (the rest is not read), decoded as the header says, else the `<meta charset>`,
///   else UTF-8, and scanned by `HeadTagScanner`.
/// - **The image.** The page's `og:image` and its kin, an absolute https URL under the same
///   policy, a 200 whose type is an image, read to at most `maxImageBytes` while streaming (one
///   byte more drops the image, and the preview goes without one). Its bytes must sniff as JPEG,
///   PNG or WebP (first frame only), are decoded by the hardened decoder and come out as a link
///   preview thumbnail JPEG.
/// - **Time.** Each request, redirects and body included, takes at most `callTimeout`; the whole
///   fetch at most `totalTimeout`. The transport bounds the connection and each read.
public struct LinkPreviewFetcher: LinkPreviewSource {
  /// Redirects followed, by hand.
  static let maxRedirects = 3
  /// The most of a page read: 512 KiB. The rest is never read.
  static let maxHTMLBytes = 512 * 1_024
  /// The most of an image read: 2 MiB. One byte more drops the image.
  static let maxImageBytes = 2 * 1_024 * 1_024
  /// Longest a whole fetch, page, redirects and image, may take.
  static let totalTimeout = Duration.seconds(25)
  /// Longest one request may take, from the connection to the last byte read.
  static let callTimeout = Duration.seconds(10)

  private static let redirectCodes: Set<Int> = [301, 302, 303, 307, 308]
  private static let acceptHTML = "text/html"
  private static let acceptImage = "image/jpeg,image/png,image/webp"

  private let resolver: any HostResolver
  private let transport: any LinkTransport
  private let policy: LinkUrlPolicy
  private let makeThumb: @Sendable ([UInt8]) async throws -> [UInt8]?
  private let clock: any Clock<Duration>

  /// - Parameters:
  ///   - resolver: where a host's addresses come from; the composition root hands it a
  ///     `GuardedDns`.
  ///   - makeThumb: the thumbnail of a picture's bytes, or nil when any step refuses.
  init(
    resolver: any HostResolver, transport: any LinkTransport, policy: LinkUrlPolicy,
    makeThumb: @escaping @Sendable ([UInt8]) async throws -> [UInt8]?,
    clock: any Clock<Duration>
  ) {
    self.resolver = resolver
    self.transport = transport
    self.policy = policy
    self.makeThumb = makeThumb
    self.clock = clock
  }

  /// The fetcher the app uses: `resolver`'s answers always pass `GuardedDns`, only port 443 and
  /// named hosts are allowed, no request is sent while `gate` is closed, and the transport is
  /// `NetworkLinkTransport`.
  static func production(
    resolver: any HostResolver,
    transport: any LinkTransport,
    gate: ClearnetGate,
    makeThumb: @escaping @Sendable ([UInt8]) async throws -> [UInt8]?,
    clock: any Clock<Duration>
  ) -> LinkPreviewFetcher {
    LinkPreviewFetcher(
      resolver: GatedHostResolver(gate: gate, resolver: GuardedDns(delegate: resolver)),
      transport: GatedLinkTransport(gate: gate, transport: transport), policy: LinkUrlPolicy(),
      makeThumb: makeThumb, clock: clock)
  }

  /// The app's fetcher: the system's resolver behind `GuardedDns`, the `NetworkLinkTransport`, and
  /// the pictures' thumbnails made by `thumbnailer`.
  public static func production(thumbnailer: LinkPreviewThumbnailer, gate: ClearnetGate)
    -> LinkPreviewFetcher
  {
    production(
      resolver: SystemHostResolver(),
      transport: NetworkLinkTransport(trustedAnchors: nil, clock: ContinuousClock()), gate: gate,
      makeThumb: { try await thumbnailer.thumbnail(of: $0) }, clock: ContinuousClock())
  }

  /// Ends the connections of the fetches under way, as the route turns to Tor.
  public func cancelInFlight() {
    transport.cancelInFlight()
  }

  /// The preview of `url`, or nil when there is none to make.
  ///
  /// - Throws: `CancellationError` only.
  public func fetch(_ url: String) async throws -> LinkPreview? {
    try Task.checkCancellation()
    guard LinkPreviewCodec.isPreviewableUrl(url), let start = LinkURL(url), policy.allows(start)
    else { return nil }
    do {
      return try await withLinkTimeout(Self.totalTimeout, clock: clock) {
        try await build(url, start)
      }
    } catch is CancellationError {
      throw CancellationError()
    } catch {
      return nil
    }
  }

  private func build(_ url: String, _ start: LinkURL) async throws -> LinkPreview? {
    guard let html = try await get(start, accept: Self.acceptHTML, read: readPage) else {
      return nil
    }
    let meta = HeadTagScanner.scan(html)
    guard let title = meta.title else { return nil }
    var thumb: [UInt8]?
    if let image = meta.image.flatMap({ LinkURL($0) }), policy.allows(image) {
      do {
        if let bytes = try await get(image, accept: Self.acceptImage, read: readImage) {
          thumb = try await makeThumb(bytes)
        }
      } catch is CancellationError {
        throw CancellationError()
      } catch {
        // A picture that cannot be had is no reason to lose the title
      }
    }
    return LinkPreview(url: url, title: title, pageDescription: meta.description, thumb: thumb)
  }

  /// What one request came to: the 200's result, or where it redirects.
  private enum Hop<Value: Sendable>: Sendable {
    case redirect(String?)
    case done(Value?)
  }

  /// GETs `start`, following redirects by hand, and hands the 200's `read` result back; nil for
  /// anything else.
  private func get<Value: Sendable>(
    _ start: LinkURL, accept: String,
    read: @escaping @Sendable (LinkResponse) async throws -> Value?
  ) async throws -> Value? {
    var current = start
    var redirects = 0
    while true {
      try Task.checkCancellation()
      let target = current
      // Resolved again at each hop: a redirect is a new host, and each is vetted before it is dialled
      let addresses = try await resolver.resolve(target.host)
      let hop: Hop<Value> = try await withLinkTimeout(Self.callTimeout, clock: clock) {
        let response = try await transport.get(
          LinkRequest(url: target, accept: accept), via: addresses)
        do {
          if Self.redirectCodes.contains(response.head.status) {
            let location = response.head.header("Location")
            await response.body.close()
            return .redirect(location)
          }
          let value = try await read(response)
          await response.body.close()
          return .done(value)
        } catch {
          await response.body.close()
          throw error
        }
      }
      switch hop {
      case .done(let value):
        return value
      case .redirect(let location):
        guard let location, let next = current.resolve(location), redirects < Self.maxRedirects,
          policy.allows(next)
        else { return nil }
        redirects += 1
        current = next
      }
    }
  }

  private func readPage(_ response: LinkResponse) async throws -> String? {
    guard response.head.status == 200, let type = response.head.contentType else { return nil }
    let isHTML =
      (type.type == "text" && type.subtype == "html")
      || (type.type == "application" && type.subtype == "xhtml+xml")
    guard isHTML,
      let bytes = try await response.body.readAtMost(Self.maxHTMLBytes, failOnMore: false)
    else { return nil }
    let name = type.charset.flatMap(PageCharset.name) ?? HeadTagScanner.sniffCharset(bytes)
    return PageCharset.decode(bytes, as: name)
  }

  private func readImage(_ response: LinkResponse) async throws -> [UInt8]? {
    guard response.head.status == 200, response.head.contentType?.type == "image" else {
      return nil
    }
    if let length = response.head.contentLength, length > Self.maxImageBytes { return nil }
    return try await response.body.readAtMost(Self.maxImageBytes, failOnMore: true)
  }
}

/// The text encodings a page may name, by the IANA names Java and `CFString` both know.
enum PageCharset {
  /// `name` when it names an encoding this build reads, else nil.
  static func name(_ name: String) -> String? {
    encoding(of: name) == nil ? nil : name
  }

  /// `bytes` as text in the encoding `name` names, UTF-8 when there is none. Bytes that are not
  /// valid in the encoding are read as UTF-8 with the replacement character instead.
  static func decode(_ bytes: [UInt8], as name: String?) -> String {
    if let name, let encoding = encoding(of: name),
      let text = String(bytes: bytes, encoding: encoding)
    {
      return text
    }
    return String(decoding: bytes, as: UTF8.self)
  }

  private static func encoding(of name: String) -> String.Encoding? {
    let converted = CFStringConvertIANACharSetNameToEncoding(name as CFString)
    guard converted != kCFStringEncodingInvalidId else { return nil }
    return String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(converted))
  }
}
