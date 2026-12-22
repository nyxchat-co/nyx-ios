/// Owns this device's own DID for the mediator connection: the identity the app authenticates with
/// on the WebSocket and advertises to the mediator.
///
/// The DID is stored behind the data keys, so a read fails while they are not open.
public protocol MediatorDidRepository: Sendable {
  /// The stored mediator DID, or nil until one has been generated and saved.
  ///
  /// - Throws: when the store cannot be read, which is not the same as no DID yet: a caller that
  ///   generates one on nil must not do so then.
  func getOwnMediatorDid() async throws -> String?
}
