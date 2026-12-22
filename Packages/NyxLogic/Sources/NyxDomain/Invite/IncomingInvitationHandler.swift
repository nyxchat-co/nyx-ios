import NyxFoundation

/// Handles the invitation messages that arrive on the mediator WebSocket, INVITE and INVITE-ACCEPT.
///
/// A solicited INVITE is stored (`InviteRepository.storePendingInvitation(_:)`) and nothing more:
/// once the row is written the handler is done and the frame can be ACKed. The accept sheet reads
/// the stored invitations after the PIN until the user accepts or ignores, so an invitation
/// survives the process dying or the app being locked while it waits. Storing is idempotent, and a
/// frame the journal runs again does not notify twice.
///
/// An INVITE-ACCEPT is idempotent too: the conversation goes ACTIVE once, and a replay finds it
/// ACTIVE and only repairs its contact (`ProcessInviteAcceptUseCase`). An accept that proved the
/// new chat to be a contact's queues a `contact-merge`, which the control outbox sends from a task of
/// its own, never from this dispatch stage.
///
/// A failure the use cases do not turn into a result (a database or Navia error) propagates, so
/// the inbound journal keeps the frame and runs it again.
///
/// The user is reached only through `InvitationPrompter` and `IncomingNotifier`; the UI layer
/// decides how that looks. An applied INVITE-ACCEPT and a solicited INVITE go to
/// `IncomingNotifier` as a connection (`docs/protocols/push.md`, "What a woken app does", decision
/// C), which shows "New connection" while the app is not in the foreground.
public final class IncomingInvitationHandler: Sendable {
  private let processInviteAccept:
    @Sendable (String) async throws -> ProcessInviteAcceptUseCase.Result
  private let processIncomingInvitation:
    @Sendable (String) async throws -> ProcessIncomingInvitationUseCase.Result
  private let inviteRepository: any InviteRepository
  private let invitationPrompter: any InvitationPrompter
  private let incomingNotifier: any IncomingNotifier
  private let flushControlOutbox: @Sendable () async -> Void
  private let log: NyxLog

  public convenience init(
    processIncomingInvitationUseCase: ProcessIncomingInvitationUseCase,
    processInviteAcceptUseCase: ProcessInviteAcceptUseCase,
    inviteRepository: any InviteRepository,
    invitationPrompter: any InvitationPrompter,
    incomingNotifier: any IncomingNotifier,
    flushControlOutbox: FlushControlOutboxUseCase
  ) {
    self.init(
      processIncomingInvitation: { try await processIncomingInvitationUseCase($0) },
      processInviteAccept: { try await processInviteAcceptUseCase($0) },
      inviteRepository: inviteRepository,
      invitationPrompter: invitationPrompter,
      incomingNotifier: incomingNotifier,
      flushControlOutbox: { _ = try? await flushControlOutbox() },
      log: NyxLog(.contacts))
  }

  init(
    processIncomingInvitation:
      @escaping @Sendable (String) async throws ->
      ProcessIncomingInvitationUseCase.Result,
    processInviteAccept:
      @escaping @Sendable (String) async throws ->
      ProcessInviteAcceptUseCase.Result,
    inviteRepository: any InviteRepository,
    invitationPrompter: any InvitationPrompter,
    incomingNotifier: any IncomingNotifier,
    flushControlOutbox: @escaping @Sendable () async -> Void,
    log: NyxLog
  ) {
    self.processIncomingInvitation = processIncomingInvitation
    self.processInviteAccept = processInviteAccept
    self.inviteRepository = inviteRepository
    self.invitationPrompter = invitationPrompter
    self.incomingNotifier = incomingNotifier
    self.flushControlOutbox = flushControlOutbox
    self.log = log
  }

  /// Handles one message from the WebSocket and checks whether it is an invitation or an
  /// acceptance.
  ///
  /// An INVITE-ACCEPT is applied inline, before this returns. The inbound pipeline dispatches the
  /// next frame only once every handler has returned, and the inviter's first chat messages
  /// follow its accept: applied here, the accept has activated its row and removed the peer's
  /// leftover PENDING rows before those messages are routed by their `from`. It also keeps two
  /// accepts for the same peer from running at once. The accept is local database work only.
  ///
  /// An INVITE is matched against its pending connection inline too, a parse and one Navia read,
  /// so the read runs while the session close still waits for the handlers
  /// (`WebSocketManager`, "Navia lifecycle"). Run later, it could meet Navia shut by the close,
  /// and the INVITE would be dropped as unsolicited. The row it writes is the only thing the
  /// prompt needs.
  ///
  /// - Throws: `CancellationError`, which the WebSocket pipeline ends its stage on, and whatever
  ///   failed the work, which keeps the frame in the journal.
  public func handleMessage(_ didCommMessage: String) async throws {
    log.info("Invitation handler called")
    log.debug("Length: \(didCommMessage.kotlinLength)")

    // First, try to process it as an INVITE-ACCEPT (the scanner's side).
    switch try await processInviteAccept(didCommMessage) {
    case .success:
      // Names and conversation ids are relationship metadata; the outcome is enough.
      log.info("[SENDER] INVITE-ACCEPT handled - conversation is now ACTIVE")

      // The scanner never sees a prompt for the invitation it sent, so this is the only moment it
      // learns the pairing went through. The chats list picks the conversation up by itself once
      // it is ACTIVE, so a confirmation is enough: no navigation, because the user may be in the
      // middle of something else.
      invitationPrompter.announceConnectionActive()
      incomingNotifier.notifyIncoming(.connection)
      Task { [flushControlOutbox] in await flushControlOutbox() }
      return
    case .error(let message):
      log.error("[SENDER] INVITE-ACCEPT error: \(message)")
      return
    case .notInviteAccept:
      // Not an INVITE-ACCEPT: try it as an INVITE.
      break
    }

    // Not an INVITE-ACCEPT, so try it as an INVITE (the inviter's side).
    switch try await processIncomingInvitation(didCommMessage) {
    case .success(let invitation):
      log.info("[RECEIVER] INVITE parsed")
      // Stored before anything else: the row is the prompt. A redelivery finds it there.
      if try await inviteRepository.storePendingInvitation(invitation) {
        log.info("[RECEIVER] Invitation stored for the accept sheet")
        incomingNotifier.notifyIncoming(.connection)
      } else {
        log.debug("[RECEIVER] Invitation already waiting for an answer")
      }
    case .rejected(let reason):
      // A well-formed INVITE we never solicited. Dropped without a prompt and without a reply:
      // answering would confirm the DID is live.
      log.warning("[RECEIVER] Unsolicited INVITE ignored (\(reason.rawValue))")
    case .error(let message):
      // Not an invitation message, or a parse error: ignored quietly, since most WebSocket
      // messages are neither invitations nor acceptances.
      log.verbose(message)
    }
  }
}
