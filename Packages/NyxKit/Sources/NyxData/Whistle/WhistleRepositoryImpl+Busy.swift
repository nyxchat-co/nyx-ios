import NyxDomain
import NyxFoundation
import NyxProtocol

/// The organisation's `busy` answer to an open.
extension WhistleRepositoryImpl {
  /// Handles `navia-whistle/2.0/busy` (`docs/protocols/whistles.md`, "Handshake messages"): the
  /// open arrived, so it is confirmed whatever its ACK did, and what is left is the wait named by
  /// `retry_after_s`, held to a range. The link wakes when it ends and sends the open again
  /// (`onLinkUp(whistleDid:)`). The sender has to be the record's opener DID, the frame addressed
  /// to its whistle DID, and its `org_id` and `nonce` the record's; anything else is dropped
  /// without logging an identifier.
  public func handleWhistleBusy(messageJson: String) async throws -> WhistleInboundResult {
    let message: JSONObject
    do {
      message = try JSONObject(parsing: messageJson)
    } catch {
      return dropBusy("unreadable JSON")
    }
    guard let senderDid = message.optNonEmptyString(Self.fieldFrom) else {
      return dropBusy("no sender")
    }
    guard let recipient = message.optJSONArray(Self.fieldTo)?.optNonEmptyString(0) else {
      return dropBusy("no recipient")
    }
    guard let body = message.optJSONObject(Self.fieldBody) else { return dropBusy("no body") }
    guard let nonce = body.optNonEmptyString(Self.fieldNonce) else { return dropBusy("no nonce") }
    guard let orgId = body.optNonEmptyString(Self.fieldOrgID) else {
      return dropBusy("no organisation")
    }

    guard let pending = try await readPendingWhistle(nonce, failOnUnreadable: true) else {
      return dropBusy("unknown nonce")
    }
    if !KotlinText.equals(pending.orgId, orgId) { return dropBusy("organisation mismatch") }
    if !KotlinText.equals(pending.whistleDid, recipient) { return dropBusy("recipient mismatch") }
    if !KotlinText.equals(pending.openerDid, senderDid) { return dropBusy("sender mismatch") }
    if !(try await isPendingWhistleConversation(pending)) { return .unchanged }

    let retryAfter = body.optLong(Self.fieldRetryAfter, fallback: 0)
    let wait =
      retryAfter > 0
      ? min(
        max(Duration.seconds(retryAfter), AppConstants.Whistle.busyMinRetry),
        AppConstants.Whistle.busyMaxRetry)
      : AppConstants.Whistle.busyDefaultRetry
    let until = clock.currentTimeMillis + wait.wholeMilliseconds
    guard
      try await changePendingWhistle(
        nonce,
        {
          $0.openConfirmed = true
          $0.busyUntilAt = until
        })
        != nil
    else { throw BusyNotRecordedError() }
    busyChanges.value += 1
    whistleWire.wakeAfter(pending.whistleDid, delay: wait)
    log.info("A whistle open was answered busy")
    return .unchanged
  }

  public func busyRetryAt(conversationId: String) -> AsyncStream<Int64?> {
    AsyncStream { continuation in
      let follow = Task {
        for await _ in busyChanges.observe() {
          let pending = try? await pendingByConversationId(conversationId)
          // No time once the resends are used up: nothing will try again
          let waiting = pending.flatMap {
            $0.busyUntilAt > 0 && $0.busyResends < AppConstants.Whistle.busyMaxResends
              ? $0.busyUntilAt : nil
          }
          continuation.yield(waiting)
        }
        continuation.finish()
      }
      continuation.onTermination = { _ in follow.cancel() }
    }
  }

  private func dropBusy(_ why: StaticString) -> WhistleInboundResult {
    log.warning("Whistle busy answer dropped: \(why)")
    return .unchanged
  }
}

/// The `busy` answer could not be written to the pending record: rethrown so the inbound journal
/// keeps the frame and delivers it again.
private struct BusyNotRecordedError: Error {}
