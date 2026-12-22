import Foundation
import NyxProtocol
import UIKit

/// Whether the process is in the foreground, as the connectivity repository and the attachment
/// transfers hear it: Android's `ProcessLifecycleOwner` with a `DefaultLifecycleObserver`.
public protocol ProcessLifecycle: Sendable {
  /// Calls `onChange(true)` once at the start when the process is in the foreground already, then
  /// `onChange(true)` on each return to the foreground and `onChange(false)` each time it leaves
  /// it, for the life of the process.
  func observe(_ onChange: @escaping @Sendable (Bool) -> Void)
}

/// The app's `ProcessLifecycle`: `UIApplication`'s foreground and background notifications, on
/// the main thread, where `UIApplication` may be read; `onChange` always runs there, the first
/// call included. Android's `ON_START` is `willEnterForegroundNotification`, and `ON_STOP` is
/// `didEnterBackgroundNotification`. The one owner of these notifications:
/// `ApplicationLifecycleSource` builds on it.
public struct ApplicationProcessLifecycle: ProcessLifecycle {
  public init() {}

  public func observe(_ onChange: @escaping @Sendable (Bool) -> Void) {
    Task { @MainActor in
      let center = NotificationCenter.default
      _ = center.addObserver(
        forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main
      ) { _ in onChange(true) }
      _ = center.addObserver(
        forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main
      ) { _ in onChange(false) }
      if UIApplication.shared.applicationState != .background { onChange(true) }
    }
  }
}

/// Whether the internet answers an HTTP request: the fallback of the connectivity check for a path
/// the system neither validates nor reports down.
protocol InternetReachability: Sendable {
  /// True when the request got a 200; false on any other status, a failure or a timeout.
  func isReachable() async -> Bool
}

/// The app's `InternetReachability`: `GET /health` on the mediator origin, over the app's pinned
/// session and nowhere else, with 8 s to answer. It is the connectivity check's second opinion for
/// a path the system has not validated; no third-party host is ever asked, so the probe names
/// nothing but the server the app talks to anyway. A redirect is not followed (the pinned session
/// refuses every one), and only a `200` counts. A build with no mediator origin cannot probe:
/// `isReachable()` is false.
///
/// While all chats go through Tor the probe sends nothing and answers true: the mediator is not
/// reached over the clearnet then, so a `/health` answer would say nothing about the route in use,
/// and the dial waits for Tor itself.
final class MediatorHealthProbe: InternetReachability {
  static let path = "/health"

  /// Android's `CONNECTIVITY_TIMEOUT_MS`, for the connect and the read alike.
  static let timeout: Duration = .seconds(8)

  private let session: URLSession
  private let originConfig: MediatorOriginConfig
  private let gate: ClearnetGate

  init(session: URLSession, originConfig: MediatorOriginConfig, gate: ClearnetGate) {
    self.session = session
    self.originConfig = originConfig
    self.gate = gate
  }

  /// `<mediator origin>/health`, or nil when the build resolved no origin or one that is not
  /// HTTPS.
  func url() -> URL? {
    guard let origin = originConfig.origin, var components = URLComponents(string: origin),
      components.scheme?.lowercased() == "https", components.host?.isEmpty == false
    else { return nil }
    components.path = Self.path
    components.query = nil
    components.fragment = nil
    return components.url
  }

  func isReachable() async -> Bool {
    if gate.isClosed { return true }
    guard let url = url() else { return false }
    var request = URLRequest(url: url)
    request.httpMethod = "GET"
    request.timeoutInterval = NetworkConfig.seconds(Self.timeout)
    request.cachePolicy = .reloadIgnoringLocalCacheData
    do {
      // Only the status counts: the body is not read
      let (bytes, response) = try await session.bytes(for: request)
      bytes.task.cancel()
      return (response as? HTTPURLResponse)?.statusCode == 200
    } catch {
      return false
    }
  }
}
