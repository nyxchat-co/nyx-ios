/// The mediator's own address as a DID service endpoint: the `https` origin of the build's
/// mediator URL (`https://host[:port]`), the value the mediator minted its DID with.
public protocol MediatorEndpointRepository: Sendable {
  /// The endpoint, or nil when this build has no mediator URL configured, in which case no DID
  /// can be minted for the mediator.
  func getServiceEndpoint() -> String?
}
