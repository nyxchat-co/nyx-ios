import NyxFoundation

/// A connection this device offered by generating a QR code, stored until the scanner's INVITE
/// arrives (or the record expires).
///
/// This is the record an incoming INVITE is validated against: it proves *we* minted the nonce and
/// the pairwise DID the INVITE is addressed to, so a stranger who merely learned a pairwise DID
/// cannot make the accept modal appear.
public struct PendingConnection: Sendable, Hashable {
  /// The pairwise DID published in the QR code: the INVITE must be addressed to it.
  public var myPairwiseDid: String
  /// Our mediator-facing DID at the time the QR was generated.
  public var myServerDid: String
  /// The nonce published in the QR code; also the storage key for this record.
  public var nonce: String
  /// The name we labelled this pending contact with.
  public var contactName: String
  /// When the QR code was generated, in milliseconds since 1970.
  public var createdAt: Int64
  /// The sender whose INVITE this device is accepting, once an INVITE-ACCEPT to it may have gone
  /// out: recorded right before the send and removed with the record when the accept is
  /// committed. Nil while no accept has been sent. While it is set, the nonce is answered for that
  /// sender alone (`isAcceptedForAnotherSender(_:)`), and the accept is finished from it when the
  /// mediator never confirmed it.
  public var acceptedSenderDid: String?
  /// The name that sender gave in its INVITE, kept with `acceptedSenderDid`.
  public var acceptedSenderName: String?
  /// When `acceptedSenderDid` was recorded, in milliseconds since 1970. The time left to finish
  /// that accept counts from here (`hasLiveAccept(now:)`), not from `createdAt`.
  public var acceptedAt: Int64?
  /// Whether the code has left the screen it was shown on (its link shared or copied, or its image
  /// shared). Set for good: a code that was never exported can only be held by a device that saw
  /// the screen, which is what an in-person verification rests on.
  public var exported: Bool
  /// A QR code or link, or a one-time word code (`docs/protocols/word-codes.md`).
  public var kind: Kind
  /// When the slot of a `.code` expires at the mediator, in milliseconds since 1970; 0 for a QR
  /// code.
  public var expiresAt: Int64
  /// The mediator slot id of a `.code`, kept to drop it on a refresh.
  public var slotId: String?
  /// The DID whose INVITE a `.code` first answered; no other sender's INVITE for it is shown after.
  public var requestedBy: String?
  /// The note of that INVITE, shown in the accept modal. Peer text: bounded and cleaned when it
  /// was read.
  public var requestNote: String?
  /// The owner declined the request of a `.code`: it is answered no more, and nothing was sent.
  public var declined: Bool
  /// The secret this code's chat will share with the contact, 32 random bytes in unpadded
  /// base64url, minted with the code. It goes in the INVITE-ACCEPT and is kept on the chat, where
  /// it tags the contact for recognition. Secret: never logged.
  public var pairSecret: String?

  /// The chat a verified `contact-merge` told the chat of this accept to fold into, kept here
  /// because the frame came before the chat was active. The accept does the fold once it has
  /// activated the chat.
  public var mergeInto: String?

  public enum Kind: Sendable, Hashable {
    case qr
    case code
  }

  public var isCode: Bool { kind == .code }

  public init(
    myPairwiseDid: String,
    myServerDid: String,
    nonce: String,
    contactName: String,
    createdAt: Int64,
    acceptedSenderDid: String? = nil,
    acceptedSenderName: String? = nil,
    acceptedAt: Int64? = nil,
    exported: Bool = false,
    kind: Kind = .qr,
    expiresAt: Int64 = 0,
    slotId: String? = nil,
    requestedBy: String? = nil,
    requestNote: String? = nil,
    declined: Bool = false,
    pairSecret: String? = nil,
    mergeInto: String? = nil
  ) {
    self.myPairwiseDid = myPairwiseDid
    self.myServerDid = myServerDid
    self.nonce = nonce
    self.contactName = contactName
    self.createdAt = createdAt
    self.acceptedSenderDid = acceptedSenderDid
    self.acceptedSenderName = acceptedSenderName
    self.acceptedAt = acceptedAt
    self.exported = exported
    self.kind = kind
    self.expiresAt = expiresAt
    self.slotId = slotId
    self.requestedBy = requestedBy
    self.requestNote = requestNote
    self.declined = declined
    self.pairSecret = pairSecret
    self.mergeInto = mergeInto
  }

  /// True when no request is accepted against this record any more at `now`, in milliseconds since
  /// 1970: a QR code older than `AppConstants.Invite.pendingRequestTTL`, or a word code more than
  /// `AppConstants.Invite.codeRequestWindow` past its slot's expiry. The time past the 24 hours is
  /// for a request made in time (`answeredUntil`) that the owner sees late. A recorded accept
  /// outlives this (`isExpiredFor(_:now:)`).
  public func isExpired(now: Int64) -> Bool {
    if isCode { return now - expiresAt > AppConstants.Invite.codeRequestWindow.milliseconds }
    return now - createdAt > AppConstants.Invite.pendingRequestTTL.milliseconds
  }

  /// The last instant an INVITE may reach the mediator and still be answered. For a QR code or link
  /// this is when the mediator drops its ML-KEM key (`AppConstants.Invite.inviteKeyTTL`). The
  /// missing key alone does not enforce that: a scanner that fetched it can hold on to it.
  public var answeredUntil: Int64 {
    isCode
      ? expiresAt + AppConstants.Invite.codeRequestWindow.milliseconds
      : createdAt + AppConstants.Invite.inviteKeyTTL.milliseconds
  }

  /// True when an accept is recorded and still has time to be finished at `now`: at most
  /// `AppConstants.Invite.unconfirmedAcceptTTL` since `acceptedAt`. A record written before
  /// `acceptedAt` existed counts from `createdAt`.
  public func hasLiveAccept(now: Int64) -> Bool {
    acceptedSenderDid != nil
      && now - (acceptedAt ?? createdAt) <= AppConstants.Invite.unconfirmedAcceptTTL.milliseconds
  }

  /// The last instant a frame to this invite's DID still matters, in milliseconds since 1970:
  /// `answeredUntil`, or the end of a live accept (`hasLiveAccept(now:)`).
  public func writtenToUntil(now: Int64) -> Int64 {
    guard hasLiveAccept(now: now) else { return answeredUntil }
    return max(
      answeredUntil,
      (acceptedAt ?? createdAt) + AppConstants.Invite.unconfirmedAcceptTTL.milliseconds)
  }

  /// True when an accept of `senderDid`'s INVITE can no longer be made against this record at
  /// `now`.
  ///
  /// Until an accept is recorded, this is the record's own time (`isExpired(now:)`). Once one is,
  /// the nonce is bound to `acceptedSenderDid` alone (`isAcceptedForAnotherSender(_:)`), so that
  /// time is no longer needed to stop a replay. That sender may already show the chat as live, and
  /// its accept has `AppConstants.Invite.unconfirmedAcceptTTL` from `acceptedAt` to be finished
  /// (`hasLiveAccept(now:)`), even past the record's own time.
  public func isExpiredFor(_ senderDid: String, now: Int64) -> Bool {
    if let acceptedSenderDid, acceptedSenderDid == senderDid {
      !hasLiveAccept(now: now)
    } else {
      isExpired(now: now)
    }
  }

  /// True while this record still matters at `now`: a request for it can still be accepted, or an
  /// accept recorded on it can still be finished.
  public func isLive(now: Int64) -> Bool {
    !isExpired(now: now) || hasLiveAccept(now: now)
  }

  /// True when `invitedDid` is the pairwise DID this pending connection was minted for.
  public func matchesInvitedDid(_ invitedDid: String) -> Bool {
    !myPairwiseDid.isBlank && myPairwiseDid == invitedDid
  }

  /// True when an INVITE-ACCEPT for this nonce may already have reached a sender other than
  /// `senderDid`: a second scan of the same QR code, answered first. That sender may already be
  /// live, so only it can still be answered.
  public func isAcceptedForAnotherSender(_ senderDid: String) -> Bool {
    if let acceptedSenderDid { acceptedSenderDid != senderDid } else { false }
  }
}
