import Foundation
import NyxFoundation
import NyxOnion

/// The network configuration the pinned session is built with: the port of nyx-android's
/// `data/network/NetworkConfig.kt` and of the client options of `NetworkModule.provideOkHttpClient`.
///
/// There is no REST base URL: the app talks to the mediator over the WebSocket of
/// `MediatorEndpoint`, so what is left is the timeout and pinning policy and the headers every
/// request carries.
public enum NetworkConfig {
  /// How long a connection may take to open.
  public static let connectTimeout = AppConstants.Network.connectTimeout

  /// How long a request may wait for its next bytes.
  public static let readTimeout = AppConstants.Network.readTimeout

  /// How long a write may take.
  public static let writeTimeout = AppConstants.Network.writeTimeout

  /// The `X-Requested-With` header every request carries, as Android's security headers
  /// interceptor sets it.
  public static let requestedWith = "XMLHttpRequest"

  /// Whether the session pins certificates. Android pins in release builds only
  /// (`!BuildConfig.DEBUG`); iOS pins in every build, through ATS and through `PinningDelegate`.
  public static func shouldEnableCertificatePinning() -> Bool { true }

  /// The `User-Agent` of every request, the one `TorHttp` sends over Tor: the app's version would
  /// tell the mediator which build of which phone this is, and tell all of one phone's links apart
  /// from the rest after an update.
  public static let userAgent = "nyx"

  /// The configuration of the pinned session.
  ///
  /// - Ephemeral, with no cookie store, no cache and no credential store: OkHttp keeps no cookie
  ///   jar and no cache unless asked to.
  /// - `timeoutIntervalForRequest` is `readTimeout`. URLSession has no separate connect and write
  ///   timeouts; its request timeout covers a connection that does not open and a request that
  ///   stops moving, as OkHttp's connect, read and write timeouts do between them, and the
  ///   mediator pings every socket every 20 s, so an open socket is never idle that long.
  /// - Every request carries `User-Agent` (`userAgent`) and `X-Requested-With`.
  /// - A request for a `.onion` name is refused before the system resolver is asked
  ///   (`OnionNameRefusal`): Android's `NoOnionDns`. Only Tor resolves one, behind `TorHttp`.
  /// - Connections wait for no network (`waitsForConnectivity` false): a dial without one fails at
  ///   once and the dial loop retries, as OkHttp's does.
  public static func sessionConfiguration(userAgent: String = NetworkConfig.userAgent)
    -> URLSessionConfiguration
  {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.httpCookieStorage = nil
    configuration.httpShouldSetCookies = false
    configuration.urlCredentialStorage = nil
    configuration.urlCache = nil
    configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
    configuration.timeoutIntervalForRequest = seconds(readTimeout)
    configuration.waitsForConnectivity = false
    OnionNameRefusal.install(in: configuration)
    configuration.httpAdditionalHeaders = [
      "User-Agent": userAgent,
      "X-Requested-With": requestedWith,
    ]
    return configuration
  }

  /// `duration` in seconds.
  static func seconds(_ duration: Duration) -> TimeInterval {
    TimeInterval(duration.components.seconds)
      + TimeInterval(duration.components.attoseconds) / 1e18
  }
}
