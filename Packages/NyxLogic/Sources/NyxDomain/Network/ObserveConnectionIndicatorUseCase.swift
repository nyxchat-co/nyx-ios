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
/// shows is not delayed. The route (clearnet or Tor) does not change the wording here: the words of
/// a wait for Tor are joined to "Connecting…" by the banner, from `MainTorNotice`. They are not
/// held back by `showAfter`: while the notice has words (it is not `.quiet`) a "Connecting…" strip
/// appears at once, since the notice has waited longer already.
public struct ObserveConnectionIndicatorUseCase: Sendable {
  private let webSocketRepository: any WebSocketRepository
  private let networkConnectivityRepository: any NetworkConnectivityRepository
  private let observeSessionOpen: @Sendable () -> AsyncStream<Bool>
  private let accountSupersededRepository: any AccountSupersededRepository
  private let observeMainTorNotice: @Sendable () -> AsyncStream<MainTorNotice?>
  private let clock: any Clock<Duration>

  /// `observeSessionOpen` is `AuthenticationStateManager.observeIsAuthenticated()`, and
  /// `observeMainTorNotice` is `ObserveMainTorNoticeUseCase`.
  public init(
    webSocketRepository: any WebSocketRepository,
    networkConnectivityRepository: any NetworkConnectivityRepository,
    observeSessionOpen: @escaping @Sendable () -> AsyncStream<Bool>,
    accountSupersededRepository: any AccountSupersededRepository,
    observeMainTorNotice: @escaping @Sendable () -> AsyncStream<MainTorNotice?>,
    clock: any Clock<Duration> = ContinuousClock()
  ) {
    self.webSocketRepository = webSocketRepository
    self.networkConnectivityRepository = networkConnectivityRepository
    self.observeSessionOpen = observeSessionOpen
    self.accountSupersededRepository = accountSupersededRepository
    self.observeMainTorNotice = observeMainTorNotice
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
        for await (reading, timedByNotice) in readings {
          lock.withLock { strip in
            strip.latest = reading
            if reading == .hidden || strip.shown != .hidden || timedByNotice {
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

  /// The six states combined, once each has a value, and again at each change of what they say:
  /// the wording, and whether a wait for Tor has already timed it.
  private func readings() -> AsyncStream<(ConnectionIndicator, timedByNotice: Bool)> {
    let sockets = webSocketRepository.observeIsConnected()
    let dialling = webSocketRepository.observeIsDialling()
    let networks = networkConnectivityRepository.observeNetworkStatus()
    let sessions = observeSessionOpen()
    let superseded = accountSupersededRepository.observeIsSuperseded()
    let notices = observeMainTorNotice()
    return AsyncStream { continuation in
      let latest = OSAllocatedUnfairLock(initialState: Latest())
      let update: @Sendable (@Sendable (inout Latest) -> Void) -> Void = { change in
        latest.withLock { latest in
          change(&latest)
          guard let reading = latest.reading, let torWords = latest.torWords else { return }
          // Only "Connecting…" is worded by the notice; "Waiting for network" keeps its delay
          let timed = torWords && reading == .connecting
          guard reading != latest.yielded?.0 || timed != latest.yielded?.1 else { return }
          latest.yielded = (reading, timed)
          continuation.yield((reading, timedByNotice: timed))
        }
      }
      let task = Task {
        await withTaskGroup(of: Void.self) { group in
          group.addTask { for await value in sockets { update { $0.socket = value } } }
          group.addTask { for await value in dialling { update { $0.dialling = value } } }
          group.addTask { for await value in networks { update { $0.network = value } } }
          group.addTask { for await value in sessions { update { $0.session = value } } }
          group.addTask { for await value in superseded { update { $0.superseded = value } } }
          group.addTask {
            for await notice in notices {
              update { $0.torWords = notice != nil && notice != .quiet }
            }
          }
        }
        continuation.finish()
      }
      continuation.onTermination = { _ in task.cancel() }
    }
  }

  /// The last value of each state, and what was last yielded.
  private struct Latest: Sendable {
    var socket: Bool?
    var dialling: Bool?
    var network: NetworkStatus?
    var session: Bool?
    var superseded: Bool?
    /// Whether the notice of a wait for Tor has words to say.
    var torWords: Bool?
    var yielded: (ConnectionIndicator, Bool)?

    var reading: ConnectionIndicator? {
      guard let socket, let dialling, let network, let session, let superseded else { return nil }
      return ObserveConnectionIndicatorUseCase.indicator(
        socketConnected: socket, socketDialling: dialling, network: network, sessionOpen: session,
        superseded: superseded)
    }
  }
}
