import GRDB

/// A row of `group_invite_answer_outbox`.
///
/// One invite to a group we are already in whose inviter still has to receive our answer
/// (`docs/protocols/groups.md`, "Creating and joining"): the `group-invite-accept` from the group
/// DID we hold there, which settles their invite.
///
/// Written in the transaction that stores the invite as accepted, and removed once its frame has
/// been handed to the socket, or once the answer is no longer owed: the group is no longer ACTIVE
/// for us, we are in it under another group DID, or the inviter is no longer a current member. The
/// frame carries the name our own member row holds when it goes out.
///
/// `ourPairwiseDid` is the answer's `invitee`, our DID in the chat the invite came over. The
/// stored invite does not keep the `invitee` it arrived with, so this row is the only place it is
/// recorded.
///
/// Primary key (`groupId`, `nonce`): an invite is answered once, however often its frame arrives.
///
/// Its description names the time only: every other field is a group id, a nonce or a DID.
public struct GroupInviteAnswerOutboxRecord: Codable, Hashable, Sendable, FetchableRecord,
  PersistableRecord, CustomStringConvertible, CustomDebugStringConvertible
{
  public static let databaseTableName = "group_invite_answer_outbox"

  public var groupId: String
  /// The nonce of the invite answered, which the answer carries back.
  public var nonce: String
  /// The inviter's group DID, which the answer is sent to.
  public var inviterGroupDid: String
  /// Our group DID in the group when the invite arrived, which the answer is sent from.
  public var ourGroupDid: String
  /// Our DID in the chat the invite came over, the answer's `invitee`.
  public var ourPairwiseDid: String
  public var queuedAt: Int64

  public init(
    groupId: String,
    nonce: String,
    inviterGroupDid: String,
    ourGroupDid: String,
    ourPairwiseDid: String,
    queuedAt: Int64
  ) {
    self.groupId = groupId
    self.nonce = nonce
    self.inviterGroupDid = inviterGroupDid
    self.ourGroupDid = ourGroupDid
    self.ourPairwiseDid = ourPairwiseDid
    self.queuedAt = queuedAt
  }

  /// The columns, in Room's order, under Room's names.
  enum CodingKeys: String, CodingKey, CaseIterable {
    case groupId = "group_id"
    case nonce
    case inviterGroupDid = "inviter_group_did"
    case ourGroupDid = "our_group_did"
    case ourPairwiseDid = "our_pairwise_did"
    case queuedAt = "queued_at"
  }

  public var description: String { "GroupInviteAnswerOutboxRecord(queuedAt=\(queuedAt))" }

  public var debugDescription: String { description }
}
