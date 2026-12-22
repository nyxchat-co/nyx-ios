import NyxTestSupport
import Testing
import os

@testable import NyxNetwork

/// `RoutedMediatorDialer`: nyx-android's `MediatorSocketDialerTest`, the route half.
@Suite(.timeLimit(.minutes(1)))
struct RoutedMediatorDialerTests {
  private struct Dial: MediatorDial {
    let route: MediatorRoute

    func open() -> any WebSocketTransport { FakeWebSocketTransport() }
  }

  private final class StubDialer: MediatorSocketDialer {
    private let counts = OSAllocatedUnfairLock(initialState: (prepares: 0, releases: 0, ends: 0))
    private let route: MediatorRoute

    init(_ route: MediatorRoute) { self.route = route }

    var prepares: Int { counts.withLock { $0.prepares } }
    var releases: Int { counts.withLock { $0.releases } }
    var ends: Int { counts.withLock { $0.ends } }

    func prepare(attempt: Int) async -> (any MediatorDial)? {
      counts.withLock { $0.prepares += 1 }
      return Dial(route: route)
    }

    func endSession() { counts.withLock { $0.ends += 1 } }

    func release() async { counts.withLock { $0.releases += 1 } }
  }

  private let preferences = FlakyAutoDownloadPreferences()
  private let clearnet = StubDialer(.clearnet)
  private let onion = StubDialer(.onion)

  private func dialer() -> RoutedMediatorDialer {
    RoutedMediatorDialer(
      route: MediatorRouteStore.chosen(preferences: preferences), clearnet: clearnet, onion: onion)
  }

  @Test("each dial takes the route of that moment, and a clearnet dial gives back the onion hold")
  func choosesPerDial() async {
    let routed = dialer()

    #expect(await routed.prepare(attempt: 0)?.route == .clearnet)
    #expect(onion.releases == 1)

    MediatorRouteStore(preferences: preferences).setLevel(.tor)
    let tor = RoutedMediatorDialer(
      route: MediatorRouteStore(preferences: preferences), clearnet: clearnet, onion: onion)
    #expect(await tor.prepare(attempt: 0)?.route == .onion)
    #expect(clearnet.prepares == 1)
    #expect(onion.releases == 1)
  }

  @Test("a setting that cannot be read dials the onion route, never the clearnet")
  func unreadableSettingDialsOnion() async {
    preferences.unreadable(MediatorRouteStore.keyPrivacyLevel)

    let unreadable = RoutedMediatorDialer(
      route: MediatorRouteStore(preferences: preferences), clearnet: clearnet, onion: onion)

    #expect(await unreadable.prepare(attempt: 0)?.route == .onion)
    #expect(clearnet.prepares == 0)
  }

  @Test("the end of a session and a release reach the onion route only")
  func endsGoToTheOnion() async {
    let routed = dialer()

    routed.endSession()
    await routed.release()

    #expect(onion.ends == 1)
    #expect(onion.releases == 1)
    #expect(clearnet.ends == 0)
    #expect(clearnet.releases == 0)
  }
}
