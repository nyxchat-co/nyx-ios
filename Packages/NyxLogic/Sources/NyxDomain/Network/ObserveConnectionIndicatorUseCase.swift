import NyxFoundation
import os

/// What the connection strip shows.
///
/// The strip answers one question: can the app reach the mediator right now. The authenticated
/// socket answers it (`WebSocketRepository.isConnected`); the system's network status only picks
/// the wording while the socket is down, so a network the system calls dead never hides a socket
/// that works, and a network it calls fine never hides one that does not. A socket that is neither
/// authenticated nor being dialled is down on purpose (a maximum-level phone whose chats all ride
/// mailbox links), so it shows nothing while the network is there. Nothing shows without an
/// open session: a locked app holds no socket on purpose. Nor does it show on a phone whose account
/// moved to another (`AccountSupersededRepository.isSuperseded`): that phone never dials again, so
/// no connection is coming.
///
/// A strip that appears waits `showAfter` of an unbroken outage first, so a redial or a short drop
/// does not flash it; it goes the moment the socket is back, and a change of its wording while it
/// shows is not delayed. The route (clearnet or Tor) is no input: a Tor circuit that is still
/// building leaves the socket down, which the strip says as "Connecting…".
public struct ObserveConnectionIndicatorUseCase: Sendable {
  private let webSocketRepository: any WebSocketRepository
  private let networkConnectivityRepository: any NetworkConnectivityRepository
  private let observeSessionOpen: @Sendable () -> AsyncStream<Bool>
  private let accountSupersededRepository: any AccountSupersededRepository
  private let clock: any Clock<Duration>

  /// `observeSessionOpen` is `AuthenticationStateManager.observeIsAuthenticated()`.
  public init(
    webSocketRepository: any WebSocketRepository,
    networkConnectivityRepository: any NetworkConnectivityRepository,
    observeSessionOpen: @escaping @Sendable () -> AsyncStream<Bool>,
    accountSupersededRepository: any AccountSupersededRepository,
    clock: any Clock<Duration> = ContinuousClock()
  ) {
    self.webSocketRepository = webSocketRepository
    self.networkConnectivityRepository = networkConnectivityRepository
    self.observeSessionOpen = observeSessionOpen
    self.accountSupersededRepository = accountSupersededRepository
    self.clock = clock
  }

  /// The strip's wording for one reading of the five states, before any delay.
  static func indicator(
    socketConnected: Bool, socketDialling: Bool, network: NetworkStatus, sessionOpen: Bool,
    superseded: Bool
  ) -> ConnectionIndicator {
    if !sessionOpen || socketConnected || superseded { return .hidden }
    if !socketDialling && network != .noConnection { return .hidden }
    return network == .noConnection ? .waitingForNetwork : .connecting
  }

  /// The strip, hidden to start with and then each change, until the caller stops reading.
  public func callAsFunction(
    showAfter: Duration = AppConstants.WebSocket.connectionStripDelay
  ) -> AsyncStream<ConnectionIndicator> {
    let readings = readings()
    let clock = clock
    return AsyncStream(ConnectionIndicator.self) { continuation in
      continuation.yield(.hidden)
      let lock = OSAllocatedUnfairLock(initialState: Strip())
      let task = Task {
        for await reading in readings {
          lock.withLock { strip in
            strip.latest = reading
            if reading == .hidden || strip.shown != .hidden {
              strip.pending?.cancel()
              strip.pending = nil
              if strip.shown != reading {
                strip.shown = reading
                continuation.yield(reading)
              }
            } else if strip.pending == nil {
              // One delay per outage: a new wording while it runs only changes what it will show
              strip.pending = Task {
                guard (try? await clock.sleep(for: showAfter)) != nil else { return }
                lock.withLock { strip in
                  strip.pending = nil
                  if strip.latest != strip.shown {
                    strip.shown = strip.latest
                    continuation.yield(strip.latest)
                  }
                }
              }
            }
          }
        }
        continuation.finish()
      }
      continuation.onTermination = { _ in
        task.cancel()
        lock.withLock { $0.pending?.cancel() }
      }
    }
  }

  /// What the strip shows, the wording last read, and the delay that is still running.
  private struct Strip: Sendable {
    var shown = ConnectionIndicator.hidden
    var latest = ConnectionIndicator.hidden
    var pending: Task<Void, Never>?
  }

  /// The five states combined, once each has a value, and again at each change of the wording.
  private func readings() -> AsyncStream<ConnectionIndicator> {
    let sockets = webSocketRepository.observeIsConnected()
    let dialling = webSocketRepository.observeIsDialling()
    let networks = networkConnectivityRepository.observeNetworkStatus()
    let sessions = observeSessionOpen()
    let superseded = accountSupersededRepository.observeIsSuperseded()
    return AsyncStream { continuation in
      let latest = OSAllocatedUnfairLock(initialState: Latest())
      let update: @Sendable (@Sendable (inout Latest) -> Void) -> Void = { change in
        latest.withLock { latest in
          change(&latest)
          guard let reading = latest.reading, reading != latest.yielded else { return }
          latest.yielded = reading
          continuation.yield(reading)
        }
      }
      let task = Task {
        await withTaskGroup(of: Void.self) { group in
          group.addTask { for await value in sockets { update { $0.socket = value } } }
          group.addTask { for await value in dialling { update { $0.dialling = value } } }
          group.addTask { for await value in networks { update { $0.network = value } } }
          group.addTask { for await value in sessions { update { $0.session = value } } }
          group.addTask { for await value in superseded { update { $0.superseded = value } } }
        }
        continuation.finish()
      }
      continuation.onTermination = { _ in task.cancel() }
    }
  }

  /// The last value of each state, and the wording last yielded.
  private struct Latest: Sendable {
    var socket: Bool?
    var dialling: Bool?
    var network: NetworkStatus?
    var session: Bool?
    var superseded: Bool?
    var yielded: ConnectionIndicator?

    var reading: ConnectionIndicator? {
      guard let socket, let dialling, let network, let session, let superseded else { return nil }
      return ObserveConnectionIndicatorUseCase.indicator(
        socketConnected: socket, socketDialling: dialling, network: network, sessionOpen: session,
        superseded: superseded)
    }
  }
}
