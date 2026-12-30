import NyxFixtures
import NyxFoundation
import NyxNetwork
import NyxOnion
import NyxTestSupport
import NyxTor
import os

@testable import NyxWhistle

/// A `MainTor` that stays in the status it was given and counts the holds given back.
final class StillTor: MainTor {
  private let released = OSAllocatedUnfairLock(initialState: 0)
  let status: TorStatus
  let route: TorRoute

  /// A client runs unless `route` says none does.
  init(_ status: TorStatus, route: TorRoute = TorRoute(via: TorBridgeSetting.none)) {
    self.status = status
    self.route = route
  }

  var releases: Int { released.withLock { $0 } }

  func statusUpdates() -> AsyncStream<TorStatus> {
    let status = status
    return AsyncStream { $0.yield(status) }
  }

  func start(choice: @Sendable () async throws -> TorBridgeChoice, hold: TorHold?) async throws
    -> TorStatus
  { status }

  func release(_ hold: TorHold) async { released.withLock { $0 += 1 } }

  func setDormant(_ dormant: Bool) async {}
}

/// The main account's route over `tor`, with ports that note the keys asked for.
func mainOnionRoute(
  tor: StillTor, ports: RecordingPorts = RecordingPorts(), hosts: OnionHosts = OnionFixtures.hosts,
  clock: any Clock<Duration> = ContinuousClock()
) -> MainOnionRoute {
  MainOnionRoute(
    tor: tor, bridges: { TorBridgeChoice() }, torHttp: TorHttp(ports: ports, onionHosts: hosts),
    onionHosts: hosts, clock: clock, log: NyxLog(.whistles))
}
