import GRDB

/// A row of `group_invites`, a group invite we sent, kept so we can validate its accept.
///
/// Its description names the status only: the row carries DIDs and the invite's nonce.
public struct GroupInviteRecord: Codable, Hashable, Sendable, FetchableRecord, PersistableRecord,
  CustomStringConvertible, CustomDebugStringConvertible
{
  public static let databaseTableName = "group_invites"

  public var id: String
  public var groupId: String
  public var inviteePairwiseDid: String
  public var inviterGroupDid: String
  public var nonce: String
  public var contactName: String
  public var createdAt: Int64
  /// PENDING, ACCEPTED, REJECTED, EXPIRED, CANCELLED: a `GroupInviteStatus` raw value.
  public var status: String
  /// The group DID the accept of this invite came from: the link between the pairwise DID we
  /// invited and their group DID (`docs/protocols/groups.md`, "Creating and joining"). Nil while
  /// the invite is unanswered, when that group DID is already linked to another contact in the
  /// group, and for every invite accepted before schema v12.
  public var accepterGroupDid: String?

  public init(
    id: String,
    groupId: String,
    inviteePairwiseDid: String,
    inviterGroupDid: String,
    nonce: String,
    contactName: String,
    createdAt: Int64,
    status: String,
    accepterGroupDid: String? = nil
  ) {
    self.id = id
    self.groupId = groupId
    self.inviteePairwiseDid = inviteePairwiseDid
    self.inviterGroupDid = inviterGroupDid
    self.nonce = nonce
    self.contactName = contactName
    self.createdAt = createdAt
    self.status = status
    self.accepterGroupDid = accepterGroupDid
  }

  /// The columns, in Room's order, under Room's names.
  enum CodingKeys: String, CodingKey, CaseIterable {
    case id
    case groupId = "group_id"
    case inviteePairwiseDid = "invitee_pairwise_did"
    case inviterGroupDid = "inviter_group_did"
    case nonce
    case contactName = "contact_name"
    case createdAt = "created_at"
    case status
    case accepterGroupDid = "accepter_group_did"
  }

  public var description: String { "GroupInviteRecord(status=\(status))" }

  public var debugDescription: String { description }
}

/// A row of `incoming_group_invites`, a group invite we received: nyx-android's
/// `IncomingGroupInviteEntity`.
///
/// Its description names the status only: the row carries DIDs, names and the invite's nonce.
public struct IncomingGroupInviteRecord: Codable, Hashable, Sendable, FetchableRecord,
  PersistableRecord, CustomStringConvertible, CustomDebugStringConvertible
{
  public static let databaseTableName = "incoming_group_invites"

  public var id: String
  public var groupId: String
  public var inviterGroupDid: String
  public var inviterPairwiseDid: String
  public var inviterName: String
  /// Group name carried in the invite body. Nil: added in schema v4, and a peer that omits
  /// `group_name` leaves it nil.
  public var groupName: String?
  public var nonce: String
  public var receivedAt: Int64
  /// PENDING, ACCEPTED, REJECTED; REVIVED once an ignored invite was sent again, IGNORED when that
  /// is ignored too.
  public var status: String
  /// The group DID of the group's creator, the invite's `admin_did` (`docs/protocols/groups.md`,
  /// "Leaving and removal"). Nil: added in schema v13, and an inviter that does not know it, or an
  /// older client, leaves it out.
  public var adminDid: String?
  /// The inviter's `rk` as JSON text (`ik`, `otk`, `kem`, `caps`): what the Olm session to
  /// the inviter's group DID starts from when the invite is accepted. Nil for a row stored without
  /// one.
  public var rk: String?
  /// The disappearing-message lifetime in seconds the invite's chat starts with, nil when the invite
  /// carries no timer.
  public var timerSecs: Int?
  /// The revision of that timer, nil with it.
  public var timerRev: Int64?

  public init(
    id: String,
    groupId: String,
    inviterGroupDid: String,
    inviterPairwiseDid: String,
    inviterName: String,
    groupName: String? = nil,
    nonce: String,
    receivedAt: Int64,
    status: String,
    adminDid: String? = nil,
    rk: String? = nil,
    timerSecs: Int? = nil,
    timerRev: Int64? = nil
  ) {
    self.id = id
    self.groupId = groupId
    self.inviterGroupDid = inviterGroupDid
    self.inviterPairwiseDid = inviterPairwiseDid
    self.inviterName = inviterName
    self.groupName = groupName
    self.nonce = nonce
    self.receivedAt = receivedAt
    self.status = status
    self.adminDid = adminDid
    self.rk = rk
    self.timerSecs = timerSecs
    self.timerRev = timerRev
  }

  /// The columns, in Room's order, under Room's names.
  enum CodingKeys: String, CodingKey, CaseIterable {
    case id
    case groupId = "group_id"
    case inviterGroupDid = "inviter_group_did"
    case inviterPairwiseDid = "inviter_pairwise_did"
    case inviterName = "inviter_name"
    case groupName = "group_name"
    case nonce
    case receivedAt = "received_at"
    case status
    case adminDid = "admin_did"
    case rk
    case timerSecs = "timer_secs"
    case timerRev = "timer_rev"
  }

  public var description: String { "IncomingGroupInviteRecord(status=\(status))" }

  public var debugDescription: String { description }
}
