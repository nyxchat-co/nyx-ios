import NyxFoundation

/// The outbox for 1:1 invite accepts.
/// Finishes every accept whose INVITE-ACCEPT may have gone out without the mediator confirming it
/// (`InviteRepository.resumeUnconfirmedAccepts`).
///
/// An unconfirmed accept is usually one the scanner already applied: the mediator relayed the
/// INVITE-ACCEPT and only its confirmation was lost, with the socket or behind a decode backlog.
/// The scanner then shows the chat as live, and only this device knows the accept is unfinished.
/// The accept prompt is not enough to finish it: the user can dismiss it after the error, and it is
/// gone with the process. `resumeUntilCancelled()` runs for each authenticated connection, so the
/// accept completes whichever way the prompt went. Repeating an accept is safe: the scanner applies
/// one once.
///
/// Never throws, except to propagate cancellation; a failed accept stays recorded for the next
/// attempt until it runs out of time (`AppConstants.Invite.unconfirmedAcceptTTL`). A pass never
/// opens the secure store the app lock closes: one that finds it closed stops and leaves the
/// accepts it had not finished as they were for the next connection.
public struct ResumeUnconfirmedInviteAcceptsUseCase: Sendable {
  private let inviteRepository: any InviteRepository
  private let owePeerProfile: OwePeerProfileUseCase?
  private let sleep: @Sendable (Duration) async throws -> Void
  private let log: NyxLog

  public init(
    inviteRepository: any InviteRepository, owePeerProfile: OwePeerProfileUseCase? = nil
  ) {
    self.init(
      inviteRepository: inviteRepository,
      owePeerProfile: owePeerProfile,
      sleep: { try await Task.sleep(for: $0) },
      log: NyxLog(.contacts))
  }

  init(
    inviteRepository: any InviteRepository,
    owePeerProfile: OwePeerProfileUseCase? = nil,
    sleep: @escaping @Sendable (Duration) async throws -> Void,
    log: NyxLog
  ) {
    self.inviteRepository = inviteRepository
    self.owePeerProfile = owePeerProfile
    self.sleep = sleep
    self.log = log
  }

  /// One pass over every recorded accept, or over those sent from `mailboxDid`, whose link has just
  /// come up.
  ///
  /// - Throws: `CancellationError` only.
  public func callAsFunction(from mailboxDid: String? = nil) async throws {
    let owePeerProfile = owePeerProfile
    do {
      _ = try await inviteRepository.resumeUnconfirmedAccepts(
        from: mailboxDid,
        onCommitted: { conversationId in
          if let owePeerProfile { Task { await owePeerProfile(conversationId, handshake: true) } }
        })
    } catch let cancellation as CancellationError {
      throw cancellation
    } catch {
      // The type only: an error's description can carry identifiers.
      log.warning("Could not resume unconfirmed invite accepts: \(errorTypeName(error))")
    }
  }

  /// A pass now, then another `AppConstants.Invite.unconfirmedAcceptRetryDelay` after each accept
  /// that ends unfinished with its INVITE-ACCEPT possibly out (`InviteRepository.unconfirmedAccepts`),
  /// until the caller cancels it. Meant to run for the life of one authenticated connection: a
  /// socket that stays up can go hours without a reconnect, and an accept whose confirmation was
  /// lost on it, or that was confirmed but not committed (from the prompt or from a pass here),
  /// would otherwise wait all that time while its scanner is live.
  ///
  /// The cues are taken from before the first pass, so an accept that pass leaves unfinished is
  /// retried too. Retries stop once a pass leaves nothing unfinished. Cues that arrive during a
  /// pass are merged, so they cost one more pass, not one each.
  ///
  /// - Throws: `CancellationError` once the caller cancels it; it returns only if the repository
  ///   ends the cues.
  public func resumeUntilCancelled() async throws {
    let cues = inviteRepository.unconfirmedAccepts
    let sleep = sleep
    try await withThrowingTaskGroup(of: Void.self) { group in
      group.addTask {
        for await _ in cues {
          try await sleep(AppConstants.Invite.unconfirmedAcceptRetryDelay)
          try await self()
        }
      }
      try await self()
      try await group.waitForAll()
    }
    // The cues end without an error when the task is cancelled.
    try Task.checkCancellation()
  }
}
