import NyxDomain
import NyxFixtures
import NyxFoundation
import NyxNetwork
import NyxOnion
import NyxTestSupport
import NyxTor
import Testing
import os

@testable import NyxWhistle

/// `MediatorRouteController` and the repository over it: nyx-android's `MediatorRouteControllerTest`.
@Suite(.timeLimit(.minutes(1)))
struct MediatorRouteControllerTests {
  private let preferences = FlakyAutoDownloadPreferences()
  private let tor = StillTor(.ready)
  private let events = OSAllocatedUnfairLock(initialState: [String]())

  private func controller(hosts: OnionHosts = OnionFixtures.hosts)
    -> (MediatorRouteController, MediatorRouteStore, MainOnionRoute)
  {
    let store = MediatorRouteStore.chosen(preferences: preferences)
    let onion = mainOnionRoute(tor: tor, hosts: hosts)
    let events = events
    return (
      MediatorRouteController(
        store: store, onion: onion, onionHosts: hosts,
        moveSocket: { events.withLock { $0.append("move") } },
        stopClearnet: { events.withLock { $0.append("stop") } }, log: NyxLog(.whistles)),
      store, onion
    )
  }

  @Test("turning on stores the choice, stops the clearnet requests, then moves the socket")
  func turnOn() {
    let (controller, store, _) = controller()

    #expect(controller.turnOn())

    #expect(store.isTor)
    #expect(events.withLock { $0 } == ["stop", "move"])
  }

  @Test("turning on is Tor all the same when the choice cannot be written, and says so")
  func turnOnUnwritten() {
    let (controller, store, _) = controller()
    preferences.writable(false)

    #expect(!controller.turnOn())

    #expect(store.isTor)
    #expect(events.withLock { $0 } == ["stop", "move"])
  }

  @Test("a build with no onion address cannot turn on: nothing is stored or moved")
  func noOnionAddress() {
    let (controller, store, _) = controller(hosts: .none)

    #expect(!controller.isAvailable)
    #expect(!controller.turnOn())

    #expect(!store.isTor)
    #expect(events.withLock { $0.isEmpty })
  }

  @Test("turning off stores the choice, moves the socket and gives back what Tor held")
  func turnOff() async {
    let (controller, store, onion) = controller()
    _ = controller.turnOn()
    _ = await onion.awaitReady(wait: .seconds(30))

    #expect(await controller.turnOff())

    #expect(!store.isTor)
    #expect(events.withLock { $0 } == ["stop", "move", "move"])
    #expect(tor.releases == 1)
  }

  @Test("an off that cannot be written leaves Tor on, and moves nothing")
  func turnOffUnwritten() async {
    let (controller, store, onion) = controller()
    _ = controller.turnOn()
    _ = await onion.awaitReady(wait: .seconds(30))
    preferences.writable(false)

    #expect(await !controller.turnOff())

    #expect(store.isTor)
    #expect(events.withLock { $0 } == ["stop", "move"])
    #expect(tor.releases == 0)
  }

  @Test("the repository turns the route on and off through the controller and follows the store")
  func repository() async {
    let (controller, store, _) = controller()
    let repository = MediatorRouteRepositoryImpl(store: store, controller: controller)
    var changes = repository.torForAll().makeAsyncIterator()
    #expect(await changes.next() == false)

    #expect(await repository.setPrivacyLevel(.tor))
    #expect(repository.isTorForAll)
    #expect(await changes.next() == true)

    #expect(await repository.setPrivacyLevel(.standard))
    #expect(!repository.isTorForAll)
    #expect(await changes.next() == false)
    #expect(repository.isAvailable)
  }

  @Test("the level left through the offer is stored by the write that turns the route off")
  func leaving() async {
    let (controller, store, _) = controller()
    let repository = MediatorRouteRepositoryImpl(store: store, controller: controller)
    #expect(await repository.setPrivacyLevel(.tor))
    let before = preferences.writes.count

    #expect(await repository.setPrivacyLevel(.standard, leaving: .tor))

    let written = preferences.writes.dropFirst(before).filter {
      $0[MediatorRouteStore.keyPrivacyLevel] != nil
    }
    #expect(written.count == 1)
    #expect(written.first?[MediatorRouteStore.keyReturnLevel]?.hasPrefix("tor:") == true)
    #expect(repository.returnLevel() == .tor)
  }

  @Test("every move between levels goes the way of the route it changes")
  func moves() async {
    let (controller, store, _) = controller()
    let repository = MediatorRouteRepositoryImpl(store: store, controller: controller)

    let table: [PrivacyLevel] = [.maximum, .tor, .maximum, .standard]
    for level in table {
      #expect(await repository.setPrivacyLevel(level))
      #expect(repository.privacyLevel == level)
      #expect(repository.isTorForAll == level.torForAll)
    }
  }
}
