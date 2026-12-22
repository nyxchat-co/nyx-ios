import NyxProtocol
import Testing

@testable import NyxData

/// `MediatorEndpointRepositoryImpl`: nyx-android's `MediatorEndpointRepositoryImplTest`. The DID
/// service endpoint is the mediator's `https` origin, derived from the WebSocket URL and nothing
/// else.
struct MediatorEndpointRepositoryImplTests {
  @Test("serves the https origin of the WebSocket URL, without its path")
  func servesTheOrigin() throws {
    let origin = try MediatorOrigin.fromWebSocketUrl("wss://mediator.nyxchat.co/ws")

    #expect(
      MediatorEndpointRepositoryImpl(mediatorOrigin: MediatorOriginConfig(origin: origin))
        .getServiceEndpoint() == "https://mediator.nyxchat.co")
  }

  @Test("serves nothing when the build has no mediator origin")
  func servesNothingWithoutAnOrigin() {
    #expect(
      MediatorEndpointRepositoryImpl(mediatorOrigin: MediatorOriginConfig(origin: nil))
        .getServiceEndpoint() == nil)
  }
}
