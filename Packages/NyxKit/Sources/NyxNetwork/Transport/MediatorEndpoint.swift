import Foundation
import NyxProtocol

/// Where the mediator is and who it is: the WebSocket URL and the mediator's DID, which nyx-android
/// builds into `BuildConfig.BASE_URL_WEBSOCKET` and `BuildConfig.FIXED_MEDIATOR_DID` from the
/// `.env` file of its checkout.
///
/// Neither is a secret, but neither is in the source either: the app reads them from its
/// `Info.plist`, under `NyxMediatorWebSocketURL` and `NyxMediatorDID`, which the build fills in
/// from build settings of the same meaning (`BASE_URL_WEBSOCKET`, `FIXED_MEDIATOR_DID`) set in
/// `Config/Mediator.xcconfig`, which is not committed and which `Config/Base.xcconfig` includes. A
/// build without them has no endpoint: the socket does not dial, and the directory, which reads its
/// origin from the same URL (`MediatorOriginConfig`), is unavailable.
public struct MediatorEndpoint: Sendable, Hashable, CustomStringConvertible, CustomReflectable {
  /// The `Info.plist` key of the WebSocket URL.
  public static let webSocketURLKey = "NyxMediatorWebSocketURL"

  /// The `Info.plist` key of the mediator's DID.
  public static let mediatorDIDKey = "NyxMediatorDID"

  /// The URL the socket dials: `wss` or `ws`, with a host.
  public let webSocketURL: URL

  /// The mediator's DID: the recipient of the AUTH, of every control frame and of our ACKs.
  public let mediatorDID: String

  /// The endpoint of `webSocketURL` and `mediatorDID`, or nil when the URL is not a `wss` or `ws`
  /// URL with a host, or the DID is blank. Surrounding whitespace is dropped from both, as a build
  /// setting can carry it.
  public init?(webSocketURL: String, mediatorDID: String) {
    let text = webSocketURL.trimmingCharacters(in: .whitespacesAndNewlines)
    let did = mediatorDID.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !did.isEmpty, let url = URL(string: text),
      let scheme = url.scheme?.lowercased(), scheme == "wss" || scheme == "ws",
      let host = url.host(percentEncoded: true), !host.isEmpty
    else { return nil }
    self.webSocketURL = url
    self.mediatorDID = did
  }

  /// The endpoint in `info`, an `Info.plist` dictionary, or nil when either key is missing or its
  /// value is refused (`init(webSocketURL:mediatorDID:)`).
  public init?(info: [String: Any]?) {
    guard let url = info?[Self.webSocketURLKey] as? String,
      let did = info?[Self.mediatorDIDKey] as? String
    else { return nil }
    self.init(webSocketURL: url, mediatorDID: did)
  }

  /// The endpoint of `bundle`'s `Info.plist`, the app's by default.
  public static func fromBundle(_ bundle: Bundle = .main) -> MediatorEndpoint? {
    MediatorEndpoint(info: bundle.infoDictionary)
  }

  /// The mediator's HTTP origin, which the directory reads (`MediatorOrigin.fromWebSocketUrl`):
  /// `https://host[:port]` for a `wss` URL, `http://` for `ws`.
  public var originConfig: MediatorOriginConfig {
    MediatorOriginConfig(origin: try? MediatorOrigin.fromWebSocketUrl(webSocketURL.absoluteString))
  }

  /// The scheme and the host; never the DID.
  public var description: String { NetworkLogging.origin(of: webSocketURL) }

  /// The description alone, so a dump names no DID either.
  public var customMirror: Mirror {
    Mirror(self, children: ["origin": description], displayStyle: .struct)
  }
}
