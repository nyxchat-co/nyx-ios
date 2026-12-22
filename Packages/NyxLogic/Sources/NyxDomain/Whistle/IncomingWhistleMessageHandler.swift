import NyxFoundation
import NyxProtocol

/// Routes the organisation-side whistle messages to `WhistleRepository`
/// (`docs/protocols/whistles.md`, "Handshake messages"): the accept, the `busy` answer, the close
/// and the `thread-rebind`.
///
/// Mirrors `IncomingChatMessageHandler`: the WebSocket layer hands every unpacked message to every
/// registered handler, so anything that is not a whistle accept, busy, close or rebind is ignored
/// silently; that is the normal case, not an error.
///
/// Deliberately thin. The sender is proven before a frame gets here: Navia's unpack returns a
/// message only when an authcrypt layer proves its `from`, so no check of it is made. An accept's
/// `from` must be the opener DID the whistle was opened to, and a close's `from` (a thread DID, or
/// the opener DID) decides which thread ends. All validation of the nonce, the organisation and the recipient lives in the
/// repository next to the pending record it has to be checked against; splitting it would leave
/// two places that each believe the other did the checking.
///
/// The accept (`navia-whistle/2.0/accept`) comes from the opener DID and names the thread DID in
/// `body.thread_did`. After it, this asks `IncomingDeliveredReceiptHandler` to replay the
/// `delivered` receipts held for that thread DID, the one the repository binds the organisation
/// participant to (`docs/protocols/whistles.md`, "Messages, receipts and the ratchet"). An
/// operator's browser sends the first message's receipt from the thread DID once it has stored it,
/// and a receipt can still arrive before the accept is applied, while the thread DID resolves to
/// nothing. The replay resolves the DID afresh under the receipt rules, so it moves something only
/// when `thread_did` resolves to a conversation at that point, under the same checks as a live
/// receipt.
///
/// The `thread-rebind` (`navia-whistle/2.0/thread-rebind`) moves a thread to a new thread DID inside
/// the ratchet; it changes nothing the source sees, so it notifies nobody, and it is the only one
/// of the three that never travels bare. Like the accept, it is followed by a replay of the
/// `delivered` receipts held for the DID it names, which the repository has bound by then or left
/// alone.
///
/// An accept that bound the thread and a close that ended it go to `IncomingNotifier` as a whistle
/// message (`docs/protocols/push.md`, "What a woken app does"): each changes what the source sees
/// in the thread, and may carry the organisation's text. A redelivered or refused one changes
/// nothing and notifies nobody. Neither does one for a muted whistle, the same as a muted
/// conversation's messages in `IncomingChatMessageHandler` and as its advertise without the
/// `message` wake; the mute holds back only the notification, so a muted accept still replays the
/// held receipts.
public final class IncomingWhistleMessageHandler: Sendable {
  private let whistleRepository: any WhistleRepository
  private let deliveredReceiptHandler: IncomingDeliveredReceiptHandler
  private let incomingNotifier: any IncomingNotifier
  private let log: NyxLog

  public convenience init(
    whistleRepository: any WhistleRepository,
    deliveredReceiptHandler: IncomingDeliveredReceiptHandler,
    incomingNotifier: any IncomingNotifier
  ) {
    self.init(
      whistleRepository: whistleRepository,
      deliveredReceiptHandler: deliveredReceiptHandler,
      incomingNotifier: incomingNotifier,
      log: NyxLog(.whistles))
  }

  init(
    whistleRepository: any WhistleRepository,
    deliveredReceiptHandler: IncomingDeliveredReceiptHandler,
    incomingNotifier: any IncomingNotifier,
    log: NyxLog
  ) {
    self.whistleRepository = whistleRepository
    self.deliveredReceiptHandler = deliveredReceiptHandler
    self.incomingNotifier = incomingNotifier
    self.log = log
  }

  /// Handles one message from the WebSocket, as the handler document `message` carries it.
  ///
  /// A failure is logged and rethrown, so the inbound journal keeps the frame for a retry rather
  /// than ACKing an accept or a close that was never applied. A frame that cannot be read returns
  /// without a throw: it can never succeed, and its ACK settles it.
  ///
  /// - Throws: `CancellationError`, which the WebSocket pipeline ends its stage on, and whatever
  ///   failed the work, which keeps the frame in the journal.
  public func handleMessage(_ message: String) async throws {
    do {
      let json = try JSONObject(parsing: message)
      let type = json.optString("type", fallback: "")
      let isAccept = type.isSameText(as: DIDCommType.whistleAccept.rawValue)
      let isRebind = type.isSameText(as: DIDCommType.whistleThreadRebind.rawValue)
      let isBusy = type.isSameText(as: DIDCommType.whistleBusy.rawValue)
      // Not a whistle message.
      guard
        isAccept || isRebind || isBusy
          || type.isSameText(as: DIDCommType.whistleClose.rawValue)
      else { return }

      if isAccept {
        notifyIfUnmuted(try await whistleRepository.handleWhistleAccept(messageJson: message))
        // After the repository, so the thread DID is bound when the replay resolves it.
        try await replayHeldReceipts(json)
      } else if isBusy {
        _ = try await whistleRepository.handleWhistleBusy(messageJson: message)
      } else if isRebind {
        // No notification: the thread looks the same to the source. Receipts the new DID sent
        // before the participant pointed at it are held under it, so they are replayed.
        _ = try await whistleRepository.handleWhistleRebind(messageJson: message)
        try await replayHeldReceipts(json)
      } else {
        notifyIfUnmuted(try await whistleRepository.handleWhistleClose(messageJson: message))
      }
    } catch let cancellation as CancellationError {
      throw cancellation
    } catch is JSONError {
      // The same bytes read the same way on every run, so a retry cannot help: settled, and the
      // journal ACKs it. Fixed text only.
      log.debug("Unreadable whistle message ignored")
    } catch {
      // No identifiers: the message type is the most this may say about something that failed to
      // parse. Rethrown: the journal keeps the frame PENDING and sends no ACK, so it is handled
      // again.
      log.error("Exception while handling an incoming whistle message: \(errorTypeName(error))")
      throw error
    }
  }

  /// Replays the receipts held for the thread DID the message's body names.
  private func replayHeldReceipts(_ json: JSONObject) async throws {
    let threadDid = json.optJSONObject("body")?.optString("thread_did", fallback: "") ?? ""
    if !threadDid.isBlank { _ = try await deliveredReceiptHandler.replayDeferred(threadDid) }
  }

  private func notifyIfUnmuted(_ result: WhistleInboundResult) {
    if case .applied(let isMuted, let isHidden) = result, !isMuted {
      incomingNotifier.notifyIncoming(.of(type: .whistle, isHidden: isHidden))
    }
  }
}
