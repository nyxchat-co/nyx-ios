/// The mailboxes of the maximum anonymity mode as the rest of the app reads them: each is a DID of
/// ours that speaks on its own socket over Tor and never on the main one
/// (`docs/protocols/mailboxes.md`).
public protocol MailboxRegistry: Sendable {
  /// The DID of every mailbox, closed ones included.
  func mailboxDids() async throws -> [String]

  /// The DID of every mailbox a link may be dialled for: not a closed one, unless its
  /// `mailbox-close` is still owed.
  func dialableDids() async throws -> [String]

  /// How many times the mailbox was restored, which its AUTH carries; nil for one never restored
  /// and for a DID that has no row.
  func restoreCount(of mailboxDid: String) async throws -> Int?

  /// The link of `mailboxDid` is authenticated: the row records it, and what its conversation
  /// queued while the link was down leaves.
  func onLinkUp(mailboxDid: String) async throws

  /// The DID that may ring `mailboxDid`, now and after each change: the peer of an `ACTIVE` `DIRECT`
  /// conversation that is not blocked, or nil when the mailbox is callable by no one.
  func callPeers(mailboxDid: String) -> AsyncStream<String?>

  /// The old DID of every rotation that is not finished: the main socket stays up for it until
  /// the DID is closed.
  func rotatingOldDids() async throws -> [String]

  /// The new DID of every chat that moves back to the main account and has not been answered:
  /// advertised on the main socket before the answer, so a ring to it finds the chat's settings.
  func movingBackDids() async throws -> [String]
}

extension MailboxRegistry {
  public func dialableDids() async throws -> [String] { try await mailboxDids() }

  public func rotatingOldDids() async throws -> [String] { [] }

  public func movingBackDids() async throws -> [String] { [] }

  public func callPeers(mailboxDid: String) -> AsyncStream<String?> {
    AsyncStream { $0.finish() }
  }
}
