import NyxDomain
import NyxPersistence

/// The credentials of the activation code and family codes the person redeemed, the newest first.
public struct ActivationEntitlementSource: EntitlementSource {
  private let store: PayStore

  public init(store: PayStore) {
    self.store = store
  }

  public func credentials() async throws -> [PayCredential] {
    try await store.codes().reversed()
  }
}
