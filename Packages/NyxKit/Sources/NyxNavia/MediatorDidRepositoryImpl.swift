import NyxDomain

/// Reads the device's mediator DID from the account the encrypted database holds: the port of
/// nyx-android's `data/repository/MediatorDidRepositoryImpl.kt`, which reads `UserPreferences`.
///
/// The database is NyxPersistence's `AccountStore`, which this module does not see, so the
/// composition root hands its read in. Android's read cannot fail; this one throws while the data
/// keys are not open, and the callers that generate a DID on nil do not generate then.
public final class MediatorDidRepositoryImpl: MediatorDidRepository {
  private let read: @Sendable () async throws -> String?

  /// Reads the DID with `read`, the mediator DID of the app's `AccountStore`.
  public init(read: @escaping @Sendable () async throws -> String?) {
    self.read = read
  }

  /// The stored DID, or nil until one has been generated and saved.
  public func getOwnMediatorDid() async throws -> String? {
    try await read()
  }
}
