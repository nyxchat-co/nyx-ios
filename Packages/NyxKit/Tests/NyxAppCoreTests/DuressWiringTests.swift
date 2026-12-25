import Foundation
import NyxData
import NyxFoundation
import NyxWake
import Testing

@testable import FeatureLock
@testable import NyxAppCore
@testable import NyxDomain
@testable import NyxSecurity

/// What the composition root hands the lock and the PIN check: the background time the lock closes
/// the keys in before the suspension, and the duress erase the repository runs when a duress PIN is
/// typed. nyx-android's Hilt modules have no tests of their own, so these are iOS's: each fails
/// when the argument is dropped or replaced.
@MainActor
@Suite("Duress and lock wiring")
struct DuressWiringTests {
  private let harness: ContainerHarness
  private var container: AppContainer { harness.container }

  init() throws {
    harness = try ContainerHarness()
  }

  @Test("the lock observer closes the keys in a UIKit background task")
  func backgroundTime() {
    #expect(container.appLockObserver.backgroundTime is UIKitAppLockBackgroundTime)
  }

  @Test("the lock observer closes the keys as the device locks, as the platform reports it")
  func protectedData() {
    #expect(container.appLockObserver.protectedData as? FakeProtectedData === harness.protectedData)
  }

  @Test("the session parks with the container's ticket, in the app's private Keychain group")
  func sessionTicket() throws {
    let ticket = try #require(
      container.authenticationStateManager.ticket as? KeychainSessionTicket)

    #expect(ticket === container.sessionTicket)
    #expect(ticket.accessGroup == container.platform.keychainAccessGroup)
    #expect(!ticket.accessGroup.hasSuffix(KeychainAccessGroup.sharedSuffix))
  }

  @Test("the PIN check runs the container's duress erase, which runs the container's wipe")
  func duressErase() throws {
    let response = container.securityRepository.duressResponse()

    let erase = try #require(response as? DuressWipe)
    #expect(erase === container.duressWipe)
    #expect(try #require(erase.wipe as? DeviceWipeImpl) === container.deviceWipe)
  }

  @Test("the wipe's first step forgets the wake keys, so none is left when the directories go")
  func wipeStopsTheWakeState() async throws {
    try container.wakeTagStore.sync(
      [WakeKey(key: Base64Url.encode(Data(repeating: 7, count: 32)))],
      padSeed: Data(repeating: 9, count: 32))
    #expect(!container.wakeTagStore.read().slots.isEmpty)

    await container.stopWakeStateForWipe()

    #expect(container.wakeTagStore.read().slots.isEmpty)
  }
}
