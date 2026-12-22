import NyxDomain
import NyxProtocol

/// Serves the mediator origin (`MediatorOriginConfig`, derived from the WebSocket URL) as the
/// service endpoint of the DIDs minted for the mediator, so no host is written into code: the port
/// of nyx-android's `data/repository/MediatorEndpointRepositoryImpl.kt`.
public struct MediatorEndpointRepositoryImpl: MediatorEndpointRepository {
  private let mediatorOrigin: MediatorOriginConfig

  public init(mediatorOrigin: MediatorOriginConfig) {
    self.mediatorOrigin = mediatorOrigin
  }

  public func getServiceEndpoint() -> String? { mediatorOrigin.origin }
}
