/// Where the handlers of stored messages put the `delivered` receipts they owe
/// (`docs/protocols/whistles.md`, "Messages, receipts and the ratchet"): nyx-android's
/// `domain/message/DeliveredReceiptQueue`. A receipt is not sent at once: the queue sends every id
/// owed to one sender of one conversation as a single frame, behind the next frame the user writes
/// to that sender, or, for a whistle thread, after a short random hold, so a message is not
/// answered by a frame that leaves within a round trip of the delivery that brought it
/// (`DeliveredReceiptBatcher`).
public protocol DeliveredReceiptQueue: Sendable {
  /// Owes `id` to `senderDid` in `conversationId`. Returns at once; the frame goes out when the
  /// hold of that (conversation, sender) pair ends, or at the next `flushNow()`; a pair that is not
  /// a whistle's goes out behind a frame to the sender instead. An id already owed is not owed
  /// twice.
  func enqueue(conversationId: String, senderDid: String, id: String)

  /// Sends every receipt owed now that may go on its own, without waiting for its hold, and returns
  /// once the attempts are made, or after 3 s at most. Best-effort like the receipt itself: a receipt that cannot be sent
  /// is dropped.
  ///
  /// - Throws: `CancellationError` only.
  func flushNow() async throws(CancellationError)
}
