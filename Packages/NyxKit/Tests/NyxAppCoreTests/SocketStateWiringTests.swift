import Foundation
import NyxDomain
import NyxTestSupport
import Testing

@testable import NyxAppCore
@testable import NyxNetwork

/// The composition root's hand-over of the superseded flag and the mediator's endpoint: the socket
/// manager the container builds reads the container's `AccountSupersededRepository`, and the QR
/// scan's endpoint is the one the pinned clients use.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(1)))
struct SocketStateWiringTests {
  @Test("a container's socket manager dials until the account is marked superseded")
  func dialsWithoutTheFlag() async throws {
    let harness = try ContainerHarness()
    let manager = harness.container.webSocketManager
    // A dial in a process that is not in the foreground pauses and ends its job at once, so the
    // container's monitor is told the app is in the foreground first, as the launch does
    harness.container.webSocketLivenessMonitor.start()
    harness.lifecycle.foreground()

    manager.connect()

    #expect(await waitUntil { manager.activeJobCount > 0 })
    manager.disconnect()
  }

  @Test("a container's socket manager refuses to connect once the account is superseded")
  func refusesWhenSuperseded() async throws {
    let harness = try ContainerHarness()
    let container = harness.container
    container.accountSupersededRepository.markSuperseded()

    container.webSocketManager.connect()
    await settle()

    #expect(container.webSocketManager.activeJobCount == 0)
    #expect(!container.webSocketManager.isConnected)
    #expect(container.accountSupersededRepository.isSuperseded)
  }

  @Test("a container with no mediator has no service endpoint, and no origin to mint a DID under")
  func noMediatorNoEndpoint() async throws {
    let harness = try ContainerHarness()

    #expect(harness.container.mediatorEndpointRepository.getServiceEndpoint() == nil)
    #expect(harness.container.mediatorOrigin.origin == nil)
  }
}
