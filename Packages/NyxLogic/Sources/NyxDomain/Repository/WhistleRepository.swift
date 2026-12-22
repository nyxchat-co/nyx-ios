import NyxFoundation
public import NyxProtocol

/// Source side of the whistle handshake (`docs/protocols/whistles.md`, "Handshake messages").
///
/// Opening a whistle mints a fresh pairwise DID, advertises it at the mediator, records the nonce
/// as pending, creates a `whistle`/`pending` conversation holding the first message, queued
/// `sending`, and sends `whistle-open`, which carries no text. The accept and close messages are
/// handled by the incoming whistle handler, which rebinds the organisation participant to the
/// per-thread DID the accept names, sends the queued messages to it, and moves the conversation to
/// `active` or `closed`.
public protocol WhistleRepository: Sendable {
  /// Opens a whistle to the organisation with directory id `orgId`.
  ///
  /// - Parameters:
  ///   - expectedDid: the opener DID of the entry the user read and decided to trust; the fresh
  ///     `GET /orgs/{id}` fetched right before opening must carry the same DID
  ///     (`docs/protocols/whistles.md`, "Signed directory"), otherwise the open is aborted.
  ///   - firstMessage: the source's first message. The open carries no text, so it is stored
  ///     `sending` with the conversation and goes to the thread DID after the accept.
  /// - Returns: the id of the new `whistle` conversation.
  func openWhistle(orgId: String, expectedDid: String, firstMessage: String)
    async -> AppResult<String>

  /// Marks the conversation `closed`, and sends `whistle-close` to its thread DID. A whistle that is
  /// still `pending` closes locally and sends nothing: the only recipient on file is the opener
  /// DID, and the accept that names the thread later gets the close.
  func closeWhistle(conversationId: String, reason: WhistleCloseReason) async -> AppResult<Void>

  /// Asks the organisation of `conversationId` to erase its thread (`navia-whistle/1.0/erase`),
  /// synchronously: success means the mediator took the request, an error means it did not and
  /// nothing was queued for later. The conversation itself is left as it is.
  func eraseAtOrganisation(conversationId: String) async -> AppResult<Void>

  /// Handles an unpacked `navia-whistle/2.0/accept` message JSON (`id`/`type`/`from`/`to`/`body`),
  /// sent by the opener DID and naming the thread DID in `body.thread_did`. The caller passes only
  /// frames whose sender Navia authenticated.
  ///
  /// - Returns: `WhistleInboundResult.applied`, with the whistle's mute flag, when the accept bound
  ///   the thread and activated the whistle; `WhistleInboundResult.unchanged` when it was dropped,
  ///   or was a redelivery for a whistle that is already active.
  func handleWhistleAccept(messageJson: String) async throws -> WhistleInboundResult

  /// Handles an unpacked `navia-whistle/2.0/thread-rebind` message JSON
  /// (`docs/protocols/whistles.md`, "Handshake messages"): the organisation's thread moves from its
  /// DID to the new one `body.thread_did` names, with the bundle `body.rk` for a fresh ratchet
  /// lineage. The caller passes only frames whose sender Navia authenticated; the message counts
  /// only when it came inside the ratchet.
  ///
  /// Applied only when every check holds, and otherwise dropped before anything is written. Then
  /// the ratchet pair moves, the organisation's messages are filed under the new DID, and the
  /// organisation participant points at it, in that order. Nothing is shown to the user.
  ///
  /// - Returns: `WhistleInboundResult.unchanged`, whether it was applied, dropped, or a replay of
  ///   one already applied.
  func handleWhistleRebind(messageJson: String) async throws -> WhistleInboundResult

  /// Handles an unpacked `navia-whistle/2.0/busy` message JSON (`docs/protocols/whistles.md`,
  /// "Handshake messages"): the organisation had no thread DID free for the open. The open is kept
  /// and the whistle stays pending; the open is sent again once `retry_after_s` has passed, at most
  /// `AppConstants.Whistle.busyMaxResends` times, and the accept still follows when a DID is free.
  /// The sender must be the pending record's opener DID, the frame addressed to its whistle DID,
  /// and its `org_id` and `nonce` the record's; a `busy` that names no pending whistle is dropped.
  ///
  /// - Returns: `WhistleInboundResult.unchanged` always: a `busy` is no message to notify.
  func handleWhistleBusy(messageJson: String) async throws -> WhistleInboundResult

  /// The time (epoch ms) the open of the whistle `conversationId` may be sent again after a `busy`
  /// answer, or nil when it is not waiting on one: the current value first, then each change.
  func busyRetryAt(conversationId: String) -> AsyncStream<Int64?>

  /// Handles an unpacked `navia-whistle/1.0/close` message JSON sent by the organisation, from a
  /// thread DID or from the opener DID (which names `org_id` and `thread_did`). The caller passes
  /// only frames whose sender Navia authenticated.
  ///
  /// - Returns: `WhistleInboundResult.applied`, with the whistle's mute flag, when the close ended
  ///   a pending or active whistle; `WhistleInboundResult.unchanged` for an unknown or already
  ///   closed one, and for a frame it could not read.
  func handleWhistleClose(messageJson: String) async throws -> WhistleInboundResult

  /// Every whistle that is not closed, pending ones first: our own DID in it and its thread. A
  /// whistle DID is never advertised to the mediator; its link polls for the deliveries queued for
  /// it, so this list is what the links poll after each return to the foreground. Sweeps expired
  /// pending records on the way.
  func linkedWhistles() async throws -> [LinkedWhistle]

  /// The link of `whistleDid` has authenticated: sends the open that is still owed (the first send
  /// of a whistle that was opened offline, or one the mediator did not answer), and the queue of
  /// an accepted whistle, oldest first. Idempotent: a row another attempt holds, or one already
  /// sent, is skipped.
  func onLinkUp(whistleDid: String) async throws
}
