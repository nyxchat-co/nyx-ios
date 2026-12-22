import GRDB

/// A row of `pending_invitations`: nyx-android's `PendingInvitationEntity`
/// (`data/local/database/entity/PendingInvitationEntity.kt`), an incoming connection INVITE the
/// user has not yet accepted or ignored.
///
/// The INVITE handler writes the row and is then done, so the frame is ACKed and the prompt no
/// longer lives only in the memory of the modal that showed it: the accept modal reads this table
/// after the PIN until the user answers. An accept or an ignore deletes the row, and a row older
/// than `AppConstants.Invite.pendingConnectionTTL` is dropped, since the pending connection its
/// nonce matched has expired by then.
///
/// The key is the nonce together with the sender: two scans of one QR code share the nonce and
/// come from two DIDs, and are two invitations.
///
/// Its description names the time only: the nonce, the DIDs and the name are not for a log line.
public struct PendingInvitationRecord: Codable, Sendable, Hashable, FetchableRecord,
  PersistableRecord, CustomStringConvertible, CustomDebugStringConvertible
{
  public static let databaseTableName = "pending_invitations"

  /// The nonce of the QR code the INVITE answers.
  public var inviteId: String
  /// The scanner's pairwise DID, the one the new conversation is bound to.
  public var senderDid: String
  public var senderName: String
  /// Our pairwise DID the INVITE was addressed to.
  public var receiverDid: String
  /// When the row was written, in milliseconds since 1970.
  public var receivedAt: Int64

  public init(
    inviteId: String,
    senderDid: String,
    senderName: String,
    receiverDid: String,
    receivedAt: Int64
  ) {
    self.inviteId = inviteId
    self.senderDid = senderDid
    self.senderName = senderName
    self.receiverDid = receiverDid
    self.receivedAt = receivedAt
  }

  /// The columns, under Room's names.
  enum CodingKeys: String, CodingKey, CaseIterable {
    case inviteId = "invite_id"
    case senderDid = "sender_did"
    case senderName = "sender_name"
    case receiverDid = "receiver_did"
    case receivedAt = "received_at"
  }

  public var description: String { "PendingInvitationRecord(receivedAt=\(receivedAt))" }

  public var debugDescription: String { description }
}
