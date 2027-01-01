import NyxFoundation

/// The group chats of this device: creation, invites, members and the group control frames.
///
/// All group communication flows through the existing pairwise channels, for privacy.
public protocol GroupRepository: Sendable {
  // MARK: Group creation and management

  /// Creates a new group named `groupName` and generates our group DID for it.
  ///
  /// The group DID is registered with the mediator before the call returns; a registration
  /// failure fails the whole creation rather than leaving an unroutable group behind.
  ///
  /// - Returns: the created group conversation. Its `id` is the protocol `group_id`: the two are
  ///   the same value everywhere in the group flow, so a conversation id can be passed straight to
  ///   `sendGroupInvite`, `getOurGroupDid` and `getOtherMemberDids`.
  func createGroup(groupName: String) async -> AppResult<Conversation>

  /// Our group DID in `groupId`.
  func getOurGroupDid(groupId: String) async throws -> String?

  /// The current members of a group; members who left are not listed.
  ///
  /// Cold: each stream reads the store when it is iterated and yields again on every change,
  /// until the caller stops iterating.
  func getGroupMembers(groupId: String) -> AsyncThrowingStream<[GroupMember], any Error>

  /// Every member a group has listed, those who left included, for naming the senders of its
  /// messages: a member who left keeps the name their old messages are signed with.
  ///
  /// Cold: each stream reads the store when it is iterated and yields again on every change,
  /// until the caller stops iterating.
  func getGroupSenders(groupId: String) -> AsyncThrowingStream<[GroupMember], any Error>

  /// The names of the members who left, by group id and then by their group DID, across every
  /// group. A member who left is no longer a conversation participant, so the chat-list preview
  /// and message search read their name from here to sign the member's old messages.
  ///
  /// Cold: each stream reads the store when it is iterated and yields again on every change,
  /// until the caller stops iterating.
  func getLeftMemberNames() -> AsyncThrowingStream<[String: [String: String]], any Error>

  /// The nickname the user gave each member who is a contact of theirs, by group DID, across every
  /// group. A contact whose chat is hidden is left out.
  func getMemberNicknames() async throws -> [String: String]

  /// Who administers `groupId` (`docs/protocols/groups.md`, "Handing the group over"). Only the
  /// admin may remove a member (`removeMember`) or change the group's name and picture.
  ///
  /// Cold: each stream reads the store when it is iterated and yields again on every change,
  /// until the caller stops iterating.
  func observeGroupAdmin(groupId: String) -> AsyncThrowingStream<GroupAdmin, any Error>

  /// The groups whose creator removed us, or that never took us in after inviting us, and that we
  /// have not joined and left again since (`docs/protocols/groups.md`, "Leaving and removal"). A
  /// group conversation that is `closed` and listed here reads as closed by a removal, not by our
  /// own leave.
  ///
  /// Cold: each stream reads the store when it is iterated and yields again on every change,
  /// until the caller stops iterating.
  func getGroupsWeWereRemovedFrom() -> AsyncThrowingStream<Set<String>, any Error>

  /// The current members of a group, read once; members who left are not listed.
  func getGroupMembersSnapshot(groupId: String) async throws -> [GroupMember]

  /// The member DIDs a group message is routed to: without us and without members who left.
  func getOtherMemberDids(groupId: String) async throws -> [String]

  /// Whether an invite we sent for `groupId` by `writtenAt` still waits for its answer: a message
  /// written then, in a group with no member to take it yet, may still get one.
  func hasPendingInvites(groupId: String, writtenAt: Int64) async throws -> Bool

  /// The members of `groupId` a message written at `writtenAt` never goes to: each joined after it,
  /// and not through an invite of ours that was out by then (`docs/protocols/groups.md`,
  /// "Messages").
  func getMembersJoinedAfter(groupId: String, writtenAt: Int64) async throws -> [String]

  /// The group a peer's group DID belongs to, for routing an inbound frame from that DID.
  ///
  /// Fails closed. Our own group DID always resolves to nil, so a frame that claims to come from
  /// us is never filed as inbound or allowed to confirm our messages. A DID that more than one
  /// group lists also resolves to nil: the frame carries nothing else that says which group it
  /// belongs to.
  ///
  /// A member who left resolves to nil, like a stranger, so their frames are dropped.
  ///
  /// - Returns: the group id (which is also the group conversation's id), or nil when no other
  ///   current member uses `groupDid`, when one of our own membership rows carries it, or when
  ///   members of more than one group carry it.
  func findGroupIdByMemberDid(_ groupDid: String) async throws -> String?

  // MARK: Outgoing invites (we send)

  /// Creates a group invite to a contact and sends it over the existing pairwise channel with
  /// them.
  ///
  /// Refused, with nothing stored or sent, when the group's creator removed the contact
  /// (`GroupInviteStanding.removedPairwiseDids`) and we are not the creator: anybody else's invite
  /// would undo the creator's removal. This device can tell only for a contact it ties to a group
  /// DID the removal ended, which a member who joined through somebody else often cannot. The rest
  /// is refused on the invitee's device (`storeIncomingInvite`, `acceptIncomingInvite`), and an
  /// accept is checked again once it arrives (`markInviteAccepted`). Every other contact, a member
  /// who left included, can be invited, and accepts under a new group DID.
  ///
  /// - Parameters:
  ///   - groupId: the group to invite to.
  ///   - contactPairwiseDid: the contact's pairwise DID, from the existing 1:1 chat.
  ///   - contactName: the name we know them by.
  /// - Returns: the created invite, with the nonce its accept is checked against.
  func sendGroupInvite(groupId: String, contactPairwiseDid: String, contactName: String) async
    -> AppResult<GroupInvite>

  /// The pending outgoing invites of a group.
  func getPendingOutgoingInvites(groupId: String) async throws -> [GroupInvite]

  /// Where the contacts this device ties to `groupId` stand for an invite to it, for the
  /// add-members picker (`docs/protocols/groups.md`).
  ///
  /// A contact is tied to a group DID by the accept of an invite of ours that linked them
  /// (`markInviteAccepted`), and by an invite of theirs to us that we accepted, the one we joined
  /// through or one stored as accepted (`storeIncomingInvite`). Then, first match wins:
  /// - a tied group DID is a current member of the group: a member;
  /// - an invite of ours to them is still `pending`: invited;
  /// - a tied group DID's membership was ended by the creator's removal, and we are not the
  ///   creator: removed, which only the creator may invite back.
  ///
  /// Everybody else can be invited: a member who left, somebody whose invite was rejected or
  /// cancelled, a contact whose accept linked no group DID, and a member we cannot tie to a
  /// contact. Blank DIDs are left out.
  func getInviteStanding(groupId: String) async throws -> GroupInviteStanding

  /// Validates an incoming group-invite-accept: `nonce` and `groupId` match an invite that is
  /// pending, or that our own leave cancelled (`markInviteAccepted` then owes its accepter our
  /// `group-leave`).
  ///
  /// An early filter: `markInviteAccepted` checks the invite again inside the transaction that
  /// records the accept.
  ///
  /// - Returns: the original invite if valid, nil otherwise.
  func validateInviteAccept(nonce: String, groupId: String) async throws -> GroupInvite?

  /// Marks an outgoing invite as accepted, adds the member, and queues the roster for every other
  /// member, all in one transaction.
  ///
  /// Queuing here rather than in `broadcastMemberList` ties the roster obligation to the member
  /// row: the accept frame is already recorded as processed and the invite is no longer
  /// `pending`, so a roster lost between two separate commits would never be redelivered.
  ///
  /// The invite is read and checked inside the same transaction, so nothing can claim
  /// `accepterGroupDid` or settle the invite between the checks and the writes. Refused with a
  /// failure, and nothing written, when the invite is gone or no longer `pending`, or when
  /// `accepterGroupDid` is new to the invite's group and already in use on this device outside
  /// it: another group has a row for it (our own included), another conversation names it as a
  /// participant, or it is the mediator's DID. The invite then stays as it was and no roster is
  /// queued.
  ///
  /// An accept from a DID the group already lists (`GroupInviteAcceptOutcome.alreadyMember`) is
  /// the answer of a device that joined through someone else (`docs/protocols/groups.md`, "Creating
  /// and joining"). It marks the invite accepted and nothing more: the member's row stays as it is,
  /// whatever name the accept carries, the conversation is not touched, and no roster is queued,
  /// because the group has not changed.
  ///
  /// The invite also records `accepterGroupDid` as the group DID the contact we invited answered
  /// from, but only when the accept names that contact: `accepterPairwiseDid`, the accept's
  /// `invitee`, has to be the pairwise DID the invite went to. The nonce alone only proves that
  /// the accept's author saw the invite, and a contact can relay an invite of ours to someone
  /// else. The link is also skipped when it would contradict a link this device already holds for
  /// the group: the DID answered for another contact, the contact answered from another DID, or an
  /// invite to us tied either of them to someone else. An accept that names nobody (an older
  /// client), names someone else, or contradicts a link is accepted all the same, and links
  /// nobody.
  ///
  /// When we did not create the group, an accept from a DID new to it is refused, and the invite
  /// marked `rejected`, while this device ties the contact the invite went to to a group DID the
  /// creator's removal ended, and to no current member: the removal may have arrived after the
  /// invite went out, and only the creator may invite back a member it removed.
  ///
  /// An accept of an invite our own leave cancelled (`leaveGroup`) writes no member and fails
  /// too, but first queues our `group-leave` for `accepterGroupDid` from the group DID the invite
  /// came from, and delivers it as the leave does.
  ///
  /// - Parameter accepterPairwiseDid: the pairwise DID the accept says its author has in their
  ///   chat with us (the body's `invitee`), or nil when it names none.
  /// - Parameter receivedAt: when the mediator received the accept, which times the "joined" line
  ///   the new member gets in the chat; nil takes our clock. The member's own times stay ours.
  /// - Returns: whether a new member joined, which is when the caller delivers the queued roster.
  func markInviteAccepted(
    nonce: String,
    accepterGroupDid: String,
    accepterName: String,
    accepterPairwiseDid: String?,
    receivedAt: Int64?
  ) async -> AppResult<GroupInviteAcceptOutcome>

  // MARK: Incoming invites (we receive)

  /// Stores an incoming group invite we received, or drops it without storing anything.
  ///
  /// Dropped: an invite we already hold (same nonce and group), an invite from a pairwise DID we
  /// have no direct chat with, and an invite whose group DID is the inviter's own pairwise DID or
  /// is already in use on this device outside the invite's group (another group's row, ours
  /// included, another conversation's participant, or the mediator's DID).
  ///
  /// An invite to a group we already have our own member row in is stored as `accepted`: it never
  /// reaches `getPendingIncomingInvites`, and it ties its inviter to their group DID for
  /// `getInviteStanding`. When the invite's group DID is a current member of that group other than
  /// us, and the invite is addressed to us (its `IncomingGroupInvite.inviteePairwiseDid` is our
  /// DID in the direct chat it came over), the inviter is owed an answer
  /// (`docs/protocols/groups.md`, "Creating and joining"): `group-invite-accept` from the group DID
  /// we already hold there, with the invite's nonce, our name in the group and that pairwise DID,
  /// the frame a normal accept sends. No group DID is minted and the group is not written again. An
  /// inviter whose group DID the group does not list gets no answer, so our group DID never goes to
  /// a DID outside the group. Neither does an invite addressed to someone else, or to nobody: a
  /// contact could relay us an invite a member sent to them, and our answer would settle it.
  ///
  /// An invite to a group whose creator removed us, which we have not joined again since, is
  /// stored as `rejected` unless it is the creator's own (it names its inviter's group DID as
  /// `IncomingGroupInvite.adminDid`): only the creator may invite back a member it removed, and an
  /// inviter can tell only the contacts it can tie to the removal.
  ///
  /// Every other invite is stored as `pending`.
  ///
  /// The answer is queued in the transaction that stores the invite, in the invite answer outbox,
  /// and goes to the socket right after the commit. Whatever does not go out waits for the
  /// reconnect sweep (`resendPendingInviteAnswer`); the queue keeps one answer per invite, and
  /// lets go of it once the group is no longer `active` for us.
  ///
  /// - Returns: success both when the invite is stored and when it is dropped, so a caller cannot
  ///   tell the two apart, and whether or not an answer went out; failure only when a read or
  ///   write throws.
  func storeIncomingInvite(_ invite: IncomingGroupInvite) async -> AppResult<Void>

  /// Groups whose answer to an invite is still owed to its inviter, oldest queue first.
  func getGroupsWithPendingInviteAnswer() async throws -> [String]

  /// Replays the invite answer outbox of `groupId`: the `group-invite-accept` each queued invite
  /// is owed, from our group DID there, with the name our member row holds now. With `ourDid`, only
  /// what is owed from that group DID of ours, as in every replay below. A row goes once
  /// its frame has been handed to the socket, and unsent once the answer is no longer owed: the
  /// group is not `active` for us, we are in it under another group DID, or the inviter is no
  /// longer a current member.
  ///
  /// - Returns: success with the counts of this attempt; failure only when the queue could not be
  ///   read or written.
  func resendPendingInviteAnswer(groupId: String, from ourDid: String?) async
    -> AppResult<GroupFanOutResult>

  /// Every pending incoming invite.
  ///
  /// Cold: each stream reads the store when it is iterated and yields again on every change,
  /// until the caller stops iterating.
  func getPendingIncomingInvites() -> AsyncThrowingStream<[IncomingGroupInvite], any Error>

  /// The invite to `groupId` that came from the group DID `inviterGroupDid`, as a linked device of
  /// ours names one: a row of ours that waits first, the newest of those, then the newest of any.
  func incomingInvite(groupId: String, inviterGroupDid: String) async throws -> NamedInvite

  /// Accepts an incoming group invite.
  ///
  /// Creates our group DID, registers it with the mediator, sends the accept message to the
  /// inviter and creates the group conversation locally. A mediator registration failure aborts
  /// the accept before anything is sent. The accept names our pairwise DID in the direct chat the
  /// invite came over, so the inviter links us to our group DID only when that is the DID they
  /// invited (`markInviteAccepted`).
  ///
  /// Refused with a failure when the inviter's group DID cannot be written into the group: it is
  /// the inviter's own pairwise DID, or it is already in use on this device outside the group (the
  /// same rule `storeIncomingInvite` applies). The check runs twice: before a group DID is minted,
  /// which covers invites stored before the intake checked, and again inside the transaction that
  /// writes the group, because a roster applied while the accept was going out can claim the DID.
  /// Either refusal marks the invite `rejected` and writes nothing else, so the invite modal does
  /// not offer it again. The second one comes after the accept went out, so the inviter lists us
  /// in a group this device never joins.
  ///
  /// Refused the same way, before a group DID is minted, when the group's creator removed us and
  /// the invite is not the creator's own, the rule `storeIncomingInvite` applies; this covers an
  /// invite that was already `pending` when the removal arrived.
  ///
  /// - Parameters:
  ///   - inviteId: the invite to accept.
  ///   - ourDisplayName: our name to share with the group. May be blank: peers then render the
  ///     DID tail rather than a placeholder name.
  /// - Returns: the group conversation id (equal to the protocol `group_id`).
  func acceptIncomingInvite(inviteId: String, ourDisplayName: String) async -> AppResult<String>

  /// Rejects an incoming group invite.
  func rejectIncomingInvite(inviteId: String) async -> AppResult<Void>

  // MARK: Member updates

  /// Updates group members from a group-members message.
  ///
  /// Adds every member the group does not list yet and rewrites the group conversation's
  /// participants to match. An existing row is never replaced: our own membership row stays
  /// untouched, and a member we already know keeps the name we hold, except the sender, who may
  /// rename themselves with a non-blank name. A new entry whose group DID is already in use on
  /// this device outside `groupId` (another group's row, ours included, another conversation's
  /// participant, or the mediator's DID) is skipped, and the rest still applies. Only the first
  /// `AppConstants.Group.maxRosterEntries` entries of `members` are applied.
  ///
  /// A member who left is never added back: the roster entry for their DID finds their tombstone
  /// and is skipped.
  ///
  /// The roster also names the group's creator (`docs/protocols/groups.md`, "Leaving and removal").
  /// When it is recorded on our row now, our roster is queued for the members who joined through
  /// our invites and goes out after the commit, and the removals kept while the creator was unknown
  /// (`recordMemberRemoved`) are settled in the same transaction: the creator's are applied, after
  /// the roster's new members, and every other one is discarded. One that removes us closes the
  /// group as a removal from the creator does. When we created the group, every member the roster
  /// adds is queued for each removal we made in it, and those go out after the commit too; whatever
  /// does not go out now waits for the reconnect sweep.
  ///
  /// Two authorisation checks gate the write, and both must hold:
  /// - we have our own membership row for `groupId`, so the group is one we actually joined;
  /// - `senderGroupDid` is already a known non-self member of that group who has not left.
  ///
  /// Without the second check any peer who learns a group id could rewrite that group's roster,
  /// inserting DIDs that then become valid message senders. Both are read in the transaction that
  /// writes the roster, so a leave or a removal of us that commits first leaves nothing written.
  ///
  /// - Parameter senderGroupDid: the `from` DID of the group-members frame.
  /// - Parameter receivedAt: when the mediator received the frame, which times the "joined" lines
  ///   for the members who join after us; nil takes our clock.
  /// - Parameter own: the list came from our main device, by `sync`: `senderGroupDid` is ours, so
  ///   the second check does not apply.
  func updateGroupMembers(
    groupId: String, senderGroupDid: String, members: [GroupMember], receivedAt: Int64?, own: Bool
  ) async -> AppResult<Void>

  /// Records a `group-leave`: `memberGroupDid` left `groupId` (`docs/protocols/groups.md`, "Leaving
  /// and removal").
  ///
  /// The caller has already checked that Navia authenticated the sender. This checks the other
  /// two conditions inside the transaction that writes: we hold our own member record for
  /// `groupId`, and `memberGroupDid` is a current member of it and not one of our own group DIDs.
  /// When both hold, one transaction marks the member's row as a tombstone (`left_at`, reason
  /// `left`), rewrites the group conversation's participants from the remaining members and drops
  /// the member's rows from the roster outbox. A second leave for the same member changes nothing.
  ///
  /// - Returns: success with what happened (only `GroupLeaveOutcome.left` wrote anything);
  ///   failure only when a read or write throws.
  /// `receivedAt` is when the mediator received the frame, which times the "left" line; nil takes
  /// our clock.
  ///
  /// `successorDid` is who the leaver names as the next admin, which hands the group on when the
  /// leaver is who our row records (`docs/protocols/groups.md`, "Handing the group over"). With
  /// `fromLinkedDevice` the leave came from a linked device of theirs, which names nobody: the
  /// admin's session is then kept for the word of their own phone.
  func recordMemberLeft(
    groupId: String, memberGroupDid: String, receivedAt: Int64?, successorDid: String?,
    fromLinkedDevice: Bool
  ) async -> AppResult<GroupLeaveOutcome>

  /// Records a `group-refused` (`docs/protocols/groups.md`, "A refused accept"):
  /// `senderGroupDid`, which the caller has checked Navia authenticated, says that it did not take
  /// us into `groupId`. The group is closed here, as a removal of us closes it, when the sender is
  /// who invited us, the invite named somebody else as the creator, we hold no row for that creator
  /// and the sender is the only other current member. It bars no later invite. In any other case
  /// nothing changes.
  ///
  /// - Returns: success with whether the group was closed; failure only when a read or write
  ///   throws.
  func recordInviteRefused(groupId: String, senderGroupDid: String) async -> AppResult<Bool>

  /// Records a `group-remove` (`docs/protocols/groups.md`, "Leaving and removal"): `senderGroupDid`
  /// removed `removedGroupDid` from `groupId`.
  ///
  /// The caller has already checked that Navia authenticated the sender. This checks the rest in
  /// the transaction that writes: we hold our own member record for `groupId`, `senderGroupDid` is
  /// the group's creator as that record names it, not one of our own DIDs and not a member who
  /// left, and `removedGroupDid` is not the creator. Anything else is dropped without a write. A
  /// creator the group holds no row for yet is taken: we joined through somebody else, and the
  /// roster that names the creator has not arrived.
  ///
  /// While our record names no creator yet, a removal that passes every check that does not need
  /// the creator is kept instead (`GroupRemoveOutcome.pendingCreator`): at most 64 per sender who
  /// is a current member, and 16 in all from every other sender (Android's
  /// `MAX_PENDING_REMOVALS_PER_MEMBER` and `MAX_PENDING_REMOVALS_FROM_NON_MEMBERS`), the oldest of
  /// the same bound going first, so no flood of other senders pushes out a member's. It
  /// is applied once a roster records its sender as the creator, and discarded once one records
  /// somebody else (`updateGroupMembers`).
  ///
  /// - `removedGroupDid` is another current member: the same writes as `recordMemberLeft`, with
  ///   reason `removed`.
  /// - `removedGroupDid` is a DID the group has no row for: it gets a tombstone with reason
  ///   `removed`, so a roster that still lists it does not add it, unless this device holds the
  ///   DID elsewhere.
  /// - `removedGroupDid` is our own group DID there: the group closes on this device as our own
  ///   leave closes it (`leaveGroup`), with its history kept and sending off, but the leave is owed
  ///   only to the members who joined through our invites; the membership is recorded as ended by
  ///   a removal, and the closing advertise of the DID and that leave follow the commit.
  ///
  /// - Returns: success with what happened; failure only when a read or write throws.
  /// `receivedAt` is when the mediator received the frame, which times the "removed" line; nil
  /// takes our clock. With `left` the creator tells us of a member who left while we were away: the
  /// same checks and writes, with reason `left`.
  func recordMemberRemoved(
    groupId: String, senderGroupDid: String, removedGroupDid: String, receivedAt: Int64?,
    left: Bool, deliveredAt: Int64?
  ) async -> AppResult<GroupRemoveOutcome>

  /// Removes `memberGroupDid` from `groupId` as the group's creator, and tells every member
  /// (`docs/protocols/groups.md`, "Leaving and removal").
  ///
  /// One transaction, run only for an `active` group we created, and for a current member other
  /// than us:
  /// - a `group_remove_outbox` row for every current member other than us, the removed member
  ///   included, carrying the group DID we send from; a member a roster adds later is queued for
  ///   it then (`updateGroupMembers`);
  /// - the member's row becomes a tombstone with reason `removed`, the conversation's participants
  ///   follow, and the member's rows leave the roster outbox.
  ///
  /// Once that has committed, the `group-remove` frames go to the socket, even when the caller is
  /// cancelled meanwhile; whatever does not go out now waits for the reconnect sweep
  /// (`resendPendingRemove`).
  ///
  /// - Returns: success with the counts of this first delivery once the removal has committed;
  ///   failure when we did not create `groupId`, the group is not `active`, `memberGroupDid` is
  ///   not a current member other than us, or the transaction failed, in which case nothing
  ///   changed.
  ///
  /// The transaction also owes the removal to our other devices (`SyncRecording`). `heard` is the
  /// removal of one of them, which this device carries out as its own.
  func removeMember(groupId: String, memberGroupDid: String, heard: HeardAction?) async
    -> AppResult<GroupFanOutResult>

  /// Groups whose `group-remove` is still owed to at least one member, oldest queue first.
  func getGroupsWithPendingRemove() async throws -> [String]

  /// Replays the remove outbox of `groupId`: a fresh `group-remove` for each removed member to
  /// every member still queued for it. A row goes once its frame has been handed to the socket.
  ///
  /// - Returns: success with the counts of this attempt; failure only when the queue could not be
  ///   read or written.
  func resendPendingRemove(groupId: String, from ourDid: String?) async
    -> AppResult<GroupFanOutResult>

  /// Deletes from Navia the keys of the group DIDs whose membership ended before `endedBefore`, in
  /// milliseconds since 1970 (`docs/protocols/groups.md`, "Leaving and removal"): groups we left,
  /// and groups whose creator removed us.
  ///
  /// A DID keeps its keys while a `group-leave` or a `group-remove` is still owed from it, and
  /// while one of our member rows holds it. Idempotent: a key already gone counts as deleted, and
  /// a DID whose keys are recorded as deleted is not touched again. Never opens Navia: a pass that
  /// finds it closed stops and leaves the rest for a later one.
  ///
  /// - Returns: success with how many DIDs had their keys deleted; failure only when a read or
  ///   write throws.
  func deleteKeysOfEndedMemberships(endedBefore: Int64) async -> AppResult<Int>

  /// Leaves `groupId` on this device and tells its other members (`docs/protocols/groups.md`,
  /// "Leaving and removal").
  ///
  /// One transaction, run only for an `active` group we hold our own member record for:
  /// - a `group_leave_outbox` row for every current member other than us (`left_at IS NULL`),
  ///   carrying the group DID we leave from;
  /// - the group's roster queue goes, and so do the invite answers it still owes and the removals
  ///   it kept for an unknown creator; its pending outgoing invites become `cancelled`, and every
  ///   current member row of the group goes, ours included; the tombstones of members who left
  ///   before us stay;
  /// - the conversation becomes `closed` and keeps its history and its participant list.
  ///
  /// Once that has committed, the closing advertise of the group DID we left is handed to the
  /// advertiser and the `group-leave` frames to the socket, even when the caller is cancelled
  /// meanwhile; whatever does not go out now waits in the outbox for the reconnect sweep
  /// (`resendPendingLeave`). The membership is recorded as ended, and the keys of the group DID we
  /// left are deleted once nothing is owed from it any more (`deleteKeysOfEndedMemberships`).
  ///
  /// - Returns: success with the counts of this first delivery once the leave has committed, also
  ///   when nothing went out yet; failure when `groupId` is not an `active` group of ours, or when
  ///   the transaction failed, in which case nothing changed.
  ///
  /// With `eraseMine` every queued leave carries `"erase": true`, which asks the members to delete
  /// the messages we sent to the group. The flag is stored with each outbox row, so every retry
  /// carries it.
  ///
  /// The transaction also owes the leave to our other devices (`SyncRecording`). `heard` is the
  /// leave of one of them; one from before we joined is refused, since it meant a membership that
  /// is over.
  func leaveGroup(groupId: String, eraseMine: Bool, heard: HeardAction?, successor: String?) async
    -> AppResult<GroupFanOutResult>

  /// Groups we left whose `group-leave` is still owed to at least one member, oldest queue first.
  func getGroupsWithPendingLeave() async throws -> [String]

  /// The DIDs of ours that the leave still owed for `groupId` goes from.
  func getPendingLeaveDids(groupId: String) async throws -> [String]

  /// Replays the leave outbox of `groupId`: a fresh `group-leave` from the group DID we left from
  /// to every member still queued. A row goes once its frame has been handed to the socket.
  ///
  /// - Returns: success with the counts of this attempt; failure only when the queue could not be
  ///   read or written.
  func resendPendingLeave(groupId: String, from ourDid: String?) async
    -> AppResult<GroupFanOutResult>

  /// Stores an invite as waiting for its turn for each of `invites`, a contact's pairwise DID and
  /// the name we know them by, in one transaction and before any of them is sent: an app that is
  /// closed part way through a round sends the rest later.
  func queueGroupInvites(
    groupId: String, invites: [(contactPairwiseDid: String, contactName: String)]
  ) async

  /// Sends the invites that still wait for their turn: with `ourDid` nil those that go on the main
  /// account, otherwise those of the chat whose mailbox it is, once its link has authenticated.
  func sendQueuedInvites(from ourDid: String?) async

  /// Sends the group's current roster to every member the roster outbox holds for `groupId`.
  ///
  /// `markInviteAccepted` queues the roster for every other member in the same transaction that
  /// adds the new member, so the obligation survives a process death between the accept and this
  /// call. This method then delivers that queue. A recipient stays queued until its frame is
  /// handed to the socket.
  ///
  /// - Returns: success once the queue has been worked through. `sent == 0` with `queued > 0`
  ///   means nothing went out yet: the socket was down, or every pack or send failed. Failure
  ///   means we are not a member of `groupId`, in which case the group's queue is dropped, or a
  ///   read or write on the roster path failed; rows not yet removed stay queued for the
  ///   reconnect sweep.
  func broadcastMemberList(groupId: String) async -> AppResult<GroupFanOutResult>

  /// Carries out each leave the user confirmed and the app died in: where the other devices of the
  /// account are told before the group is left, one of them may have left it on this device's word,
  /// or will. A leave that is running is not touched, nor is a group we joined after the leave.
  ///
  /// A group whose DID of ours is an isolated mailbox (`IsolatedMailboxes`) is finished when that
  /// mailbox's link has authenticated, `ourDid` being its DID; with nil, every other group is.
  func finishLeaves(from ourDid: String?) async

  /// Looks again for the admin of every group whose admin is somebody else, and hands it on where
  /// one who left has named a member who is here.
  func settleAdmins() async

  /// Groups whose roster is still queued for at least one recipient, oldest queue first.
  func getGroupsWithPendingRoster() async throws -> [String]

  /// Replays the roster outbox of `groupId`.
  ///
  /// Sends the group's current roster under a fresh message id to every member still queued. A
  /// queued recipient who is no longer a member drops out of the queue, and the whole queue goes
  /// when we are no longer in the group.
  ///
  /// - Returns: success with the counts of this attempt; failure only when the queue could not be
  ///   read or written.
  func resendPendingRoster(groupId: String, from ourDid: String?) async
    -> AppResult<GroupFanOutResult>
}

extension GroupRepository {
  /// The removal of a member the person made on this device.
  public func removeMember(groupId: String, memberGroupDid: String) async
    -> AppResult<GroupFanOutResult>
  {
    await removeMember(groupId: groupId, memberGroupDid: memberGroupDid, heard: nil)
  }

  /// The leave the person made on this device.
  public func leaveGroup(groupId: String, eraseMine: Bool = false, successor: String? = nil) async
    -> AppResult<GroupFanOutResult>
  {
    await leaveGroup(groupId: groupId, eraseMine: eraseMine, heard: nil, successor: successor)
  }

  /// `markInviteAccepted(nonce:accepterGroupDid:accepterName:accepterPairwiseDid:)` for an accept
  /// that names no pairwise DID.
  public func markInviteAccepted(nonce: String, accepterGroupDid: String, accepterName: String)
    async -> AppResult<GroupInviteAcceptOutcome>
  {
    await markInviteAccepted(
      nonce: nonce,
      accepterGroupDid: accepterGroupDid,
      accepterName: accepterName,
      accepterPairwiseDid: nil
    )
  }

  /// `markInviteAccepted(nonce:accepterGroupDid:accepterName:accepterPairwiseDid:receivedAt:)`
  /// stamped by our own clock.
  public func markInviteAccepted(
    nonce: String, accepterGroupDid: String, accepterName: String, accepterPairwiseDid: String?
  ) async -> AppResult<GroupInviteAcceptOutcome> {
    await markInviteAccepted(
      nonce: nonce, accepterGroupDid: accepterGroupDid, accepterName: accepterName,
      accepterPairwiseDid: accepterPairwiseDid, receivedAt: nil)
  }

  /// `updateGroupMembers(groupId:senderGroupDid:members:receivedAt:own:)` for a list another member
  /// sent, stamped by our own clock unless `receivedAt` is given.
  public func updateGroupMembers(
    groupId: String, senderGroupDid: String, members: [GroupMember], receivedAt: Int64? = nil
  ) async -> AppResult<Void> {
    await updateGroupMembers(
      groupId: groupId, senderGroupDid: senderGroupDid, members: members, receivedAt: receivedAt,
      own: false)
  }

  /// A leave that names nobody, from the leaver's own phone, stamped by our own clock unless
  /// `receivedAt` is given.
  public func recordMemberLeft(
    groupId: String, memberGroupDid: String, receivedAt: Int64? = nil
  ) async -> AppResult<GroupLeaveOutcome> {
    await recordMemberLeft(
      groupId: groupId, memberGroupDid: memberGroupDid, receivedAt: receivedAt, successorDid: nil,
      fromLinkedDevice: false)
  }

  /// `recordMemberRemoved(groupId:senderGroupDid:removedGroupDid:receivedAt:left:deliveredAt:)` for
  /// a removal that did not just arrive, stamped by our own clock unless `receivedAt` is given.
  public func recordMemberRemoved(
    groupId: String, senderGroupDid: String, removedGroupDid: String, receivedAt: Int64? = nil,
    left: Bool = false
  ) async -> AppResult<GroupRemoveOutcome> {
    await recordMemberRemoved(
      groupId: groupId, senderGroupDid: senderGroupDid, removedGroupDid: removedGroupDid,
      receivedAt: receivedAt, left: left, deliveredAt: nil)
  }
}

extension GroupRepository {
  public func resendPendingRoster(groupId: String) async -> AppResult<GroupFanOutResult> {
    await resendPendingRoster(groupId: groupId, from: nil)
  }

  public func resendPendingInviteAnswer(groupId: String) async -> AppResult<GroupFanOutResult> {
    await resendPendingInviteAnswer(groupId: groupId, from: nil)
  }

  public func resendPendingRemove(groupId: String) async -> AppResult<GroupFanOutResult> {
    await resendPendingRemove(groupId: groupId, from: nil)
  }

  public func resendPendingLeave(groupId: String) async -> AppResult<GroupFanOutResult> {
    await resendPendingLeave(groupId: groupId, from: nil)
  }
}

/// What this device holds of an invite a linked one names (`GroupRepository.incomingInvite`).
public enum NamedInvite: Sendable, Equatable {
  /// Its row here.
  case invite(String)
  /// We hold no such invite, and are in the group already.
  case member
  case unknown
}
