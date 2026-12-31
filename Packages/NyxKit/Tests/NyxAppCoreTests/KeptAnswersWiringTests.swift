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

  @Test("a join mark that cannot be read counts as a join under way, and one that is not there not")
  func unreadJoinMark() async throws {
    container.keyGate.load(.testKeys())
    try await container.authenticationStateManager.onLoginSuccess()

    // The Keychain of an unsigned test host refuses every item
    #expect(container.session().joinProgress.step == .startingOver)
    #expect(container.backupWorkHold.isActive)

    let readable = try ContainerHarness()
    let keychain = MemoryKeychain()
    _ = readable.container.singles.value("securePreferences") {
      SecurePreferences(keychain: keychain)
    }
    readable.container.keyGate.load(.testKeys())
    try await readable.container.authenticationStateManager.onLoginSuccess()

    #expect(readable.container.session().joinProgress.step == .idle)
    #expect(!readable.container.backupWorkHold.isActive)
  }

  @Test("the erase sets back what the session's graph keeps of the erased account's linking")
  func eraseSetsBackLinking() async throws {
    container.keyGate.load(.testKeys())
    try await container.authenticationStateManager.onLoginSuccess()
    let session = container.session()
    session.joinProgress.set(.paired)
    session.linkDeviceUseCase.stage.value = .sending
    await session.rootRequests.onAnswer(
      Answer(id: "a1", ok: true, result: JSONObject(["qr": .string("lan-qr")])))
    _ = session.joinAccount
    let reset = InstallReset(
      stores: [], marker: FileInstallMarker(url: harness.directory.appending(path: "installed")),
      containerStores: FileContainerStores(root: harness.directory), setupFlag: { false })

    try await container.makeDeviceWipe(installReset: reset).wipe()

    #expect(session.joinProgress.step == .idle)
    #expect(!container.backupWorkHold.isActive)
    #expect(session.linkDeviceUseCase.stage.value == .idle)
    #expect(await session.rootRequests.historyAnswer(timeout: .milliseconds(50)) == nil)
  }
}
