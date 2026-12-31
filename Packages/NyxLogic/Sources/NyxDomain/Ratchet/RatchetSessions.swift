/// One (our DID, peer DID) pair a session is, or is to be, between.
public struct RatchetPair: Sendable, Hashable {
  public let ourDid: String
  public let peerDid: String

  public init(ourDid: String, peerDid: String) {
    self.ourDid = ourDid
    self.peerDid = peerDid
  }
}

/// What the connection lifecycle asks of the pairwise Olm ratchet
/// (navia's `docs/protocol.md`): take an `init`, send what waited for a session once there is
/// one, and tell every peer that this device was restored. The sessions themselves live in NyxData.
public protocol RatchetSessions: Sendable {
  /// Applies the `init` in `message`, a handler document of type `navia-ratchet/1.0/init`; any
  /// other message is ignored. Returns once the sessions are replaced, so the frames behind it are
  /// read with the new session.
  func handleInit(_ message: String) async

  /// Sends what waited for a session, first for every session that already exists and then each
  /// time one becomes ready, for as long as the connection holds: the direct and whistle messages
  /// of the pair, the group copies marked `AWAITING_SESSION`, a first frame to the sender of an
  /// accepted `init` (so it has a session even when nothing else is queued for it), and, after an
  /// `init` that says the peer lost messages, the ones it may have lost. What a session owes is in
  /// the database, so a session made while no collector ran, or whose flush failed or was cut off
  /// by a kill, is served by the first pass. A resend of history goes to a pair at most once in
  /// ten minutes: one asked for again sooner stays owed and is served when the time is up, in the
  /// life of the connection, or by the next connect's pass. After a resend to a pair, the chat's
  /// current timer is owed to the peer as a control frame (`ControlOutboxRepository.owePeerTimer`).
  /// `onSessionReady` runs after each, for the group and
  /// the chat-timer outboxes, whose frames wait in their queues for a session the same way. A pair
  /// on an isolated mailbox (`IsolatedMailboxes`) is left to `serveMailbox(_:)` and to
  /// `mailboxSessions(onSessionReady:)`. Never returns except by cancellation.
  func flushUntilCancelled(onSessionReady: @escaping @Sendable () async -> Void) async

  /// The sessions of pairs on an isolated mailbox that arrive from now on: what each owes goes on
  /// that mailbox's link if it is up, and `onSessionReady` is given the pair, so that the other
  /// outboxes send what waited for it the same way. A mailbox's link stands with or without the
  /// main socket, which an account whose every DID is a mailbox never opens, so this is read for
  /// the life of the session and not of a connection. The subscription is made at once; what is
  /// returned reads it until cancelled.
  func mailboxSessions(
    onSessionReady: @escaping @Sendable (RatchetPair) async -> Void
  ) -> @Sendable () async -> Void

  /// Sends an `init {restored}` to every direct peer and group member this device has no session
  /// with, which is what a restore leaves it with: the conversation tables come back from the
  /// backup and the sessions do not. A pair asked within the last ten minutes is left alone, so a
  /// reconnect does not repeat it. Best effort: a peer that is not reachable is asked again at the
  /// next connect. The `init` names the newest message the restored archive held as `have_until`.
  /// The pairs on an isolated mailbox are left to `serveMailbox(_:)`.
  func announceRestored() async

  /// The link of the isolated mailbox `did` has authenticated: what its sessions owe goes on it,
  /// and its restore announcement. Nothing for any other DID. Returns the pairs that owed work.
  func serveMailbox(_ did: String) async -> [RatchetPair]
}
