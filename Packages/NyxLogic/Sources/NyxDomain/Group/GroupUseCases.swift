import Foundation
import NyxFoundation

/// Creates a new group conversation.
///
/// Creates a group with the current user as the first member and generates a unique group DID for
/// messaging. The DID is registered with the mediator, so with no connection it fails at once with
/// `GroupFailure.socketNotConnected`. A picture chosen at creation is set as the group's picture
/// once the group exists; one that cannot be set leaves the group created without it.
public struct CreateGroupUseCase: Sendable {
  private let groupRepository: any GroupRepository
  private let requireConnection: RequireConnectionUseCase
  private let defaultTimer: ApplyDefaultChatTimerUseCase?
  private let setGroupPicture: SetGroupPictureUseCase?

  /// `defaultTimer` gives the new group the lifetime chosen for new chats; nil leaves it without.
  /// `setGroupPicture` sends the picture chosen at creation; nil drops it.
  public init(
    groupRepository: any GroupRepository, requireConnection: RequireConnectionUseCase,
    defaultTimer: ApplyDefaultChatTimerUseCase? = nil,
    setGroupPicture: SetGroupPictureUseCase? = nil
  ) {
    self.groupRepository = groupRepository
    self.requireConnection = requireConnection
    self.defaultTimer = defaultTimer
    self.setGroupPicture = setGroupPicture
  }

  /// - Returns: the group conversation, or `AppError.validationError` for a blank name, which
  ///   reaches no repository. The name is trimmed first.
  public func callAsFunction(groupName: String, picture: Data? = nil) async
    -> AppResult<Conversation>
  {
    if groupName.isBlank {
      return .error(.validationError(message: "Group name cannot be empty"))
    }
    // A cancelled wait leaves nobody to read the answer, so it is not told apart from a refusal
    if (try? await requireConnection()) != true {
      return .error(GroupFailure.socketNotConnected.appError)
    }
    let result = await groupRepository.createGroup(groupName: groupName.kotlinTrimmed)
    if case .success(let group) = result {
      await defaultTimer?(conversationId: group.id)
      if let picture { _ = try? await setGroupPicture?(groupId: group.id, jpeg: picture) }
    }
    return result
  }
}

/// Sends a group invite to a contact.
///
/// The invite is sent through the existing pairwise channel with the contact. A nonce is generated
/// for validating the accept response. With no connection to the mediator it fails at once with
/// `GroupFailure.socketNotConnected`, before a nonce is spent.
///
/// On a linked device the main device sends it (`relay`): the answer comes to the root, and only
/// the device that made the invite's key can open it.
public struct SendGroupInviteUseCase: Sendable {
  private let groupRepository: any GroupRepository
  private let requireConnection: RequireConnectionUseCase
  private let relay: (any CodeRelay)?

  public init(
    groupRepository: any GroupRepository, requireConnection: RequireConnectionUseCase,
    relay: (any CodeRelay)? = nil
  ) {
    self.groupRepository = groupRepository
    self.requireConnection = requireConnection
    self.relay = relay
  }

  /// Stores a round of invites to several contacts before the first is sent
  /// (`GroupRepository.queueGroupInvites`): at Maximum they go a gap apart, and the app may be
  /// closed meanwhile. Below it, or on a linked device, whose invites the main device sends,
  /// nothing is stored.
  public func queue(
    groupId: String, invites: [(contactPairwiseDid: String, contactName: String)]
  ) async {
    if !requireConnection.isMaximum || invites.count < 2 { return }
    if let relay, await relay.isLinked() { return }
    await groupRepository.queueGroupInvites(groupId: groupId, invites: invites)
  }

  /// - Returns: the invite, or `AppError.validationError` for a blank group id or contact DID,
  ///   which reaches no repository.
  public func callAsFunction(groupId: String, contactPairwiseDid: String, contactName: String) async
    -> AppResult<GroupInvite>
  {
    if groupId.isBlank {
      return .error(.validationError(message: "Group ID cannot be empty"))
    }
    if contactPairwiseDid.isBlank {
      return .error(.validationError(message: "Contact DID cannot be empty"))
    }
    if (try? await requireConnection()) != true {
      return .error(GroupFailure.socketNotConnected.appError)
    }
    if let relay, await relay.isLinked() {
      let failure: GroupFailure =
        switch await relay.inviteToGroup(id: groupId, pairwiseDid: contactPairwiseDid) {
        case .taken: .doneOnMainDevice
        case .mainAway: .mainDeviceAway
        case .outdated: .mainDeviceOutdated
        case .mainOnly: .inviteOnMainDevice
        case .clocksDiffer: .deviceClocksDiffer
        case .refused, .invalid, .known: .unexpectedResult
        }
      return .error(failure.appError)
    }
    return await groupRepository.sendGroupInvite(
      groupId: groupId, contactPairwiseDid: contactPairwiseDid, contactName: contactName)
  }
}

/// Where the contacts a group knows stand for an invite to it (`docs/protocols/groups.md`).
///
/// Lets the invite picker mark who is already in the group, who already has an invite waiting, and
/// who the group's creator removed, so nobody receives the same invite twice and only the creator
/// invites back a member they removed. A member whose membership ended any other way can be invited
/// again.
public struct GetGroupInviteStandingUseCase: Sendable {
  private let groupRepository: any GroupRepository

  public init(groupRepository: any GroupRepository) {
    self.groupRepository = groupRepository
  }

  /// - Parameter groupId: the group to look up.
  /// - Returns: where each contact stands; nobody is marked when the group id is blank.
  public func callAsFunction(groupId: String) async throws -> GroupInviteStanding {
    if groupId.isBlank { return GroupInviteStanding() }
    return try await groupRepository.getInviteStanding(groupId: groupId)
  }
}

/// Observes the members of a group.
public struct GetGroupMembersUseCase: Sendable {
  private let groupRepository: any GroupRepository

  public init(groupRepository: any GroupRepository) {
    self.groupRepository = groupRepository
  }

  public func callAsFunction(groupId: String) -> AsyncThrowingStream<[GroupMember], any Error> {
    groupRepository.getGroupMembers(groupId: groupId)
  }
}

/// Observes every member a group has listed, those who left included, so the chat screen can still
/// name the senders of their old messages.
public struct GetGroupSendersUseCase: Sendable {
  private let groupRepository: any GroupRepository

  public init(groupRepository: any GroupRepository) {
    self.groupRepository = groupRepository
  }

  public func callAsFunction(groupId: String) -> AsyncThrowingStream<[GroupMember], any Error> {
    groupRepository.getGroupSenders(groupId: groupId)
  }
}

/// Observes the names of the members who left each group, by group id and then by their group
/// DID, so the chat list can still name the sender of a group's last message after that sender
/// left.
public struct GetLeftGroupMemberNamesUseCase: NoParamsUseCase {
  private let groupRepository: any GroupRepository

  public init(groupRepository: any GroupRepository) {
    self.groupRepository = groupRepository
  }

  public func callAsFunction() -> AsyncThrowingStream<[String: [String: String]], any Error> {
    groupRepository.getLeftMemberNames()
  }
}

/// Observes who administers a group (`docs/protocols/groups.md`, "Handing the group over"): only
/// the admin is offered the removal of a member and the group's name and picture, and what the
/// admin's leave asks depends on who can take over.
public struct ObserveGroupAdminUseCase: Sendable {
  private let groupRepository: any GroupRepository

  public init(groupRepository: any GroupRepository) {
    self.groupRepository = groupRepository
  }

  public func callAsFunction(groupId: String) -> AsyncThrowingStream<GroupAdmin, any Error> {
    groupRepository.observeGroupAdmin(groupId: groupId)
  }
}

/// Asks who takes over a group we administer before its chat is deleted: the choice the leave sheet
/// would show, or nil where nobody is asked (we are not the admin, nobody else is in the group, or
/// this is a linked device).
public struct AskSuccessorUseCase: UseCase {
  private let groupRepository: any GroupRepository

  public init(groupRepository: any GroupRepository) {
    self.groupRepository = groupRepository
  }

  public func callAsFunction(_ groupId: String) async throws -> SuccessorChoice? {
    for try await admin in groupRepository.observeGroupAdmin(groupId: groupId) {
      guard admin.leavesOthers else { return nil }
      for try await members in groupRepository.getGroupMembers(groupId: groupId) {
        let named = members.map {
          SuccessorCandidate(groupDid: $0.groupDid, name: $0.shownName)
        }
        return LeaveAsAdmin.asked(of: admin, members: named, chosen: nil)?.choice
      }
      return nil
    }
    return nil
  }
}

/// Observes the groups whose creator removed us (`docs/protocols/groups.md`, "Leaving and
/// removal"), so a CLOSED group reads as removed rather than left.
public struct GetGroupsWeWereRemovedFromUseCase: NoParamsUseCase {
  private let groupRepository: any GroupRepository

  public init(groupRepository: any GroupRepository) {
    self.groupRepository = groupRepository
  }

  public func callAsFunction() -> AsyncThrowingStream<Set<String>, any Error> {
    groupRepository.getGroupsWeWereRemovedFrom()
  }
}

/// Observes the pending incoming group invites.
public struct GetPendingGroupInvitesUseCase: Sendable {
  private let groupRepository: any GroupRepository

  public init(groupRepository: any GroupRepository) {
    self.groupRepository = groupRepository
  }

  public func callAsFunction() -> AsyncThrowingStream<[IncomingGroupInvite], any Error> {
    groupRepository.getPendingIncomingInvites()
  }
}

/// Accepts an incoming group invite.
///
/// Creates a new group DID for the user, registers it with the mediator, sends the accept message
/// to the inviter, and creates the group conversation locally.
///
/// The display name shared with the group is resolved internally from the stored user profile.
/// When no profile name is available an empty string is used, and remote peers fall back to
/// rendering the DID tail in the member list rather than a hardcoded placeholder.
public struct AcceptGroupInviteUseCase: Sendable {
  private let groupRepository: any GroupRepository
  private let userRepository: any UserRepository
  private let requireConnection: RequireConnectionUseCase

  public init(
    groupRepository: any GroupRepository, userRepository: any UserRepository,
    requireConnection: RequireConnectionUseCase
  ) {
    self.groupRepository = groupRepository
    self.userRepository = userRepository
    self.requireConnection = requireConnection
  }

  /// What this device holds of the invite to `groupId` from `inviterGroupDid`, as a linked device
  /// of ours names it.
  public func invite(to groupId: String, from inviterGroupDid: String) async throws -> NamedInvite {
    try await groupRepository.incomingInvite(groupId: groupId, inviterGroupDid: inviterGroupDid)
  }

  /// - Parameter inviteId: the id of the incoming invite to accept.
  /// - Returns: the group conversation id (equal to the protocol `group_id`), or
  ///   `AppError.validationError` for a blank invite id, which reaches no repository.
  /// - Throws: `CancellationError` when the profile read is cancelled.
  public func callAsFunction(inviteId: String) async throws -> AppResult<String> {
    if inviteId.isBlank {
      return .error(.validationError(message: "Invite ID cannot be empty"))
    }
    // The accept registers a new group DID with the mediator
    if try await !requireConnection() { return .error(GroupFailure.socketNotConnected.appError) }
    let ourDisplayName: String
    do {
      ourDisplayName = (try await userRepository.getCurrentUser()?.displayName ?? "").kotlinTrimmed
    } catch let cancellation as CancellationError {
      throw cancellation
    } catch {
      // A missing name is not worth failing an accept over.
      ourDisplayName = ""
    }
    return await groupRepository.acceptIncomingInvite(
      inviteId: inviteId, ourDisplayName: ourDisplayName)
  }
}

/// Rejects an incoming group invite.
public struct RejectGroupInviteUseCase: Sendable {
  private let groupRepository: any GroupRepository

  public init(groupRepository: any GroupRepository) {
    self.groupRepository = groupRepository
  }

  /// - Returns: the repository's result, or `AppError.validationError` for a blank invite id,
  ///   which reaches no repository.
  public func callAsFunction(inviteId: String) async -> AppResult<Void> {
    if inviteId.isBlank {
      return .error(.validationError(message: "Invite ID cannot be empty"))
    }
    return await groupRepository.rejectIncomingInvite(inviteId: inviteId)
  }
}

/// Leaves a group (`docs/protocols/groups.md`, "Leaving and removal"): nyx-android's
/// `LeaveGroupUseCase`. The conversation becomes CLOSED and keeps its history, and every other
/// member is told through the leave outbox.
///
/// Success means the leave is recorded on this device. The `group-leave` frames that did not go out
/// at once are replayed by `RetryPendingGroupFramesUseCase` on the next authenticated connection,
/// so the caller has nothing to wait for.
///
/// The leave closes the conversation, and a closed conversation owes its members no control frame,
/// so the deletes for everyone still queued for the group's members are sent first, for up to
/// `flushTimeout`; what has not gone by then is dropped with the leave.
public struct LeaveGroupUseCase: Sendable {
  private let groupRepository: any GroupRepository
  private let flushControlOutbox: FlushControlOutboxUseCase
  private let flushTimeout: Duration

  /// `flushTimeout` is how long the leave waits for the control outbox to go out.
  public init(
    groupRepository: any GroupRepository, flushControlOutbox: FlushControlOutboxUseCase,
    flushTimeout: Duration = .seconds(5)
  ) {
    self.groupRepository = groupRepository
    self.flushControlOutbox = flushControlOutbox
    self.flushTimeout = flushTimeout
  }

  /// - Returns: success once the leave is recorded, or `AppError.validationError` for a blank
  ///   group id, which reaches no repository.
  public func callAsFunction(groupId: String, successor: String? = nil) async -> AppResult<Void> {
    if groupId.isBlank {
      return .error(.validationError(message: "Group ID cannot be empty"))
    }
    await withTaskGroup(of: Void.self) { [flushControlOutbox, flushTimeout] group in
      group.addTask { _ = try? await flushControlOutbox(actedIn: groupId) }
      group.addTask { try? await Task.sleep(for: flushTimeout) }
      await group.next()
      group.cancelAll()
    }
    return await groupRepository.leaveGroup(groupId: groupId, successor: successor).map { _ in }
  }
}

/// Removes a member from a group we created (`docs/protocols/groups.md`, "Leaving and removal"):
/// nyx-android's `RemoveGroupMemberUseCase`. The member's row becomes a tombstone, and every
/// member, the removed one included, is told through the remove outbox.
///
/// Only the group's creator may remove a member; the repository refuses anyone else, and a member
/// who is not current. Success means the removal is recorded on this device. The `group-remove`
/// frames that did not go out at once are replayed by `RetryPendingGroupFramesUseCase` on the next
/// authenticated connection, so the caller has nothing to wait for.
public struct RemoveGroupMemberUseCase: Sendable {
  private let groupRepository: any GroupRepository

  public init(groupRepository: any GroupRepository) {
    self.groupRepository = groupRepository
  }

  /// - Returns: success once the removal is recorded, or `AppError.validationError` for a blank
  ///   group id or member, which reaches no repository.
  public func callAsFunction(groupId: String, memberGroupDid: String) async -> AppResult<Void> {
    if groupId.isBlank || memberGroupDid.isBlank {
      return .error(.validationError(message: "Group ID and member cannot be empty"))
    }
    return await groupRepository.removeMember(groupId: groupId, memberGroupDid: memberGroupDid)
      .map { _ in }
  }
}
