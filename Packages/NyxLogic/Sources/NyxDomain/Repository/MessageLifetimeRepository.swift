/// What one `MessageLifetimeRepository.expireDue()` pass did.
public struct ExpiryResult: Sendable, Hashable {
  /// Messages removed.
  public var expired: Int
  /// Messages past their time that an item still in transfer holds back until the transfer ends.
  public var heldBack: Int

  public init(expired: Int, heldBack: Int) {
    self.expired = expired
    self.heldBack = heldBack
  }
}

/// Whether `MessageLifetimeRepository.openViewOnce(messageId:)` let the caller show the message.
public enum ViewOnceOpen: Sendable, Hashable {
  /// This call is the open: the caller shows the item once and then consumes it.
  case opened

  /// The message was opened before, is our own, is not view-once or is gone: nothing is shown.
  case refused
}

/// What ends a message's life on this device: its disappearing-messages clock and a view-once look
/// (`docs/protocols/whistles.md`, "Messages, receipts and the ratchet",
/// `docs/protocols/attachments.md`): nyx-android's `MessageLifetimeRepository`. Nothing here sends
/// a frame: a message that expires or is consumed is simply gone on this device, and the other side
/// runs the same clock itself.
///
/// A whistle thread keeps its device-local setting and is not touched by any of this.
public protocol MessageLifetimeRepository: Sendable {
  /// Starts the clock of the messages another device of ours sent that are stored with a lifetime
  /// and no time, from when they were sent. Called once, ahead of the first sweep.
  func startMissingClocks() async throws

  /// The earliest time a message is due to go, or nil when no clock runs. Emits again whenever it
  /// moves.
  func observeNextExpiry() -> AsyncThrowingStream<Int64?, any Error>

  /// How many view-once messages hold an item with no use left: opened and not yet closed out, or
  /// our own and delivered to the mediator with no copy owed. Emits again as it moves, so a send
  /// that settles or an open that was never closed shows up without a poll.
  func observeViewOnceBacklog() -> AsyncThrowingStream<Int, any Error>

  /// Deletes the items of the view-once messages `observeViewOnceBacklog()` counts: what a close
  /// that never ran, a kill, or a lock left undone, and our own copy once nothing is owed.
  func consumeViewOnceBacklog() async throws -> Int

  /// Removes every message whose time has run out, with its items, files, reactions and parked
  /// ops: a received one leaves a tombstone so a resend after a ratchet reset cannot bring it
  /// back, a quote of it loses its snippet, and the unread count is clamped. A message with an
  /// item still in transfer waits for the transfer. Also removes the tombstones and parked ops past
  /// their own retention.
  func expireDue() async throws -> ExpiryResult

  /// The compare-and-set that lets a received view-once message be shown: `.opened` for exactly
  /// one caller, once. Called before the item is decrypted, so a second open, from a second screen
  /// or after a kill, finds it taken.
  func openViewOnce(messageId: String) async throws -> ViewOnceOpen

  /// Deletes the item of a view-once message, its file and its cached picture; the row stays as
  /// the "Opened" line. Safe to call again.
  func consumeViewOnce(messageId: String) async throws
}
