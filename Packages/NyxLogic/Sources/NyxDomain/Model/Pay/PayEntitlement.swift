/// What the issuer is shown to prove that a month is paid for. It names no person: a store
/// purchase, an activation code, or a code a family plan's payer made.
public struct PayCredential: Sendable, Equatable, CustomStringConvertible {
  /// The `kind` of the issue request: `code` (an activation code), `family` (a family code), `play` or
  /// `apple`.
  public let kind: String
  /// The proof itself: the code, or the store's receipt. A secret.
  public let value: String
  /// The latest transaction of an expired or refunded purchase, asked only when nothing else is.
  public let stale: Bool

  public init(kind: String, value: String, stale: Bool = false) {
    self.kind = kind
    self.value = value
    self.stale = stale
  }

  public var description: String { "PayCredential(kind=\(kind))" }
}

/// Where credentials come from. The activation code source reads the codes the person redeemed; the
/// StoreKit source reads the current entitlements of the App Store account.
public protocol EntitlementSource: Sendable {
  /// Every credential the source has, best first; empty when it has none.
  func credentials() async throws -> [PayCredential]
}
