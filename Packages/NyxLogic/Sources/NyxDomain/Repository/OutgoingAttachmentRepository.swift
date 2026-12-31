/// Writes an attachment message the user is sending (`docs/protocols/attachments.md`, "On the
/// device" step 1).
public protocol OutgoingAttachmentRepository: Sendable {
  /// Stores `message` as `sending`, its caption in `content`, and one `preparing` item per entry of
  /// `items`, in their order, each with its source URI, in one transaction, so the bubble appears
  /// at once and a process death leaves either all of it or nothing. The conversation's timestamp
  /// moves to the message's, as for a text.
  ///
  /// Before the transaction it keeps a lasting read grant on each source where the source offers
  /// one, and reads each source's display name, type and size; what a source does not say is found
  /// when the item is prepared. A file's display name is stored as `names` says: always for
  /// `OutgoingNames.picked`, only for an item that keeps it for `OutgoingNames.generic`.
  ///
  /// - Returns: the message as stored.
  func createMessage(_ message: Message, items: [OutgoingAttachment], names: OutgoingNames)
    async throws -> Message

  /// Stores each of `messages` as `createMessage` does, each with rows of its own for `items`, all
  /// in one transaction: the same share in several chats. Each source is read and described once.
  ///
  /// - Returns: the messages as stored.
  func createMessages(_ messages: [Message], items: [OutgoingAttachment], names: OutgoingNames)
    async throws -> [Message]

  /// The `padded_size` `item`'s blob will have, from the size its provider names, or nil when that
  /// is not known before it is prepared: a provider that names no size, or a photo, whose size is
  /// its re-encoded output's.
  func paddedSizeOf(_ item: OutgoingAttachment) async throws -> Int64?

  /// Stores `message` as `sending`, its caption in `content`, with one voice item for `draft`, in
  /// one transaction. The draft is encrypted already, so the item is `encrypted`
  /// from the start, with the draft's file, size, padded size, digest, key and duration, and its
  /// waveform in the item's preview. From then on the item owns the file, and the draft keeps no
  /// key. The conversation's timestamp moves to the message's, as for a text.
  ///
  /// - Returns: the message as stored.
  /// - Throws: `AppError.validationError` when `draft` is not one this device recorded, or is
  ///   gone: sent, discarded by the composer or the app lock, or its file deleted. Nothing is
  ///   stored then.
  func createVoiceMessage(_ message: Message, draft: any VoiceNoteDraft) async throws -> Message
}
