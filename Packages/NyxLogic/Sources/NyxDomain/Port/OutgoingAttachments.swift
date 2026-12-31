public import NyxProtocol

/// What goes on the wire for an attachment message whose items are all uploaded
/// (`docs/protocols/attachments.md`, "On the device" step 4).
///
/// The description says nothing of the descriptor, which carries the keys.
public struct AttachmentPayload: Sendable, CustomStringConvertible, CustomDebugStringConvertible,
  CustomReflectable
{
  /// The descriptor body, built from the uploaded items.
  public let descriptor: JSONObject

  /// The basic message a group member gets who cannot take the descriptor: the caption,
  /// then the fallback line.
  public let fallbackText: String

  /// The recipients that take the descriptor; every other one gets `fallbackText`. Matched code
  /// unit for code unit, as Kotlin's `Set<String>` matches them.
  public let descriptorRecipients: [String]

  public init(descriptor: JSONObject, fallbackText: String, descriptorRecipients: [String]) {
    self.descriptor = descriptor
    self.fallbackText = fallbackText
    self.descriptorRecipients = descriptorRecipients
  }

  /// Whether `recipientDid` takes the descriptor: it is one of `descriptorRecipients`, code unit
  /// for code unit.
  public func takesDescriptor(_ recipientDid: String) -> Bool {
    descriptorRecipients.contains { $0.utf8.elementsEqual(recipientDid.utf8) }
  }

  /// How many recipients take the descriptor, never the descriptor or the text.
  public var description: String {
    "AttachmentPayload(descriptorRecipients=\(descriptorRecipients.count))"
  }

  public var debugDescription: String { description }

  public var customMirror: Mirror {
    Mirror(self, children: ["descriptorRecipients": descriptorRecipients.count])
  }
}

/// What `MessageRepository.failStaleSendingMessages(olderThan:)` does with a stale `sending` row
///. The raw value is the Kotlin name.
public enum StaleAttachments: String, Sendable, Hashable, CaseIterable {
  /// A text, or an attachment message with nothing left in transfer: settled as a stale text is.
  case none = "NONE"

  /// An item is still `PREPARING`, `ENCRYPTED` or `UPLOADING`: the transfer layer owns the row.
  case inTransfer = "IN_TRANSFER"

  /// An item is `PREPARING` and its source is gone (its grant, or this device's own copy): the
  /// message and its items fail.
  case sourceLost = "SOURCE_LOST"
}

/// What a resend of an attachment message does next.
/// The raw value is the Kotlin name.
public enum ResendStep: String, Sendable, Hashable, CaseIterable {
  /// Every item is uploaded and fresh: the descriptor goes now, with the outbox.
  case dispatch = "DISPATCH"

  /// An item still has to be prepared or uploaded: a transfer job takes it.
  case transfer = "TRANSFER"

  /// An uploaded blob is past `uploaded_at + R − 1 day`: the message is `failed` again, its items
  /// expired before sending.
  case expired = "EXPIRED"
}

/// The attachment side of the chat send path in the message repository: what it needs to know
/// about a message's items to resend it, to sweep it, to send its descriptor and to delete it with
/// its files. The port of nyx-android's `data/attachments/transfer/OutgoingAttachments.kt`, which
/// the outgoing attachment repository implements.
public protocol OutgoingAttachments: Sendable {
  /// Whether `messageId` has attachment items, so its send path is the transfer layer's.
  func hasItems(_ messageId: String) async throws -> Bool

  /// Whether the descriptor of `messageId`, an attachment message already sent, can go again as it
  /// is: every item uploaded and inside its replay window. It changes nothing, which
  /// `replayOf(_:)` does for a blob past the window: this is asked of messages that stay as they
  /// are.
  func descriptorReplayable(_ messageId: String) async throws -> Bool

  /// What a replay of `messageId`, a `failed` message, needs: one past its replay window
  /// is `OutboxReplay.expired`, and its items are marked expired before sending.
  func replayOf(_ messageId: String) async throws -> OutboxReplay

  /// For a message a resend just claimed from `failed`: takes its items back to their first
  /// incomplete step.
  func resumeClaimed(_ messageId: String) async throws -> ResendStep

  /// For `messageId`, a `failed` message past its replay window: puts a new message in its place,
  /// with new items to encrypt again under fresh keys and upload, and hands it to the transfer
  /// layer. The old one goes, so a second call finds nothing.
  ///
  /// - Returns: the new message's id, or nil when none was created; the old message is then as it
  ///   was, `failed`, or gone.
  func resendAsNew(_ messageId: String) async throws -> String?

  /// Cancels `messageId` before its descriptor left: its uploaded blobs are
  /// deleted on the mediator, then its rows and files.
  ///
  /// - Returns: false when there is nothing to cancel: the message is gone, or no longer `sending`
  ///   or `failed`.
  func cancel(_ messageId: String) async throws -> Bool

  /// Deletes `messageId`'s items and their previews, inside the caller's transaction, and keeps
  /// the message.
  ///
  /// - Returns: the file names they referenced, for `deleteLocalFiles(_:)` after the commit.
  func deleteItemsOf(_ messageId: String) async throws -> [String]

  /// The payload of `messageId` for `recipientDids`, or nil when an item is not uploaded or the
  /// descriptor cannot be built. In a `ConversationType.group` each member that qualifies (the
  /// attachments protocol, "What a sender may attach") takes the descriptor and the others get the
  /// fallback; in a direct conversation or a whistle thread the one recipient takes it. In a
  /// whistle thread a file whose picked name was not kept goes as `document.<ext>`.
  ///
  /// `timer` is the chat's setting, which the descriptor carries as a message does; `viewOnce`
  /// marks a one-image or one-video message as view-once, and its descriptor has no thumbnail.
  func payloadOf(
    _ messageId: String, caption: String, recipientDids: [String],
    conversationType: ConversationType, timer: ChatTimer?, viewOnce: Bool
  ) async throws -> AttachmentPayload?

  /// What the stale sweep does with `messageId`.
  func staleState(_ messageId: String) async throws -> StaleAttachments

  /// Fails `messageId` and its items in transfer, for `StaleAttachments.sourceLost`; whether the
  /// message moved.
  func failForLostSource(_ messageId: String) async throws -> Bool

  /// The file names the items of `conversationId` reference; read inside the delete's
  /// transaction.
  func localFilesOf(_ conversationId: String) async throws -> [String]

  /// Deletes `localFiles` once the rows that named them are committed gone.
  func deleteLocalFiles(_ localFiles: [String]) async throws

  /// The picked sources the items of `conversationId` are still to be encrypted from; read inside
  /// the delete's transaction.
  func pickedSourcesOf(_ conversationId: String) async throws -> [String]

  /// Lets go of `sourceUris` once the rows that named them are committed gone, as encryption
  /// would have: a camera recording's raw file is deleted, a camera frame dropped from
  /// memory, a kept grant given back.
  func releaseSources(_ sourceUris: [String])
}

/// Step 4 of the send pipeline (`docs/protocols/attachments.md`, "On the device"): the descriptor
/// of a message whose items are all uploaded goes through the chat send path. The message
/// repository implements it.
public protocol AttachmentDispatch: Sendable {
  /// Sends the descriptor of `messageId`, a `sending` message whose items are all `UPLOADED`, the
  /// way a text of its conversation goes: the conversation's send queue, the wait for an
  /// authenticated socket, the hint, the group fan-out with the attachments protocol fallback for
  /// members that cannot take it, and the compare-and-set settle. It never dials, and no packed
  /// copy goes into the Navia store. A message another send of this process holds already, such as
  /// a resend's, is left to it, so the descriptor goes once.
  ///
  /// - Returns: the message as the database then holds it: `sent`, `delivered` or `failed`; a
  ///   message that is no longer `sending`, or that another send holds, as it is; nil when it is
  ///   gone.
  func dispatchUploaded(_ messageId: String) async throws -> Message?

  /// Whether `messageId` is still `sending` for a reason no transfer can end: a session not there
  /// yet, an invitee who has not joined, a missing payment token or a build held for an update.
  /// Whatever ends the wait sends it, so no link is dialled for it meanwhile.
  func waitsForPeer(_ messageId: String) async throws -> Bool
}
