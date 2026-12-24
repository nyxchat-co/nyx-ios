import Foundation
import NyxFoundation
import NyxProtocol

/// The connection invitations of this device: the QR codes it offers, the invites it sends and
/// the accepts it makes.
public protocol InviteRepository: Sendable {
  /// Generates a shareable invitation code for `contactName`.
  func generateInviteLink(contactName: String) async -> AppResult<String>

  /// Makes a one-time word code (`docs/protocols/word-codes.md`): a fresh invite DID, its sealed
  /// invite put in a mediator slot, and a pending record of kind code. The words never reach a log.
  func createInviteCode() async -> AppResult<InviteCode>

  /// Revokes the code shown last: its slot dropped, its record removed and its DID closed. The
  /// code is recorded by its nonce when it is made, so a refresh revokes it after the screen was
  /// left or the process died. A slot the mediator could not be asked to drop is dropped again on
  /// a later connect. True when nothing is left to drop.
  func revokeShownInviteCode() async -> Bool

  /// Records the first request that came to the code carrying `nonce`: its sender and note.
  ///
  /// - Returns: whether `senderDid` is the requester the code answers, the first one or the one
  ///   recorded already; false for any other sender, so only one INVITE is ever offered.
  func recordCodeRequest(nonce: String, senderDid: String, note: String?) async throws -> Bool

  /// The owner declined the request of the code carrying `nonce`: it is answered no more, and
  /// nothing is sent.
  func declineCodeRequest(nonce: String) async throws

  /// Reads `code`, takes its slot from our own DID `via` with `claim`, opens the invite and checks
  /// it. The mediator serves the same claim the blob again for a while, so a retry with it loses
  /// nothing; a failure of any kind, Argon2 included, is `.unavailable`.
  func takeInviteCode(_ code: Data, via: String, claim: Data) async -> CodeTake

  /// Closes `did`, the DID of an invite that will not be used, as a failed invite does.
  func withdrawInviteDid(_ did: String) async

  /// Accepts a connection invitation.
  ///
  /// - Returns: `AcceptInvitationResult.success` with the new conversation id, or a typed failure.
  ///   Rejections carry an `InvitationRejectionReason` rather than a message, so the UI can render
  ///   them in the user's locale. `needsConnection` says the socket did not authenticate within
  ///   `AppConstants.WebSocket.networkActionGrace`, before anything was packed. Success comes only once the mediator has confirmed it handled
  ///   the INVITE-ACCEPT, or when this invitation's accept was already committed. A failed result
  ///   leaves the invitation acceptable, so the caller may retry; one that failed after the
  ///   INVITE-ACCEPT may have gone out is also finished by `resumeUnconfirmedAccepts`.
  func acceptInvitation(_ request: AcceptInvitationRequest) async throws -> AcceptInvitationResult

  /// Finishes every accept whose INVITE-ACCEPT may have gone out but was never confirmed by the
  /// mediator: an unconfirmed send the user did not retry, an invitation dismissed after one, a
  /// process that died before the confirmation. Each is sent again and committed like
  /// `acceptInvitation`; the scanner applies an accept once, so a repeat changes nothing there.
  /// Each has `AppConstants.Invite.unconfirmedAcceptTTL` from the moment it was recorded, even past
  /// its record's own time; one older than that is left alone. Does nothing while the socket is not
  /// connected.
  ///
  /// Runs in the background, so it never opens the secure store the app lock closes: a pass whose
  /// own read or write finds it closed stops there, sends no cue on `unconfirmedAccepts`, and
  /// leaves every accept it had not finished recorded as it was for the next connection. When
  /// only the send's confirmation finds it closed, the send counts as unconfirmed and cues one
  /// more pass, which stops at its first read.
  ///
  /// - Parameters:
  ///   - mailboxDid: when set, only the accepts sent from this mailbox are resumed, whose own link
  ///     has just come up. Nothing of another mailbox is sent.
  ///   - onCommitted: called with the conversation of each accept as soon as it is
  ///     committed, which is when that conversation is active. A pass cancelled at a later accept
  ///     has already reported the ones before it.
  /// - Returns: how many accepts were committed.
  func resumeUnconfirmedAccepts(
    from mailboxDid: String?, onCommitted: @escaping @Sendable (_ conversationId: String) -> Void
  ) async throws -> Int

  /// Yields each time an accept ends unfinished with its INVITE-ACCEPT possibly out: not confirmed
  /// by the mediator, or confirmed but not committed here. A cue to run
  /// `resumeUnconfirmedAccepts` again soon. On a socket that stays up (a confirmation lost behind
  /// a decode backlog, say) the next authenticated connect can be hours away, while the scanner
  /// may already show the chat as live.
  ///
  /// Hot, with no replay: each access returns a new stream that sees only the cues sent while it
  /// is iterated. A cue nobody iterates is dropped, which is safe because every authenticated
  /// connect resumes each recorded accept anyway. Cues a slow consumer has not taken yet are
  /// merged into one.
  var unconfirmedAccepts: AsyncStream<Void> { get }

  /// Sends the AUTH message from `myDid`, the DID generated for this contact, to `contactDid`, the
  /// DID of the scanned QR code.
  ///
  /// - Returns: the response, or the error.
  func sendAuthMessage(myDid: String, contactDid: String) async -> Result<String, any Error>

  /// Sends the INVITE message from `myDid`, the DID generated for this contact, to `contactDid`,
  /// with `nonce` from the scanned QR code and `contactName`, the name this user goes by. The
  /// INVITE is the first message of the Olm session to the contact, started from `keys`, the
  /// `rk` of the scanned QR code: the contact's keys but for the ML-KEM key, which is fetched from
  /// the mediator and checked against the `kh` of the code before anything is sent. A key that is
  /// missing or not the code's fails with `InviteKeyUnavailableError`.
  ///
  /// - Returns: the response, or the error.
  func sendInviteMessage(
    myDid: String, contactDid: String, nonce: String, contactName: String, keys: InviteKeys,
    kem: Data?, note: String?
  ) async -> Result<String, any Error>

  /// The recognition tags the code of `codeDid` and `nonce` publishes at the mediator, read from
  /// our own DID `via` (a mailbox asks on its own link) and opened with the code. Nil for any
  /// failure, an unreadable or missing blob included: a code that cannot be recognised is
  /// answered as a stranger's.
  func fetchKnownTags(codeDid: String, nonce: String, via: String) async -> KnownTags?

  /// Records that the code carrying `nonce` has left the screen it was shown on: its link was
  /// shared or copied, or its image was shared. Set for good, because a code that was never
  /// exported can be held only by a device that saw the screen, which is what an in-person
  /// verification rests on. Call it before the code leaves, and let it leave only when this
  /// returns true.
  ///
  /// A record that already has an accept recorded is left as it is: that scan has been answered,
  /// so a later export changes nothing about it, and the claim the accept made stays the one the
  /// retry repeats. A nonce with no record (burned or swept) needs nothing.
  ///
  /// - Returns: false when the record could not be read or written, so the export must not go
  ///   ahead.
  func markExported(nonce: String) async -> Bool

  /// The pending connection this device created when it generated a QR code carrying `nonce`.
  ///
  /// - Returns: the record, or nil when no such nonce was ever offered by this device (or the
  ///   record is unusable). Absence is the signal that an INVITE is unsolicited.
  /// - Throws: When the secure store could not be read, which says nothing about the record: the
  ///   caller must not take it for absence.
  func findPendingConnection(nonce: String) async throws -> PendingConnection?

  /// Deletes the pending connection stored under `nonce`.
  ///
  /// Called once an invitation is accepted so the nonce cannot be replayed. Ignoring an invitation
  /// deliberately leaves the record in place until it expires, so the same QR code can still be
  /// scanned. The record's pairwise DID is then advertised again as it stands: with no
  /// conversation on it, that is the closing advertise of a revoked invite
  /// (`docs/protocols/push.md`, "Advertise attributes and hints"). The invitations stored for the
  /// nonce go with it: none of them could be accepted any more.
  func deletePendingConnection(nonce: String) async -> Result<Void, any Error>

  /// Keeps on the pending record of the accept that made the chat of `ourDid` and `peerDid` that
  /// this chat folds into `oldChatId`, for a `contact-merge` that came before the chat was
  /// active. The accept does the fold once the chat is active. Not taken under the accept's lock:
  /// the frame is handled while the accept waits for the mediator.
  ///
  /// - Returns: whether an accept of that peer on that DID is recorded and the merge was kept.
  func parkMerge(ourDid: String, peerDid: String, oldChatId: String) async -> Bool

  /// The pairwise DID of every pending connection this device offered that has not expired (the
  /// QR codes a scanner may still answer with an INVITE), and of every one whose recorded accept
  /// can still be finished (`resumeUnconfirmedAccepts`): that scanner may already be writing to
  /// it. Distinct.
  ///
  /// Read-only: expired records are left for `sweepExpiredInvites()`.
  func pendingInviteDids() async throws -> [String]

  /// Those of `pendingInviteDids()` that have had `AppConstants.Invite.inviteKeyTTL` and only wait:
  /// for our answer to a stored request, or to be dropped. One with a recorded accept is not among
  /// them, since that accept is still to be finished. Read-only.
  func waitingInviteDids() async throws -> [String]

  /// `pendingInviteDids`, but a record that cannot be read ends it with an error instead of
  /// leaving the invite out: a caller that must name every DID, as the account delete does, must
  /// not take a live invite for none.
  func pendingInviteDidsOrThrow() async throws -> [String]

  /// The DIDs of the records `pendingInviteDidsOrThrow` leaves out: expired and not yet swept by
  /// `sweepExpiredInvites()`, so their DIDs may still be bound on the mediator. Any failure to
  /// read throws.
  func expiredInviteDidsOrThrow() async throws -> [String]

  /// Removes every pending connection past its time, except one whose recorded accept can still be
  /// finished, with the invitations stored for it, and asks for each removed offer's pairwise DID to
  /// be advertised again as it now stands: with no conversation on it, the closing advertise of an
  /// expired invite
  /// (`docs/protocols/push.md`, "Advertise attributes and hints"). That advertise goes out on the
  /// advertise writer's own scope, best effort, and only on a connection whose session lists
  /// `push/1`.
  ///
  /// `generateInviteLink` sweeps once the socket is connected, and the re-advertise pass of a
  /// connection that lists `push/1` sweeps at its start. Skipped while an accept runs; the next
  /// sweep takes it.
  func sweepExpiredInvites() async throws

  /// Removes every pending connection that no request can reach any more:
  /// `PendingConnection.answeredUntil` was before `since`, no request is stored for it and no
  /// accept is recorded on it. The caller has had a connection up since `since` for long enough
  /// that whatever the mediator still held for the DID has come, so a request made in time would be
  /// stored by now. Until then the record keeps the DID, and the socket it is received on, in use.
  ///
  /// A removed mailbox is closed on the mediator; any other DID is left to the caller to advertise
  /// as closed.
  ///
  /// - Parameter receivedOn: whether the connection the caller speaks of carries a DID.
  /// - Returns: the DIDs of the removed records; none while an accept runs.
  func dropUnansweredInvites(since: Int64, receivedOn: @Sendable (String) -> Bool) async throws
    -> [String]

  /// Stores an incoming INVITE the user has still to answer, so the handler that parsed it can
  /// finish and the frame be ACKed: the accept sheet reads it from here after the PIN. The same
  /// invitation (nonce and sender) stored again changes nothing.
  ///
  /// - Returns: true when this call stored it, false when it was already waiting.
  func storePendingInvitation(_ invitation: ConnectionInvitation) async throws -> Bool

  /// The invitations waiting for the user's answer, oldest first, read again on each change. Rows
  /// whose pending connection is gone or expired can no longer be accepted, and are removed when the
  /// stream starts.
  func observePendingInvitations() -> AsyncThrowingStream<[ConnectionInvitation], any Error>

  /// The user answered the invitation of `inviteId` from `senderDid`, by ignoring it or by
  /// accepting it: it is not offered again. An accept also removes the other scans of the same
  /// nonce (`acceptInvitation(_:)`).
  func removePendingInvitation(inviteId: String, senderDid: String) async throws
}

/// A code this device shows: its `nonce` and the pairwise DID `did` it was made for. The
/// description names the type only.
public struct ShownCode: Sendable, Hashable, CustomStringConvertible {
  public var nonce: String
  public var did: String

  public init(nonce: String, did: String) {
    self.nonce = nonce
    self.did = did
  }

  public var description: String { "ShownCode" }
}

extension InviteRepository {
  /// A repository with no stricter read answers as `pendingInviteDids()` does.
  public func pendingInviteDidsOrThrow() async throws -> [String] {
    try await pendingInviteDids()
  }

  /// A repository with no sweep to wait for has no expired record left.
  public func expiredInviteDidsOrThrow() async throws -> [String] { [] }

  /// `sendInviteMessage` for a QR code or link: the key is fetched from the mediator and there is
  /// no note.
  public func sendInviteMessage(
    myDid: String, contactDid: String, nonce: String, contactName: String, keys: InviteKeys
  ) async -> Result<String, any Error> {
    await sendInviteMessage(
      myDid: myDid, contactDid: contactDid, nonce: nonce, contactName: contactName, keys: keys,
      kem: nil, note: nil)
  }
}
