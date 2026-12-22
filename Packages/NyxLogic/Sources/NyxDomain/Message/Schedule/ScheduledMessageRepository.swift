/// The messages that wait on this device for their time.
/// A scheduled message is a row in `scheduled` with its time; nothing of it is packed, queued at the
/// mediator or uploaded before `sendScheduled(_:at:)` claims it, and from there it is an ordinary
/// message in the send path.
public protocol ScheduledMessageRepository: Sendable {
  /// Stores `message`, a text of ours whose status is `scheduled` and whose `scheduledAt` is its
  /// time, as the row the chat shows at the bottom. The conversation's own time does not move:
  /// nothing was sent.
  func storeScheduled(_ message: Message) async throws -> Message

  /// Sends `messageId` now, through the path every message takes: the row is claimed
  /// `scheduled → sending` by compare-and-set with `at` as its time, under the lifetime the chat
  /// gives a message sent now, and then a text is packed and sent, while an attachment message goes
  /// to the transfer layer, which uploads what it prepared and sends the descriptor. Of two sends
  /// of one row, the timer and "Send now", one wins and the other returns nil.
  ///
  /// - Returns: the message as claimed, `sending` with `at` for its time, or nil when this call did
  ///   not claim the row: it was sent or deleted meanwhile, or never scheduled.
  func sendScheduled(_ messageId: String, at: Int64) async throws -> Message?

  /// The scheduled messages whose time is at or before `now`, in the order they were scheduled to
  /// go.
  func dueMessages(now: Int64) async throws -> [Message]

  /// The time of the next scheduled send, nil while nothing is scheduled; emits again on every
  /// change.
  func observeNextScheduledAt() -> AsyncThrowingStream<Int64?, any Error>

  /// Moves `messageId` to `at`.
  ///
  /// - Returns: false when the message was sent or deleted meanwhile.
  func reschedule(_ messageId: String, at: Int64) async throws -> Bool

  /// Replaces the text of `messageId` with `text`, keeping the link preview only while its link is
  /// still in it.
  ///
  /// - Returns: false when the message was sent or deleted meanwhile.
  func editText(_ messageId: String, text: String) async throws -> Bool

  /// Deletes `messageId` with its attachment items and files, if any. Nothing of it left this
  /// device, so there is nobody to tell.
  ///
  /// - Returns: false when the message was sent or deleted meanwhile.
  func cancel(_ messageId: String) async throws -> Bool
}
