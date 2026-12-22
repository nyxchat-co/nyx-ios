import NyxFoundation
import NyxProtocol

/// Applies a `chat-delete` frame: the peer of a direct chat asks this device to delete the chat.
///
/// The frame names no conversation. The proven sender resolves to the one conversation it is a
/// party of (`ControlFrameSender.resolve(_:)`), and only a direct chat is deleted: a group member, a
/// whistle thread, an unknown DID and our own DID change nothing. The chat is deleted silently, as a
/// delete on this phone is, with the blobs of our own messages in it and the notification that
/// announced an unread message of it. A frame that is replayed finds no conversation and does
/// nothing. A database failure is rethrown, so the inbound journal runs the frame again.
public final class IncomingChatDeleteHandler: Sendable {
  private let sender: ControlFrameSender
  private let messages: any MessageRepository
  private let deletion: any MessageDeletionRepository
  private let log: NyxLog

  public convenience init(
    sender: ControlFrameSender, messages: any MessageRepository,
    deletion: any MessageDeletionRepository
  ) {
    self.init(sender: sender, messages: messages, deletion: deletion, log: NyxLog(.chat))
  }

  init(
    sender: ControlFrameSender, messages: any MessageRepository,
    deletion: any MessageDeletionRepository, log: NyxLog
  ) {
    self.sender = sender
    self.messages = messages
    self.deletion = deletion
    self.log = log
  }

  /// Handles one message from the WebSocket; any other type, and a message that is not JSON,
  /// return at once and leave to the other handlers what they log.
  ///
  /// - Throws: `CancellationError`, and what the lookups and the delete throw, which the journal
  ///   runs again.
  public func handleMessage(_ message: String) async throws {
    guard let json = try? JSONObject(parsing: message),
      json.optString("type", fallback: "").isSameText(as: DIDCommType.chatDelete.rawValue)
    else { return }

    let from = json.optString("from", fallback: "")
    if from.isBlank { return }
    do {
      guard let conversation = try await sender.resolve(from)?.conversation,
        conversation.type == .direct
      else {
        log.debug("Chat-delete ignored: the sender is not the peer of a direct chat")
        return
      }
      if conversation.blocked {
        try await messages.updateConversationStatus(
          conversationId: conversation.id, status: .closed)
        return
      }
      // Once started, the rows go: the frame is settled when they have. The blobs and the
      // notification follow on a task of their own, so the inbound pipeline does not wait on the
      // mediator's blob deletes, which can take up to their timeout
      let leftovers = try await Task { [messages, deletion] in
        let leftovers = try await deletion.leftoversOf(conversationId: conversation.id)
        try await messages.deleteConversation(conversation.id)
        return leftovers
      }.value
      Task { [deletion] in
        await deletion.clearLeftovers(
          conversationId: conversation.id, leftovers: leftovers, withdrawNotifications: true)
      }
    } catch let cancellation as CancellationError {
      throw cancellation
    } catch {
      // The type only. Rethrown: the journal keeps the frame PENDING and sends no ACK, so it is
      // handled again.
      log.error("Exception while handling a chat-delete: \(errorTypeName(error))")
      throw error
    }
  }
}
