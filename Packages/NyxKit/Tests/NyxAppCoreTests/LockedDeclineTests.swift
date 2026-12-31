import CallKit
import Foundation
import NyxDomain
import NyxTestSupport
import Testing

@testable import NyxAppCore
@testable import NyxCall

/// A Decline of a ring on a locked phone, through the app's own container: the token goes to the
/// container's dismiss client, and nothing on the way opens a database, Navia or a key.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(1)))
struct LockedDeclineTests {
  @Test("a Decline before the PIN uses up the ring's token and asks for no key")
  func declineOpensNothing() async throws {
    let harness = try ContainerHarness()
    let container = harness.container
    _ = container.singles.value("callKitSystem") {
      CallKitSystem(
        provider: QuietProvider(configuration: CallKitSystem.configuration()),
        controller: QuietCallController(), watchMayBePaired: { true })
    }
    container.authenticationStateManager.setSetupCompletedState(true)
    container.startProcess()
    container.startCalls()
    let token = try #require(DismissToken([UInt8](repeating: 7, count: 16)))
    #expect(
      await container.pushRang(
        uuid: UUID(), ageMs: nil, id: "1111111111111111", dismiss: token))
    #expect(!token.isWiped)

    await container.callController.handle(.declineTapped)

    #expect(await waitUntil { token.isWiped })
    for site in KeyGate.Site.allCases {
      #expect(container.keyGate.checkCount(site) == 0, "\(site) checked before any PIN")
    }
    #expect(!container.isSessionOpened)
  }
}
