import NyxProtocol

public struct AcceptInvitationRequest: Sendable, Hashable {
  public var inviteId: String
  public var senderDid: String
  public var senderName: String
  /// My pairwise DID: the INVITE's `to`.
  public var receiverDid: String

  public init(inviteId: String, senderDid: String, senderName: String, receiverDid: String) {
    self.inviteId = inviteId
    self.senderDid = senderDid
    self.senderName = senderName
    self.receiverDid = receiverDid
  }
}

/// Outcome of accepting a connection invitation.
///
/// Accepting is the irreversible step of the pairing flow, so its failure modes are modelled
/// explicitly instead of being flattened into an error message the UI would have to display
/// verbatim.
public enum AcceptInvitationResult: Sendable, Hashable {
  /// The invitation was accepted and the conversation `conversationId` now exists.
  case success(conversationId: String)

  /// The invitation failed validation against our pending connections.
  case rejected(reason: InvitationRejectionReason)

  /// The socket is not authenticated, and nothing was packed or sent: the person can try again
  /// online.
  case needsConnection

  /// Something else went wrong: network, packing, storage.
  case failed(message: String?)
}

/// A connection invitation received from another user.
public struct ConnectionInvitation: Sendable, Hashable {
  public var inviteId: String
  public var senderName: String
  public var senderDid: String
  /// My pairwise DID: the INVITE's `to`.
  public var receiverDid: String
  public var message: String?
  public var timestamp: Int64
  public var expiresAt: Int64?
  /// The note a word-code request came with, plain text of at most 140 code points.
  public var note: String?
  /// The request came to a one-time word code.
  public var fromCode: Bool

  public init(
    inviteId: String,
    senderName: String,
    senderDid: String,
    receiverDid: String,
    message: String? = nil,
    timestamp: Int64,
    expiresAt: Int64? = nil,
    note: String? = nil,
    fromCode: Bool = false
  ) {
    self.inviteId = inviteId
    self.senderName = senderName
    self.senderDid = senderDid
    self.receiverDid = receiverDid
    self.message = message
    self.timestamp = timestamp
    self.expiresAt = expiresAt
    self.note = note
    self.fromCode = fromCode
  }
}

/// Why an incoming invitation was refused. The raw value is the Kotlin name.
///
/// A typed reason rather than a message: the refusal is decided in the data layer but is shown to
/// the user in one of eleven languages, so the wording belongs to the UI layer and only the reason
/// crosses the boundary.
public enum InvitationRejectionReason: String, Sendable, Hashable, CaseIterable {
  /// No pending connection was ever stored under this nonce: the invitation was unsolicited.
  case unknownNonce = "UNKNOWN_NONCE"

  /// The nonce is ours, but the invitation names a different pairwise DID than we published.
  case didMismatch = "DID_MISMATCH"

  /// The INVITE was sent after the code ran out, or the pending connection is past its time.
  case expired = "EXPIRED"

  /// The nonce is ours, but an accept of another INVITE carrying it (a second scan of the same QR
  /// code) may already have reached that INVITE's sender. See
  /// `PendingConnection.isAcceptedForAnotherSender(_:)`.
  case anotherScanAccepted = "ANOTHER_SCAN_ACCEPTED"

  /// The owner declined the request of this word code.
  case codeDeclined = "CODE_DECLINED"

  /// Another sender already made the request this word code answers.
  case codeAnotherRequest = "CODE_ANOTHER_REQUEST"

  /// Nothing receives on the requester's DID any more: they deleted the chat, or their app gave up
  /// waiting.
  case requesterGone = "REQUESTER_GONE"
}
