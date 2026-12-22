/// The attachment transfers of this device (`docs/protocols/attachments.md`, "On the device"):
/// preparing and uploading the items of a message being sent, then sending its descriptor; and
/// downloading the items of a message received, automatically as the attachments protocol allows or
/// when the user taps one.
///
/// Every call returns once the work is handed over; the work itself runs in a transfer task or in
/// the automatic downloads of this process, and only while the session is usable.
public protocol AttachmentTransferRepository: Sendable {
  /// Why each message of this process failed for good, by message id, for
  /// the line its bubble shows beside Retry. A reason the attachments protocol gives no line for is
  /// left out; a message's reason goes when it is sent again or cancelled. Kept in memory only, so
  /// a process that restarts knows none.
  ///
  /// Hot: each access returns a new stream that starts with the current map and then yields every
  /// change, until the caller stops iterating.
  var sendFailures: AsyncStream<[String: AttachmentSendFailure]> { get }

  /// Starts sending `messageId`, a message `OutgoingAttachmentRepository.createMessage` stored: its
  /// items are prepared, uploaded, and its descriptor sent once every item is uploaded. Called
  /// while the app is visible, when the user sends.
  func enqueueSend(messageId: String) async throws

  /// Cancels sending `messageId` before its descriptor left the device: deletes the blobs it
  /// uploaded, then its rows and its files.
  ///
  /// - Returns: false when there is nothing to cancel: the message is gone, or already sent.
  func cancel(messageId: String) async throws -> Bool

  /// What an outbox replay of `messageId`, a `failed` message, needs:
  /// nothing beyond the send path for a text or for a message whose items are all uploaded within
  /// their window, a transfer task for one with an item still to prepare or upload. A message past
  /// its window is `OutboxReplay.expired`, and its items become
  /// `TransferState.expiredBeforeSending` here.
  func replayOf(messageId: String) async throws -> OutboxReplay

  /// After a PIN, once the session is usable: empties the export directory of the copies another
  /// app was handed, deletes the attachment files no row references (`tmp/` is the start's and the
  /// lock's to empty), marks the `failed` messages whose blobs outlived their replay window as
  /// expired before sending, and schedules the transfers left unfinished: a background task the
  /// system started in a process with no session ended without doing anything. With no
  /// usable session it touches nothing.
  func rescheduleAfterPin() async throws

  /// Stops every transfer at a logout, as the app lock does: the passes in flight (a chunk
  /// in flight is aborted), the tasks and the preparation, and empties `tmp/` and the export
  /// directory. Nothing runs on once the session is gone; what is stored is left as it is.
  func stopAtLogout() async throws

  /// A received descriptor was stored with `messageId`: its items are queued for the automatic
  /// downloads, which start each one that the policy allows once the app is in the
  /// foreground with a usable session and a network. Only enqueues: it reads nothing, writes
  /// nothing and touches no network, so the inbound handler that calls it returns at once.
  func onDescriptorStored(messageId: String)

  /// Downloads the received item `attachmentId`, which the user tapped: it becomes `downloading`
  /// and goes to the download task, which goes on when the user leaves the app, until the lock.
  /// Called while the app is visible.
  ///
  /// - Returns: false, with nothing changed, when the item is not one that can be downloaded: not
  ///   a received item, or already `available`, `expired`, `corrupt` or `refused`.
  func download(attachmentId: String) async throws -> Bool

  /// Stops downloading the received item `attachmentId`, from the control on its progress ring:
  /// the download running on it ends, what landed is kept for a later tap, and the item is
  /// `remote` again. The automatic downloads leave it alone from then on: only a tap
  /// starts it again.
  ///
  /// - Returns: false, with nothing changed, when the item is not downloading.
  func stopDownload(attachmentId: String) async throws -> Bool
}
