import NyxFoundation

/// Whether the main mediator socket has anything to do: it does while the mode is off (the invite
/// key listing and every new pairwise DID need it), while the account has no mailbox at all (the
/// normal mode, which needs it for everything), and once it has some, only while a
/// receive DID is bound to it, a pending invite's or a conversation's that is not a mailbox. An
/// account whose every receive DID is a mailbox speaks on those mailboxes' own links only.
///
/// The socket is also wanted while the push registration still owes the mediator its withdrawal,
/// as at the maximum level: that frame goes out on this socket only, so it stays open until the
/// mediator has ACKed it.
///
/// A DID that has only waited, for the other side or for our answer, for 26 hours counts only during
/// the daily main connection: it is no reason to keep the socket beside the mailboxes. An accept that
/// is recorded and not confirmed is no such DID, though its chat is PENDING too.
///
/// A registry or a source that cannot be read answers yes: the dial then happens as it did before
/// the mode, and no mailbox DID is on that socket either way.
public struct MainSocketWantedUseCase: Sendable {
  private let inviteRepository: any InviteRepository
  private let mediatorRoutingRepository: any MediatorRoutingRepository
  private let mailboxRegistry: any MailboxRegistry
  private let anonymity: any MaximumAnonymityRepository
  private let pushWithdrawalOwed: @Sendable () -> Bool
  private let isDraining: @Sendable () -> Bool

  public init(
    inviteRepository: any InviteRepository,
    mediatorRoutingRepository: any MediatorRoutingRepository,
    mailboxRegistry: any MailboxRegistry,
    anonymity: any MaximumAnonymityRepository,
    pushWithdrawalOwed: @escaping @Sendable () -> Bool,
    isDraining: @escaping @Sendable () -> Bool = { false }
  ) {
    self.inviteRepository = inviteRepository
    self.mediatorRoutingRepository = mediatorRoutingRepository
    self.mailboxRegistry = mailboxRegistry
    self.anonymity = anonymity
    self.pushWithdrawalOwed = pushWithdrawalOwed
    self.isDraining = isDraining
  }

  public func callAsFunction() async -> Bool {
    if !anonymity.isOn || pushWithdrawalOwed() { return true }
    do {
      let mailboxes = Set(try await mailboxRegistry.mailboxDids().map(CodeUnitKey.init))
      if mailboxes.isEmpty { return true }
      // The old DID of a chat that is moving still receives on this socket until it is closed
      let rotating = try await mailboxRegistry.rotatingOldDids()
      if !rotating.isEmpty { return true }
      let invites = try await inviteRepository.pendingInviteDids()
      let receiving = try await invites + mediatorRoutingRepository.conversationReceiveDids()
      let bound = receiving.filter { !$0.isBlank && !mailboxes.contains(CodeUnitKey($0)) }
      if bound.isEmpty || isDraining() { return !bound.isEmpty }
      let waiting = Set(
        try await mediatorRoutingRepository.waitingReceiveDids(
          olderThan: AppConstants.Invite.inviteKeyTTL
        ).map(CodeUnitKey.init)
      ).subtracting(invites.map(CodeUnitKey.init))
        .union(try await inviteRepository.waitingInviteDids().map(CodeUnitKey.init))
      return bound.contains { !waiting.contains(CodeUnitKey($0)) }
    } catch {
      return true
    }
  }
}
