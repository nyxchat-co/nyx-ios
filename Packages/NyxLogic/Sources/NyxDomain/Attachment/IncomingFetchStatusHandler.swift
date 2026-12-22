import NyxFoundation
import NyxProtocol

/// Applies a whistle gateway's `navia-media/1.0/fetch-status` (`docs/protocols/attachments.md`,
/// "`delivered` and `fetch-status`") to the items of a message this device sent in that thread.
///
/// It sets `peer_fetch_state` per item, which is what the source sees ("Received by the
/// organisation", "The organisation doesn't accept this file", "Expired", "Couldn't be opened by
/// the organisation").
///
/// It is applied under the rules of a receipt (`IncomingDeliveredReceiptHandler`): only a frame
/// Navia unpacked with its sender proven, whose `from` resolves through the
/// pairwise lookup to a whistle thread whose organisation participant it is, the thread DID the
/// accept bound; and only to a message of that thread that this device sent there, under its
/// whistle DID. A pending whistle's opener DID resolves to nothing, and a direct or group
/// conversation is not a whistle thread: anything else is dropped, and the dispatch stage ACKs it
/// like every frame. Unknown ids and indices are ignored, and each item takes its first report
/// only (`FetchStatusBody`), so a repeat changes nothing. A `fetch-status` gets no receipt and no
/// notification, and this handler stores nothing else.
///
/// Apps never send one. An item that moves to `fetched` is marked for the deletion of its
/// blob in the same write (`IncomingAttachmentRepository.applyFetchStatus`); the transfer layer
/// sends the `blob-delete`.
public final class IncomingFetchStatusHandler: Sendable {
  private let messageRepository: any MessageRepository
  private let incomingAttachments: any IncomingAttachmentRepository
  private let log: NyxLog

  public convenience init(
    messageRepository: any MessageRepository,
    incomingAttachments: any IncomingAttachmentRepository
  ) {
    self.init(
      messageRepository: messageRepository,
      incomingAttachments: incomingAttachments,
      log: NyxLog(.attachments))
  }

  init(
    messageRepository: any MessageRepository,
    incomingAttachments: any IncomingAttachmentRepository,
    log: NyxLog
  ) {
    self.messageRepository = messageRepository
    self.incomingAttachments = incomingAttachments
    self.log = log
  }

  /// Handles one message from the WebSocket, as the handler document `message` carries it.
  ///
  /// Logs and returns on any failure but cancellation.
  ///
  /// - Throws: `CancellationError` only, the same as every other handler on the WebSocket: a
  ///   swallowed cancellation outlives the disconnect that caused it.
  public func handleMessage(_ message: String) async throws {
    do {
      let json = try JSONObject(parsing: message)
      guard json.optString("type", fallback: "").isSameText(as: DIDCommType.fetchStatus.rawValue)
      else { return }

      let from = json.optString("from", fallback: "")
      if from.isBlank {
        log.debug("Fetch status with no sender DID ignored")
        return
      }

      // Whistle threads only, which the pairwise lookup finds once the accept has bound the thread
      // DID.
      guard let thread = try await messageRepository.findConversationByParticipantDid(from),
        thread.type == .whistle
      else {
        log.debug("Fetch status outside a whistle thread dropped")
        return
      }
      guard let ourDid = thread.participants.first(where: \.isCurrentUser)?.userId,
        !ourDid.isSameText(as: from)
      else {
        log.debug("Fetch status with no usable sender relationship dropped")
        return
      }

      guard let body = FetchStatusBody.decode(json.opt("body")) else {
        log.debug("Fetch status with no usable message or items dropped")
        return
      }

      // A message this device sent in this thread, named by its wire id under our DID there; any
      // other id is ignored, an inbound message that carries the same id included.
      guard
        let sent = try await messageRepository.findMessage(
          senderDid: ourDid, wireId: body.messageId),
        sent.conversationId.isSameText(as: thread.id)
      else {
        log.debug("Fetch status for no message of ours in the thread ignored")
        return
      }

      let statuses = body.statuses.mapValues(PeerFetchState.init)
      if statuses.isEmpty { return }
      let moved = try await incomingAttachments.applyFetchStatus(
        messageId: sent.id, items: statuses)
      // A count only: message ids and DIDs are the metadata this app protects.
      log.debug("Fetch status moved \(moved) of \(statuses.count) item(s)")
    } catch let cancellation as CancellationError {
      throw cancellation
    } catch is JSONError {
      // The same bytes read the same way on every run, so a retry cannot help: settled, and the
      // journal ACKs it. Fixed text only.
      log.debug("Unreadable fetch status ignored")
    } catch {
      // The type only: the message of a failure can carry identifiers. Rethrown: the journal keeps
      // the frame PENDING and sends no ACK, so it is handled again.
      log.error("Exception while handling a fetch status: \(errorTypeName(error))")
      throw error
    }
  }
}

extension PeerFetchState {
  /// The state a gateway's report `status` sets.
  fileprivate init(_ status: FetchStatus) {
    switch status {
    case .fetched: self = .fetched
    case .expired: self = .expired
    case .corrupt: self = .corrupt
    case .refused: self = .refused
    }
  }
}
