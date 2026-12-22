/// The pins held on a chat's messages, read from `message_pins`: ours and the other side's.
/// Setting one is `ControlOutboxRepository.setPin(messageId:until:)`, since it is written together
/// with the frames it owes.
public protocol MessagePinRepository: Sendable {
  /// The pins of the messages of `conversationId`, oldest pin first, which ends when the app
  /// locks. A message that is not pinned has none; one whose time has run out is still listed, and
  /// the reader tells it by the clock (`MessagePin.isActive(at:)`). It emits again as one is
  /// added, replaced or removed, and drops the pin of a message that is deleted or expires.
  func observePins(conversationId: String) -> AsyncThrowingStream<[MessagePin], any Error>
}
