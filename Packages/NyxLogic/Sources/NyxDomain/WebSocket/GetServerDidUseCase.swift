/// Returns this device's own mediator DID (the "server DID" the WebSocket authenticates with), or
/// nil until one has been generated.
public struct GetServerDidUseCase: NoParamsUseCase {
  private let mediatorDidRepository: any MediatorDidRepository

  public init(mediatorDidRepository: any MediatorDidRepository) {
    self.mediatorDidRepository = mediatorDidRepository
  }

  /// - Throws: what the repository throws.
  public func callAsFunction() async throws -> String? {
    try await mediatorDidRepository.getOwnMediatorDid()
  }
}
