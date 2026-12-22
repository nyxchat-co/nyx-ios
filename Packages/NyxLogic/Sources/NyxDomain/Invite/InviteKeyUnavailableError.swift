import NyxFoundation

/// The ML-KEM key of an invite code could not be stored or fetched, or is not the one the code
/// names. Nothing was sent, and there is no classical fallback: nyx-android's
/// `InviteKeyUnavailableException`. It carries no DID or key.
public struct InviteKeyUnavailableError: Error, Sendable, Hashable, NameOnlyError {
  /// True when asking again cannot help (the mediator has no `prekey/1`, the key expired, the
  /// answer was not a key, the key's hash is not `kh`): the code is no longer valid. False for a
  /// failure that may pass: no answer, no connection, a limit.
  public let permanent: Bool

  public init(permanent: Bool) {
    self.permanent = permanent
  }

  public var failureName: String { "InviteKeyUnavailableError" }
}

/// A one-time code was not made because the account holds the most live codes the mediator
/// allows, and none of them can be revoked: each is requested or taken, or its drop is still owed.
/// It passes when the oldest of them has lived its 24 hours. It carries nothing.
public struct InviteCodeLimitError: Error, Sendable, Hashable, NameOnlyError {
  public init() {}

  public var failureName: String { "InviteCodeLimitError" }
}
