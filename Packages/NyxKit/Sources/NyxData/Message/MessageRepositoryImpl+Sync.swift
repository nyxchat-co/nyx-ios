import Foundation
import NyxDomain
import NyxFoundation
import NyxProtocol

/// What the repository tells the other devices of the account (`SyncRecording`).
extension MessageRepositoryImpl {
  public func setSyncRecorder(_ recorder: any SyncRecording) {
    syncRecorder.withLock { $0 = recorder }
  }

  /// A text or attachment message of ours the mediator took: the other devices file it as sent.
  /// One message is told once, whatever the number of recipients that took it.
  /// Not told once the message's time has run out: the other devices would show a message that
  /// this phone hides. They count its lifetime from when it left here: the row's `sent_at`, or now
  /// for a send that is settling.
  func recordSent(_ message: Message) async {
    let row = try? await messageStore.getMessageById(message.id)
    let now = clock.currentTimeMillis
    if let expiresAt = row?.expiresAt, expiresAt <= now { return }
    guard let recorder = syncRecorder.withLock({ $0 }),
      let envelope = await syncEnvelope(message),
      let inner = SyncInner.of(envelope: envelope, createdTime: message.timestamp)?.serialized()
    else { return }
    await recorder.sent(
      conversationId: message.conversationId, inner: inner, sentAt: row?.sentAt ?? now)
  }

  /// The envelope the other devices are told of `message`: its text, or the descriptor of its
  /// uploaded items.
  private func syncEnvelope(_ message: Message) async -> String? {
    switch message.type {
    case .text:
      return try? await chatEnvelope(message)
    case .image, .video, .audio, .file:
      guard
        let entity = try? await conversationStore.getConversationById(message.conversationId),
        let type = ConversationType(rawValue: entity.type),
        let payload = try? await attachmentPayloadOf(
          message, recipientDids: [], conversationType: type)
      else { return nil }
      return try? await attachmentEnvelope(message, payload)
    case .location, .system:
      return nil
    }
  }

  func recordConversations(_ conversationIds: [String], unread: Bool? = nil) async {
    guard let recorder = syncRecorder.withLock({ $0 }) else { return }
    for conversationId in conversationIds {
      if let unread {
        await recorder.conversationChanged(conversationId, sharingStopped: false, unread: unread)
      } else {
        await recorder.conversationChanged(conversationId)
      }
    }
  }

  /// Whether this linked device still waits for the history of its main device: the unread counts
  /// it got with the chats count messages it does not hold until then.
  public func setHistoryOwed(_ owed: @escaping @Sendable () async throws -> Bool) {
    historyOwed.withLock { $0 = owed }
  }

  /// What says whether a contact can know this linked device yet (`Introductions`).
  public func setIntroductions(_ introductions: @escaping @Sendable () -> Introductions) {
    self.introductions.withLock { $0 = introductions }
  }

  func recordRead(_ conversationId: String, wireIds: [String]) async {
    await syncRecorder.withLock { $0 }?.read(
      conversationId: conversationId, until: clock.currentTimeMillis, wireIds: wireIds)
  }
}
