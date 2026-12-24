import NyxProtocol

/// A group invite this device sent to a contact, with the nonce its accept is checked against.
public struct GroupInvite: Sendable, Hashable {
  public var id: String
  public var groupId: String
  /// The contact we invited: their pairwise DID with us.
  public var inviteeContactId: String
  /// Our group DID that the invite carried.
  public var inviterGroupDid: String
  /// The nonce the accept has to carry.
  public var nonce: String
  /// The name we know the contact by.
  public var contactName: String
  public var createdAt: Int64
  public var status: GroupInviteStatus

  public init(
    id: String,
    groupId: String,
    inviteeContactId: String,
    inviterGroupDid: String,
    nonce: String,
    contactName: String,
    createdAt: Int64,
    status: GroupInviteStatus
  ) {
    self.id = id
    self.groupId = groupId
    self.inviteeContactId = inviteeContactId
    self.inviterGroupDid = inviterGroupDid
    self.nonce = nonce
    self.contactName = contactName
    self.createdAt = createdAt
    self.status = status
  }
}

/// Where a group invite stands. The raw value is the Kotlin name, which nyx-android stores.
public enum GroupInviteStatus: String, Sendable, Hashable, CaseIterable {
  /// Sent, waiting for the accept.
  case pending = "PENDING"
  /// Accepted.
  case accepted = "ACCEPTED"
  /// Rejected or ignored.
  case rejected = "REJECTED"
  /// Expired.
  case expired = "EXPIRED"
  /// We left the group before the invitee answered; an accept is owed our `group-leave`.
  case cancelled = "CANCELLED"
  /// Incoming only: an ignored invite its inviter sent again, waiting for the user a second time.
  case revived = "REVIVED"
  /// Incoming only: a revived invite the user ignored again; a further resend is dropped.
  case ignored = "IGNORED"
}

/// What `GroupRepository.markInviteAccepted` recorded for an accept of one of our invites. The raw
/// value is the Kotlin name.
public enum GroupInviteAcceptOutcome: String, Sendable, Hashable, CaseIterable {
  /// A new member joined, and the roster is queued for every other member.
  case joined = "JOINED"

  /// The accepter's group DID was already in the group (`docs/protocols/groups.md`, "Creating and
  /// joining"): only the invite changed, and nobody is owed a roster.
  case alreadyMember = "ALREADY_MEMBER"
}

/// Where the contacts this device ties to a group stand for an invite to it, as the add-members
/// picker shows them (`docs/protocols/groups.md`). Each set holds the pairwise DIDs of our
/// one-to-one chats, and no DID is in more than one of them; a contact in none can be invited.
///
/// A contact is tied to a group DID by the accept of an invite of ours that names them, or by their
/// own invite to us.
///
/// Its description gives the counts only: every element is a contact's pairwise DID.
public struct GroupInviteStanding: Sendable, Hashable, CustomStringConvertible,
  CustomDebugStringConvertible
{
  /// Contacts with a group DID that is a current member of the group: "Already in the group".
  public var memberPairwiseDids: Set<String>
  /// Contacts with an invite of ours to the group still pending: "Already invited".
  public var invitedPairwiseDids: Set<String>
  /// Contacts whose membership the group's creator ended by a removal, whom only the creator may
  /// invite back; always empty on the creator's own device.
  public var removedPairwiseDids: Set<String>

  public init(
    memberPairwiseDids: Set<String> = [],
    invitedPairwiseDids: Set<String> = [],
    removedPairwiseDids: Set<String> = []
  ) {
    self.memberPairwiseDids = memberPairwiseDids
    self.invitedPairwiseDids = invitedPairwiseDids
    self.removedPairwiseDids = removedPairwiseDids
  }

  public var description: String {
    "GroupInviteStanding(members=\(memberPairwiseDids.count), "
      + "invited=\(invitedPairwiseDids.count), removed=\(removedPairwiseDids.count))"
  }

  public var debugDescription: String { description }
}

/// A group invite this device received from a contact.
///
/// Its description names its time only: every other field is a DID, a name, an id or the nonce.
public struct IncomingGroupInvite: Sendable, Hashable, CustomStringConvertible,
  CustomDebugStringConvertible
{
  public var groupId: String
  /// The inviter's group DID.
  public var inviterGroupDid: String
  /// The inviter's pairwise DID, from the DIRECT chat the invite came over.
  public var inviterPairwiseDid: String
  /// The name we know the inviter by: from the DIRECT conversation we share with
  /// `inviterPairwiseDid`, else the name the invite body carries.
  public var inviterName: String
  /// What the user calls the inviter, filled when a waiting invite is read to be shown; never
  /// stored, and never the name the group gets for them.
  public var inviterNickname: String?
  /// The name to show for the inviter: the nickname, else `inviterName`.
  public var shownInviterName: String { inviterNickname ?? inviterName }
  public var nonce: String
  public var receivedAt: Int64
  /// The local row id, which accepting and rejecting the invite take. Empty for an invite built
  /// without one, as a preview builds it.
  public var id: String
  /// The name the inviter gave the group, from the invite body; empty when the peer sent none.
  public var groupName: String
  /// The pairwise DID the inviter addressed the invite to, from the body's `invitee`; nil when the
  /// inviter's client sends none. Only the invite as it arrives carries it: it is not stored, so an
  /// invite read back from the database has none.
  public var inviteePairwiseDid: String?
  /// The group DID of the group's creator, from the body's `admin_did` (`docs/protocols/groups.md`,
  /// "Leaving and removal"); nil when the inviter's client sends none, or the inviter does not know
  /// it. Stored with the invite, and recorded as the group's creator when it is accepted.
  public var adminDid: String?
  /// The inviter's `rk`: the keys the Olm session to `inviterGroupDid` starts from. Nil for a row
  /// stored without one.
  public var bundle: PeerBundle?
  /// The timer the invite's chat starts with, from the body's `timer` member (`ChatTimerCodec`);
  /// nil when the invite carries none.
  public var timer: ChatTimer?

  public init(
    groupId: String,
    inviterGroupDid: String,
    inviterPairwiseDid: String,
    inviterName: String,
    nonce: String,
    receivedAt: Int64,
    id: String = "",
    groupName: String = "",
    inviteePairwiseDid: String? = nil,
    adminDid: String? = nil,
    bundle: PeerBundle? = nil,
    timer: ChatTimer? = nil
  ) {
    self.groupId = groupId
    self.inviterGroupDid = inviterGroupDid
    self.inviterPairwiseDid = inviterPairwiseDid
    self.inviterName = inviterName
    self.nonce = nonce
    self.receivedAt = receivedAt
    self.id = id
    self.groupName = groupName
    self.inviteePairwiseDid = inviteePairwiseDid
    self.adminDid = adminDid
    self.bundle = bundle
    self.timer = timer
  }

  public var description: String { "IncomingGroupInvite(receivedAt=\(receivedAt))" }

  public var debugDescription: String { description }
}

/// A member of a group, as a `group-members` roster lists them.
///
/// Its description names `isAdmin` only: the name and the DID are what the app keeps out of logs.
public struct GroupMember: Sendable, Hashable, CustomStringConvertible,
  CustomDebugStringConvertible
{
  public var name: String
  public var groupDid: String
  /// The roster entry is marked `"admin": true`: the member who created the group
  /// (`docs/protocols/groups.md`, "Leaving and removal"). Only a roster carries it; a member read
  /// from the database has false.
  public var isAdmin: Bool
  /// The picture of the contact an invite tied to this member, nil when none or no such contact.
  public var picture: AttachmentImageRef?
  /// What the user calls the contact an invite tied to this member, nil when none or no such
  /// contact. It stays on this phone: `name` is what the group knows and what goes out.
  public var nickname: String?
  /// The name to show for the member: the nickname, else the group's.
  public var shownName: String { nickname ?? name }
  /// What colours the member's generated avatar: the id of our direct chat with them when there is
  /// one, else the first DID the group knew them by (a member who moved keeps it). It stays on
  /// this phone and is never logged. Without a lookup it is the group DID.
  public var avatarSeed: String

  public init(
    name: String, groupDid: String, isAdmin: Bool = false, picture: AttachmentImageRef? = nil,
    nickname: String? = nil, avatarSeed: String? = nil
  ) {
    self.name = name
    self.groupDid = groupDid
    self.isAdmin = isAdmin
    self.picture = picture
    self.nickname = nickname
    self.avatarSeed = avatarSeed ?? groupDid
  }

  public var description: String { "GroupMember(isAdmin=\(isAdmin))" }

  public var debugDescription: String { description }
}

/// How a member of a group looks: what colours their avatar, the picture their row shows and the
/// nickname the user gave them.
public struct MemberLook: Sendable, Hashable {
  public var seed: String
  public var picture: AttachmentImageRef?
  public var nickname: String?

  public init(seed: String, picture: AttachmentImageRef?, nickname: String? = nil) {
    self.seed = seed
    self.picture = picture
    self.nickname = nickname
  }
}
