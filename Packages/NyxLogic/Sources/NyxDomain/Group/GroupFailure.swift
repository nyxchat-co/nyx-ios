import NyxFoundation

/// A group operation that failed for a known reason: nyx-android's `GroupFailure`
/// (`domain/group/GroupFailure.kt`). Callers log a failure by its name (`name`, the Android class
/// name), so each reason is its own case, named for what happened. The message is fixed text and
/// carries no DID, id, name or Navia text; `invitePackFailed` and `acceptPackFailed` add only the
/// type of the Navia error.
///
/// A repository answers a refusal as `appError`, a general error whose cause is the failure, so
/// `errorTypeName(_:)` names the reason where it would otherwise name `GeneralError`.
public enum GroupFailure: Error, Sendable, Hashable, CustomStringConvertible {
  /// We hold no member record of our own for the group.
  case notGroupMember
  /// The roster's sender is not a current member of the group.
  case senderNotGroupMember
  /// The group is not an active group of ours, so there is nothing to leave.
  case notActiveGroup
  /// The DID is not a current member of an active group we created.
  case memberNotRemovable
  /// There is no chat with the contact to send the invite over.
  case noDirectChat
  /// The group's creator removed this member, and only the creator may invite them back.
  case rejoinRefused
  /// The group has `AppConstants.Group.maxMembers` members already.
  case groupFull
  /// No invite matches.
  case inviteNotFound
  /// The invite was already settled.
  case inviteNotPending
  /// The invite was cancelled when we left the group.
  case inviteCancelledByLeave
  /// The accepter's group DID is already in use on this device.
  case accepterDidInUse
  /// The inviter's group DID is already in use on this device.
  case inviterDidInUse
  /// The inviter's keys in the invite were refused by the ratchet engine, so the invite is dropped.
  case inviteKeysRefused
  /// The socket is not connected.
  case socketNotConnected
  /// The socket refused the group invite.
  case socketRefused
  /// The contact is a member of the group already, so there is nothing to send.
  case alreadyMember
  /// The same invite went to this contact less than a minute ago.
  case resendTooSoon
  /// This is a linked device and the main device did not answer.
  case mainDeviceAway
  /// This is a linked device and the app on the main device is too old to do what it was asked.
  case mainDeviceOutdated
  /// This is a linked device at Maximum, where only the main device invites into a group: asking it
  /// would tie the account's devices to the contact.
  case inviteOnMainDevice
  /// This is a linked device and its clock and the main device's are too far apart to tell a new
  /// request from an old one.
  case deviceClocksDiffer
  /// This is a linked device and the main device did it, so there is no result to hand back.
  case doneOnMainDevice
  /// This is a linked device of the account that administers the group: only the main device hands
  /// it on, so only it leaves.
  case adminOnMainDevice
  /// The member named to take over cannot: they left, never said that they know us as the admin, or
  /// we are not it.
  case successorUnavailable
  /// Navia could not pack the invite; `errorType` is the Navia error's type, never its text.
  case invitePackFailed(errorType: String)
  /// Navia could not pack the accept; `errorType` is the Navia error's type, never its text.
  case acceptPackFailed(errorType: String)
  /// A result in a state the call never returns, such as loading.
  case unexpectedResult

  /// The case's name as Android's class is named (`NotGroupMember`), what a log line writes.
  public var name: String {
    switch self {
    case .notGroupMember: "NotGroupMember"
    case .senderNotGroupMember: "SenderNotGroupMember"
    case .notActiveGroup: "NotActiveGroup"
    case .memberNotRemovable: "MemberNotRemovable"
    case .noDirectChat: "NoDirectChat"
    case .rejoinRefused: "RejoinRefused"
    case .groupFull: "GroupFull"
    case .inviteNotFound: "InviteNotFound"
    case .inviteNotPending: "InviteNotPending"
    case .inviteCancelledByLeave: "InviteCancelledByLeave"
    case .accepterDidInUse: "AccepterDidInUse"
    case .inviterDidInUse: "InviterDidInUse"
    case .inviteKeysRefused: "InviteKeysRefused"
    case .socketNotConnected: "SocketNotConnected"
    case .socketRefused: "SocketRefused"
    case .alreadyMember: "AlreadyMember"
    case .resendTooSoon: "ResendTooSoon"
    case .mainDeviceAway: "MainDeviceAway"
    case .mainDeviceOutdated: "MainDeviceOutdated"
    case .inviteOnMainDevice: "InviteOnMainDevice"
    case .deviceClocksDiffer: "DeviceClocksDiffer"
    case .doneOnMainDevice: "DoneOnMainDevice"
    case .adminOnMainDevice: "AdminOnMainDevice"
    case .successorUnavailable: "SuccessorUnavailable"
    case .invitePackFailed: "InvitePackFailed"
    case .acceptPackFailed: "AcceptPackFailed"
    case .unexpectedResult: "UnexpectedResult"
    }
  }

  /// The failure's text: Android's message, fixed.
  public var message: String {
    switch self {
    case .notGroupMember: "Not a member of this group"
    case .senderNotGroupMember: "Sender is not a member of this group"
    case .notActiveGroup: "Not an active group of ours"
    case .memberNotRemovable: "Not a member we can remove"
    case .noDirectChat: "No existing chat with this contact"
    case .rejoinRefused: "Only the group's creator can invite back a member they removed"
    case .groupFull: "The group is full"
    case .inviteNotFound: "Invite not found"
    case .inviteNotPending: "Invite is no longer pending"
    case .inviteCancelledByLeave: "Invite was cancelled when we left the group"
    case .accepterDidInUse: "Accepter group DID is already in use"
    case .inviterDidInUse: "Inviter group DID is already in use"
    case .inviteKeysRefused: "The invite's keys were refused"
    case .socketNotConnected: "WebSocket not connected"
    case .socketRefused: "WebSocket refused the group invite"
    case .alreadyMember: "The contact is already a member of this group"
    case .resendTooSoon: "The invite was sent again too soon"
    case .mainDeviceAway: "The main device did not answer"
    case .mainDeviceOutdated: "The main device does not know this request"
    case .inviteOnMainDevice: "Only the main device invites at this level"
    case .deviceClocksDiffer: "The clocks of the two devices differ"
    case .doneOnMainDevice: "Done on the main device"
    case .adminOnMainDevice: "Only the main device leaves a group it administers"
    case .successorUnavailable: "The member cannot take the group over"
    case .invitePackFailed(let errorType): "Failed to send invite: \(errorType)"
    case .acceptPackFailed(let errorType): "Failed to send accept: \(errorType)"
    case .unexpectedResult: "Unexpected result"
    }
  }

  public var description: String { message }

  /// This failure as the domain error a repository's result carries: a general error with this
  /// failure's text and the failure as its cause.
  public var appError: AppError {
    .generalError(message: message, cause: self)
  }
}

extension AppResult {
  /// Whether this failed with `GroupFailure.socketNotConnected`: the action needs the mediator
  /// and the socket is not authenticated.
  public var isSocketNotConnected: Bool {
    groupFailure == .socketNotConnected
  }

  /// The repository's own refusal, nil for a success and for any other failure.
  public var groupFailure: GroupFailure? {
    guard case .error(let error) = self else { return nil }
    return error.cause as? GroupFailure
  }

  /// Throws this failure unless it is the repository's own refusal (a `GroupFailure`): a refusal is
  /// the same on every run, while any other failure (a database error) may clear, so the inbound
  /// journal must keep the frame.
  public func retryUnlessRefused() throws {
    guard case .error(let error) = self, !(error.cause is GroupFailure) else { return }
    throw error
  }

  /// Whether this failed with `GroupFailure.resendTooSoon` (the invite went out again less than a
  /// minute ago) or `GroupFailure.alreadyMember`: nothing went out, and nothing failed.
  public var isNothingToSend: Bool {
    groupFailure == .resendTooSoon || groupFailure == .alreadyMember
  }
}
