import NyxDomain
import NyxFoundation
import NyxNavia
import NyxNetwork
import NyxPersistence
import NyxProtocol
import NyxSecurity

/// How the repository asks the organisation to erase a thread the source deletes.
extension WhistleRepositoryImpl {
  /// Asks the organisation to erase the thread of `conversationId` (`navia-whistle/1.0/erase`), and
  /// succeeds only when the mediator took the request. The caller deletes nothing before that.
  ///
  /// The frame goes from the whistle's DID to the organisation's opener DID, bare like the `open`
  /// (no session covers the opener DID): the gateway holds the opener key, so it proves the sender
  /// and acts by itself, where a frame for a thread DID waits for an operator's browser. The opener
  /// DID is the pending record's for a PENDING whistle, and the directory's for the thread's
  /// organisation otherwise. Where there is none, or the link does not come up, or the mediator
  /// does not answer, the result is an error and nothing was queued: a pending erase would be a
  /// record on this phone that names the organisation, so the source is asked again instead.
  ///
  /// A success means the mediator took the request, not that the organisation erased anything.
  public func eraseAtOrganisation(conversationId: String) async -> AppResult<Void> {
    do {
      let entity = try await conversationStore.getConversationById(conversationId)
      guard let conversation = entity.map({ ConversationMapper.toDomainModel($0) }),
        conversation.type == .whistle
      else { return .error(.validationError(message: "Conversation is not a whistle")) }
      guard let whistleDid = conversation.participants.first(where: \.isCurrentUser)?.userId,
        conversation.status != .closed
      else {
        return .error(
          .validationError(message: "Whistle cannot be erased at the organisation"))
      }

      let openerDid: String?
      if conversation.status == .pending {
        openerDid = try await pendingByConversationId(conversationId)?.openerDid
      } else if let orgId = conversation.orgId {
        openerDid = await cachedDirectoryDidOf(orgId)
      } else {
        openerDid = nil
      }
      guard let openerDid else {
        log.warning("Whistle erase not sent: no opener DID known")
        return .error(.networkError(message: "Could not reach the organisation"))
      }
      return try await sendErase(whistleDid: whistleDid, openerDid: openerDid)
    } catch is CancellationError {
      return .error(
        .messageError(
          message: "Could not reach the organisation", cause: CancellationError()))
    } catch {
      log.error(
        "Could not ask the organisation to erase a whistle: \(errorTypeName(error))")
      return .error(.networkError(message: "Could not reach the organisation"))
    }
  }

  private func sendErase(whistleDid: String, openerDid: String) async throws -> AppResult<Void> {
    let up = await whistleWire.awaitUp(whistleDid, timeout: AppConstants.Whistle.closeWaitForLink)
    try Task.checkCancellation()
    if !up {
      log.warning("Whistle erase not sent: the link did not authenticate in time")
      return .error(.networkError(message: "Could not reach the organisation"))
    }
    let envelope = WhistleEraseCodec.envelope(
      id: WireLimits.newID(), whistleDid: whistleDid, openerDid: openerDid)
    do {
      switch try await whistleWire.send(
        whistleDid: whistleDid, to: openerDid, envelope: envelope, openNavia: true)
      {
      case .acked:
        return .success(())
      case .nacked, .unpaidAgain, .notConnected, .timedOut, .failed:
        log.warning("The whistle erase was not confirmed")
        return .error(.networkError(message: "Could not reach the organisation"))
      }
    } catch is CancellationError {
      throw CancellationError()
    } catch {
      log.error("Could not send the whistle erase: \(errorTypeName(error))")
      return .error(.networkError(message: "Could not reach the organisation"))
    }
  }
}
