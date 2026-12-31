import Foundation
import NyxFoundation
import NyxWake
import Testing

@testable import FeatureLock
@testable import NyxAppCore
@testable import NyxCall
@testable import NyxData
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

  @Test("the erase ends both kinds of push, and PushKit is asked again for the next account")
  func eraseStopsPushes() async throws {
    let voip = container.voipPushRegistry
    voip.setAllowed(true)

    await container.deviceTraces.stopPushes()

    #expect(harness.remoteNotifications.unregisterCalls == 1)
    #expect(voip.desiredPushTypes == [])

    voip.setAllowed(true)
    #expect(voip.desiredPushTypes == [.voIP])
  }

  @Test("the pushes a wipe stopped stay off until the next account")
  func unfinishedWipeKeepsPushesOff() async throws {
    let voip = container.voipPushRegistry
    let route = container.mediatorRouteStore
    #expect(route.chooseInitialLevel(.standard))
    let reset = InstallReset(
      stores: [], marker: UntouchedMarker(), containerStores: UntouchedStores(failing: true),
      setupFlag: { false })

    container.stopPushes()
    await #expect(throws: UntouchedStores.Refused.self) {
      try await container.makeDeviceWipe(installReset: reset).wipe()
    }
    container.startCalls()
    try await Task.sleep(for: .milliseconds(100))
    #expect(voip.desiredPushTypes == [])

    #expect(route.chooseInitialLevel(.standard))
    for _ in 0..<200 where voip.desiredPushTypes != [.voIP] {
      try await Task.sleep(for: .milliseconds(5))
    }
    #expect(voip.desiredPushTypes == [.voIP])
  }

  @Test("the wipe leaves the files of a first launch")
  func wipeLeavesAFirstLaunch() async throws {
    let root = harness.directory
    let push = container.platform.pushStateStore
    try push.makeDirectory()
    let leftovers = [
      root.appending(path: "notifications/post_notifications_requested"),
      root.appending(path: "diag/crash"), root.appending(path: "diag/pending"),
      push.installMarkerURL,
    ]
    for file in leftovers {
      try FileManager.default.createDirectory(
        at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
      try Data("x".utf8).write(to: file)
    }
    let mirror = FilePushAllowedMirror(directory: root)
    mirror.save(true)
    mirror.saveDirect(true)
    #expect(mirror.isDirect())
    let reset = InstallReset(
      stores: [], marker: FileInstallMarker(url: root.appending(path: InstallReset.markerFileName)),
      containerStores: FileContainerStores(root: root), setupFlag: { false })
    try reset.resetIfNewInstall()
    try container.securityPreferences.acknowledge(.debugger)

    try await container.makeDeviceWipe(installReset: reset).wipe()

    #expect(!container.securityPreferences.acknowledgedFindings().contains(.debugger))
    #expect(leftovers.filter { FileManager.default.fileExists(atPath: $0.path) } == [])
    #expect(mirror.current() != true)
    #expect(!mirror.isDirect())
    #expect(try !reset.resetIfNewInstall())
  }

  @Test("the wipe forgets the pairs held since a call and the lists already sent to a caller")
  func wipeForgetsWhatACallLeft() async throws {
    let session = container.session()
    session.ratchetService.hold(ourDid: "did:me", peerDid: "did:a")
    session.staleListRelay.released.withLock { _ = $0.insert(["did:a", "tag"]) }
    let reset = InstallReset(
      stores: [], marker: FileInstallMarker(url: harness.directory.appending(path: "installed")),
      containerStores: FileContainerStores(root: harness.directory), setupFlag: { false })

    try await container.makeDeviceWipe(installReset: reset).wipe()

    #expect(!session.ratchetService.isHeld(ourDid: "did:me", peerDid: "did:a"))
    #expect(session.staleListRelay.released.withLock { $0.isEmpty })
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
