import NyxData
import NyxDomain
import NyxPersistence
import Testing

@testable import NyxAppCore

/// The account's level as the real container wires it.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(2)))
struct AccountLevelWiringTests {
  private let harness: ContainerHarness
  private let container: AppContainer

  init() throws {
    harness = try ContainerHarness()
    try harness.makeDatabase()
    container = harness.container
    container.authenticationStateManager.setSetupCompletedState(true)
  }

  private func openSession() async throws {
    container.keyGate.load(.testKeys())
    try await container.authenticationStateManager.onLoginSuccess()
  }

  /// The database is the test host's one file: a device left paired in it, with what was queued
  /// for it, would be there for every later test and run.
  private func unpair() async throws {
    try await container.session().deviceStore.deleteAllOwnDevices()
  }

  private func pair(main: Bool) async throws {
    try await container.session().deviceStore.putOwnDevice(
      OwnDeviceRecord(
        id: "d2", name: "d2", platform: "ios", main: main, linkOurDid: "o", linkPeerDid: "p"))
  }

  @Test("a linked device's session lowers nothing below its main device")
  func linkedLowersNothing() async throws {
    try await openSession()
    defer { container.keyGate.close() }
    try await unpair()
    _ = container.mediatorRouteRepository.chooseInitialLevel(.tor)
    try #require(container.mediatorRouteRepository.privacyLevel == .tor)
    // An account of one device, which goes where the person says
    #expect(try await !container.setPrivacyLevel.isBelowMain(.standard))

    try await pair(main: true)
    let maximum = try #require(PrivacyLevel.allCases.firstIndex(of: .maximum))
    try await container.session().deviceStore.noteMainLevel(maximum, rev: 1, now: 0)

    #expect(try await container.setPrivacyLevel.isBelowMain(.standard))
    #expect(await container.setPrivacyLevel(.standard) == .belowMain)
    try await unpair()
  }

  @Test("a session that starts tells the linked devices a level they were not told")
  func openTells() async throws {
    try await openSession()
    defer { container.keyGate.close() }
    try await unpair()
    try await pair(main: false)

    container.followAccountLevel()

    let store = container.session().syncStore
    var queued: [String] = []
    for _ in 0..<500 where queued.isEmpty {
      queued = try await store.pending(deviceId: "d2").map(\.kind)
      try await Task.sleep(for: .milliseconds(10))
    }
    #expect(queued == ["settings"])
    try await unpair()
  }
}
