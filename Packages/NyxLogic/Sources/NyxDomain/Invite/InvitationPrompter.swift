/// How `IncomingInvitationHandler` reaches the person holding the phone: nyx-android's
/// `InvitationPrompter`. The handler decides what happened to an invitation; the UI layer decides
/// how that looks. A solicited INVITE needs no call here: the handler stores it
/// (`InviteRepository.storePendingInvitation(_:)`), and the accept sheet reads it from the pending
/// invitations after the PIN.
public protocol InvitationPrompter: Sendable {
  /// A connection this device asked for has just gone ACTIVE on the other side.
  func announceConnectionActive()
}
