import Foundation
import NyxDomain
import NyxFoundation
import NyxPersistence
import NyxProtocol
import Testing

@testable import NyxAppCore
@testable import NyxData
@testable import NyxSecurity

/// The answers to a linked device's asks, as the real container keeps and drops them.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(2)))
struct KeptAnswersWiringTests {
  private let harness: ContainerHarness
  private let container: AppContainer

  init() throws {
    harness = try ContainerHarness()
    try harness.makeDatabase()
    container = harness.container
    container.authenticationStateManager.setSetupCompletedState(true)
  }

  @Test("the erase forgets the asks of the erased account, though the process lives on")
  func erase() async throws {
    container.keyGate.load(.testKeys())
    try await container.authenticationStateManager.onLoginSuccess()
    let requests = container.session().rootRequests
    await requests.take(
      from: OwnDeviceRecord(
        id: "d2", name: "d2", platform: "ios", main: false, linkOurDid: "o", linkPeerDid: "p"),
      Ask(id: "a1", op: Ask.takeCode, args: JSONObject()))
    #expect(await requests.keptCount == 1)
    let reset = InstallReset(
      stores: [], marker: FileInstallMarker(url: harness.directory.appending(path: "installed")),
      containerStores: FileContainerStores(root: harness.directory), setupFlag: { false })

    try await container.makeDeviceWipe(installReset: reset).wipe()

    #expect(await requests.keptCount == 0)
  }
}
