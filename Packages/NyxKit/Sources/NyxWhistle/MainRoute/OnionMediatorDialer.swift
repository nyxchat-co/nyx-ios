import Foundation
import NyxDomain
import NyxFoundation
import NyxNetwork
import NyxTor

/// Passes what a `TorSession`'s WebSocket tasks do to the transports made over them.
private struct ReporterObserver: TorWebSocketObserver {
  let reporter: WebSocketTaskReporter

  func opened(_ task: URLSessionTask) { reporter.opened(task) }

  func closed(_ task: URLSessionTask, code: Int, reason: Data?) {
    reporter.closed(task, code: code, reason: reason)
  }

  func completed(_ task: URLSessionTask, error: (any Error)?) {
    reporter.completed(task, error: error)
  }
}

/// The onion route of "Use Tor for all chats": `ws://<onion host>/ws` on the session of
/// `MainOnionRoute.socketSession(observer:)`, once Tor is ready. The host is the build's
/// `attempt % n`-th, so a host that does not answer is followed by the next. Tor that is not ready
/// within `AppConstants.Mediator.onionTorWait` gives no dial and counts as no failed try; the
/// clearnet is never tried, and its session would refuse anyway (`ClearnetGate`).
///
/// The socket is the app's own transport (`URLSessionWebSocketTransport`), over the task of a
/// session whose isolation key is the main socket's.
public struct OnionMediatorDialer: MediatorSocketDialer {
  struct Dial: MediatorDial {
    let session: TorSession
    let reporter: WebSocketTaskReporter
    let url: URL

    var route: MediatorRoute { .onion }

    func open() -> any WebSocketTransport {
      do {
        return reporter.transport(over: try session.webSocketTask(with: url))
      } catch {
        return FailedWebSocketTransport(reason: "Onion dial refused")
      }
    }
  }

  private let onion: MainOnionRoute
  private let log: NyxLog

  public init(onion: MainOnionRoute, log: NyxLog) {
    self.onion = onion
    self.log = log
  }

  public func prepare(attempt: Int) async throws(MediatorRouteNotReady) -> (any MediatorDial)? {
    guard !hosts.isEmpty else { return nil }
    switch await onion.readiness(wait: AppConstants.Mediator.onionTorWait) {
    case .ready: break
    case .notInTime:
      log.info("Tor is not ready - the dial waits")
      throw MediatorRouteNotReady()
    case .notStarted: return nil
    }
    let reporter = WebSocketTaskReporter()
    let session: TorSession
    do {
      session = try await onion.socketSession(observer: ReporterObserver(reporter: reporter))
    } catch is CancellationError {
      return nil
    } catch {
      // The type only: the message of a Tor error can name a port or a key
      log.warning("The onion socket could not be made (\(errorTypeName(error)))")
      return nil
    }
    let host = hosts[((attempt % hosts.count) + hosts.count) % hosts.count]
    guard let url = URL(string: "ws://\(host)/ws") else { return nil }
    return Dial(session: session, reporter: reporter, url: url)
  }

  public func onAuthenticated() { onion.socketAuthenticated() }

  public func endSession() { onion.endSession() }

  public func release() async { await onion.release() }

  private var hosts: [String] { onion.hosts }
}
