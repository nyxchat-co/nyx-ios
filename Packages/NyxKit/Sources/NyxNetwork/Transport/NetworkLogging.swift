import Foundation
import NyxFoundation

/// The request log of the pinned session: the port of nyx-android's
/// `data/network/interceptor/LoggingInterceptor.kt` as a hook that `PinningDelegate` calls when a
/// task is created, when its metrics are in and when it fails.
///
/// It writes less than Android's interceptor, which logs the full URL, every header value but five
/// and bodies under 4 KiB in debug builds. A blob URL carries a blob id in its path and a signature
/// in its query, a `Location` header a resumable upload session, and a body ciphertext or a
/// message, so each line names the scheme, host and port only, headers by name only, and no body:
/// - `→ GET https://storage.googleapis.com` and `→ Header: Content-Type`, at debug and verbose;
/// - `← 200 GET https://storage.googleapis.com (85ms)`, at debug, and its headers' names;
/// - `← FAILED GET https://storage.googleapis.com (85ms): URLError -1001`, an error, with the
///   error's domain and code only, as a URL error's description names the URL;
/// - a timing line (`NyxLog.performance`) for a request slower than
///   `AppConstants.Logging.performanceThreshold`.
///
/// Since no header value is logged, Android's list of headers to redact (`Authorization`,
/// `X-Auth-Token`, `X-Api-Key`, `Cookie`, `Set-Cookie`) has nothing left to do here.
public enum NetworkLogging {
  /// `scheme://host[:port]` of `url`, in lower case, or `?` when it has no host.
  public static func origin(of url: URL?) -> String {
    guard let url, let host = url.host(percentEncoded: true), !host.isEmpty else { return "?" }
    let scheme = url.scheme?.lowercased() ?? "?"
    let port = url.port.map { ":\($0)" } ?? ""
    return "\(scheme)://\(host.lowercased())\(port)"
  }

  /// Logs `request` going out.
  public static func logRequest(_ request: URLRequest?, log: NyxLog) {
    let method = request?.httpMethod ?? "GET"
    log.debug("→ \(method) \(origin(of: request?.url))")
    for name in (request?.allHTTPHeaderFields ?? [:]).keys.sorted() {
      log.verbose("→ Header: \(name)")
    }
  }

  /// Logs the `response` to `request`, which took `duration`.
  public static func logResponse(
    _ response: HTTPURLResponse,
    to request: URLRequest?,
    duration: Duration,
    log: NyxLog
  ) {
    let method = request?.httpMethod ?? "GET"
    let target = origin(of: response.url ?? request?.url)
    log.debug("← \(response.statusCode) \(method) \(target) (\(milliseconds(duration))ms)")
    for name in response.allHeaderFields.keys.compactMap({ $0 as? String }).sorted() {
      log.verbose("← Header: \(name)")
    }
    if duration > AppConstants.Logging.performanceThreshold {
      log.performance("\(method) \(target)", duration: duration)
    }
  }

  /// Logs `request` failing with `error` after `duration`.
  public static func logFailure(
    _ request: URLRequest?,
    error: any Error,
    duration: Duration,
    log: NyxLog
  ) {
    let method = request?.httpMethod ?? "GET"
    let failure = error as NSError
    let domain = failure.domain == NSURLErrorDomain ? "URLError" : failure.domain
    log.error(
      "← FAILED \(method) \(origin(of: request?.url)) (\(milliseconds(duration))ms): "
        + "\(domain) \(failure.code)"
    )
  }

  private static func milliseconds(_ duration: Duration) -> Int64 {
    duration.components.seconds * 1_000 + duration.components.attoseconds / 1_000_000_000_000_000
  }
}
