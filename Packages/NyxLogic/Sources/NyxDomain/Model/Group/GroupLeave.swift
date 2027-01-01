/// Why a member's row in a group is a tombstone, or why a membership of ours ended
/// (`docs/protocols/groups.md`, "Leaving and removal"). The raw value is the Kotlin name, which
/// nyx-android stores.
public enum GroupMemberLeftReason: String, Sendable, Hashable, CaseIterable {
  /// The member sent `group-leave` from their own group DID.
  case left = "LEFT"

  /// The group's creator removed the member with `group-remove` (E4.1b).
  case removed = "REMOVED"

  /// The member moved to a new group DID (`did-rebind`): the row keeps the old DID spoken for, so
  /// no roster brings it back.
  case moved = "MOVED"

  /// The member who invited us refused our accept (`group-refused`) and never took us in: the
  /// reason of our own ended membership only, never of a member's row. It reads to the user as a
  /// removal, but bars no later invite.
  case notTakenIn = "NOT_TAKEN_IN"
}

/// What `GroupRepository.recordMemberLeft` did with a `group-leave`. Only `left` wrote anything.
/// The raw value is the Kotlin name.
public enum GroupLeaveOutcome: String, Sendable, Hashable, CaseIterable {
  /// The sender's row is now a tombstone, the participants and the roster queue follow.
  case left = "LEFT"

  /// The sender had already left; nothing changed.
  case alreadyLeft = "ALREADY_LEFT"

  /// We hold no member record of our own for the group.
  case notOurGroup = "NOT_OUR_GROUP"

  /// The sender is not a member of the group.
  case unknownMember = "UNKNOWN_MEMBER"

  /// The sender DID is one of our own group DIDs.
  case ourOwnDid = "OUR_OWN_DID"
}

/// What `GroupRepository.recordMemberRemoved` did with a `group-remove`
/// (`docs/protocols/groups.md`, "Leaving and removal"). Only `removed`, `removedUnknown`,
/// `removedUs` and `pendingCreator` wrote anything. The raw value is the Kotlin name.
public enum GroupRemoveOutcome: String, Sendable, Hashable, CaseIterable {
  /// The named member's row is now a tombstone, the participants and the roster queue follow.
  case removed = "REMOVED"

  /// The named DID was no member we knew yet: it now has a removal's tombstone, so a roster that
  /// still lists it does not add it.
  case removedUnknown = "REMOVED_UNKNOWN"

  /// The frame named our own group DID: the group is closed on this device.
  case removedUs = "REMOVED_US"

  /// The named member had already left or been removed; nothing changed.
  case alreadyGone = "ALREADY_GONE"

  /// We hold no member record of our own for the group.
  case notOurGroup = "NOT_OUR_GROUP"

  /// We do not know who created the group yet: the removal is kept, and applied once a roster
  /// names its sender as the creator, or discarded once one names somebody else.
  case pendingCreator = "PENDING_CREATOR"

  /// The sender is not the group's creator as our own row records it, or left the group.
  case notCreator = "NOT_CREATOR"

  /// The frame named the creator, the one member a removal cannot name.
  case namesCreator = "NAMES_CREATOR"

  /// The named DID is no member of the group, and this device holds it elsewhere: one of our own
  /// group DIDs, another group's member, another conversation's participant or the mediator.
  case didInUse = "DID_IN_USE"

  /// The sender DID is one of our own group DIDs.
  case ourOwnDid = "OUR_OWN_DID"
}

/// What one fan-out of a group control frame did: the `group-members` roster or our `group-leave`.
public struct GroupFanOutResult: Sendable, Hashable {
  /// Recipients whose frame was handed to the socket on this attempt.
  public var sent: Int
  /// Recipients still waiting in the outbox. The next authenticated connection replays them.
  public var queued: Int
  /// Those of `queued` whose time has not come: nothing was tried for them.
  public var held: Int

  public init(sent: Int, queued: Int, held: Int = 0) {
    self.sent = sent
    self.queued = queued
    self.held = held
  }

  /// True once no recipient is left waiting for this frame.
  public var isComplete: Bool { queued == 0 }
}
