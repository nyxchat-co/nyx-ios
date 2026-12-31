import Foundation
import NyxAttachments
import NyxBlobCrypto
import NyxDomain
import NyxFoundation
import NyxPersistence
import NyxProtocol

/// `OutgoingAttachmentRepository` over the database (`docs/protocols/attachments.md`, "On the
/// device" step 1).
///
/// Each item's row starts `PREPARING` with its source URI, the provider's display name (sanitised,
/// the attachments protocol, for a file only, and in a whistle thread only for a file whose name
/// the user kept), its claimed type and its size; the type is the provider's when it is a lowercase
/// `type/subtype` that the attachments protocol lets a file claim, and `application/octet-stream`
/// otherwise. The padded size stays 0 until the item is prepared.
///
/// A voice note's item is stored `ENCRYPTED` from what its `VoiceDraft` holds: it was encrypted
/// when its recording stopped. The draft is taken for the transaction and given
/// back when it fails; once the rows are stored, the item owns the file. The copy of the key taken
/// from the draft is wiped however the transaction ends, as is the draft's own once it is sent; the
/// `Data` the row carried is wiped too, with the limits of `Data.wipe()`.
///
/// A `scheduled` message is stored as it comes, with its time, no lifetime and no move of the
/// conversation's time: its items are prepared like any, and nothing is uploaded before its send.
public final class OutgoingAttachmentRepositoryImpl: OutgoingAttachmentRepository, Sendable {
  /// The type of an item whose provider names none a file may claim.
  static let octetStream = "application/octet-stream"

  /// The type of every voice note.
  static let voiceMediaType = "audio/mp4"

  private let messageStore: MessageStore
  private let conversationStore: ConversationStore
  private let attachmentStore: AttachmentStore
  private let transaction: any DatabaseTransactionRunner
  private let sources: any AttachmentSources
  private let take: @Sendable (VoiceDraft) -> VoiceDraft.Taken?
  private let clock: any NyxClock

  /// `clock` is the "now" a conversation's stored time is held back to.
  public convenience init(
    messageStore: MessageStore,
    conversationStore: ConversationStore,
    attachmentStore: AttachmentStore,
    transaction: any DatabaseTransactionRunner,
    sources: any AttachmentSources,
    clock: any NyxClock = SystemClock()
  ) {
    self.init(
      messageStore: messageStore, conversationStore: conversationStore,
      attachmentStore: attachmentStore, transaction: transaction, sources: sources,
      take: { $0.take() }, clock: clock)
  }

  /// The repository with `take`, how a voice draft is taken for a send: `VoiceDraft.take()`, which
  /// a test wraps to hold on to what was taken.
  init(
    messageStore: MessageStore,
    conversationStore: ConversationStore,
    attachmentStore: AttachmentStore,
    transaction: any DatabaseTransactionRunner,
    sources: any AttachmentSources,
    take: @escaping @Sendable (VoiceDraft) -> VoiceDraft.Taken?,
    clock: any NyxClock = SystemClock()
  ) {
    self.messageStore = messageStore
    self.conversationStore = conversationStore
    self.attachmentStore = attachmentStore
    self.transaction = transaction
    self.sources = sources
    self.take = take
    self.clock = clock
  }

  public func createMessage(
    _ message: Message, items: [OutgoingAttachment], names: OutgoingNames
  ) async throws -> Message {
    let sending = try await stored(message)
    // The providers are asked off the caller's actor, before the transaction
    var rows: [AttachmentRecord] = []
    for (index, item) in items.enumerated() {
      rows.append(await rowOf(message: sending, index: index, item: item, names: names))
    }
    try await transaction {
      try await messageStore.insertMessage(MessageMapper.toEntity(sending))
      // A scheduled message has not been sent: the chat's own time moves when it is
      if sending.status == .sending {
        try await conversationStore.updateTimestamp(
          conversationId: sending.conversationId, timestamp: sending.timestamp,
          now: clock.currentTimeMillis)
      }
      try await attachmentStore.insertAttachments(rows)
    }
    return sending
  }

  public func createMessages(
    _ messages: [Message], items: [OutgoingAttachment], names: OutgoingNames
  ) async throws -> [Message] {
    var sending: [Message] = []
    for message in messages { sending.append(try await stored(message)) }
    // Each source is described once, for the first chat's rows; the others' are copies of them
    var first: [AttachmentRecord] = []
    for (index, item) in items.enumerated() {
      guard let message = sending.first else { return [] }
      first.append(await rowOf(message: message, index: index, item: item, names: names))
    }
    let chats = sending.enumerated().map { position, message in
      (
        message,
        position == 0
          ? first
          : first.map { row in
            var copy = row
            copy.id = UUID().uuidString.lowercased()
            copy.messageId = message.id
            copy.conversationId = message.conversationId
            copy.messageTimestamp = message.timestamp
            return copy
          }
      )
    }
    try await transaction {
      for (message, rows) in chats {
        try await messageStore.insertMessage(MessageMapper.toEntity(message))
        if message.status == .sending {
          try await conversationStore.updateTimestamp(
            conversationId: message.conversationId, timestamp: message.timestamp,
            now: clock.currentTimeMillis)
        }
        try await attachmentStore.insertAttachments(rows)
      }
    }
    return sending
  }

  public func paddedSizeOf(_ item: OutgoingAttachment) async throws -> Int64? {
    // A photo's size is its re-encoded output's
    if item.kind != .file { return nil }
    guard let size = sources.describe(item.sourceUri).size else { return nil }
    return try BlobBuckets.pad(size)
  }

  public func createVoiceMessage(_ message: Message, draft: any VoiceNoteDraft) async throws
    -> Message
  {
    guard let voice = draft as? VoiceDraft else {
      throw AppError.validationError(message: "Not a voice note of this device")
    }
    let sending = try await stored(message)
    // The file check is a stat, off the caller's actor
    guard let taken = take(voice) else {
      throw AppError.validationError(message: "Voice note is gone")
    }
    var blobKey = taken.key.withUnsafeBytes { Data($0) }
    var row = AttachmentRecord(
      id: UUID().uuidString.lowercased(),
      messageId: sending.id,
      conversationId: sending.conversationId,
      messageTimestamp: sending.timestamp,
      itemIndex: 0,
      kind: AttachmentKind.voice.rawValue,
      mediaType: Self.voiceMediaType,
      size: taken.size,
      paddedSize: taken.paddedSize,
      durationMs: taken.durationMs,
      blobKey: blobKey,
      digest: taken.digest,
      localFile: taken.localFile,
      transferState: TransferState.encrypted.rawValue)
    let preview = AttachmentPreviewRecord(attachmentId: row.id, waveform: Data(taken.waveform))
    do {
      defer {
        // The row lets go of its copy first, so the bytes are no longer shared when zeroed
        row.blobKey = nil
        blobKey.wipe()
        taken.key.wipe()
      }
      do {
        try await transaction {
          try await messageStore.insertMessage(MessageMapper.toEntity(sending))
          if sending.status == .sending {
            try await conversationStore.updateTimestamp(
              conversationId: sending.conversationId, timestamp: sending.timestamp,
              now: clock.currentTimeMillis)
          }
          try await attachmentStore.insertAttachments([row])
          try await attachmentStore.insertPreview(preview)
        }
      } catch {
        try voice.notSent()
        throw error
      }
    }
    try voice.sent()
    return sending
  }

  /// `message` as it is stored: `sending` under the lifetime the chat gives a message sent now,
  /// whose clock starts when the mediator takes it, or as it came when it is `scheduled`, with no
  /// lifetime, which its send gives it from the chat's setting of that day.
  private func stored(_ message: Message) async throws -> Message {
    var stored = message
    if message.status == .scheduled {
      stored.ttlSecs = nil
      return stored
    }
    stored.status = .sending
    if stored.ttlSecs == nil {
      stored.ttlSecs = MessageControlOps.lifetimeOf(
        try await conversationStore.getConversationById(message.conversationId))
    }
    return stored
  }

  /// The `PREPARING` row of `item`, the `index`th of `message`, from what its provider says, its
  /// grant kept first. A picture's or video's width and height are read from its source's header
  /// meanwhile, orientation applied, so its bubble keeps its shape when preparation ends.
  private func rowOf(message: Message, index: Int, item: OutgoingAttachment, names: OutgoingNames)
    async -> AttachmentRecord
  {
    _ = sources.keepGrant(item.sourceUri)
    let description = sources.describe(item.sourceUri)
    let keepsName = item.kind == .file && (names == .picked || item.keepOriginalName)
    // The size it will be shown at, so the bubble has its shape before the item is prepared; the
    // preparer overwrites it
    let shown = await sources.shownSize(item.sourceUri, kind: item.kind)
    return AttachmentRecord(
      id: UUID().uuidString.lowercased(),
      messageId: message.id,
      conversationId: message.conversationId,
      messageTimestamp: message.timestamp,
      itemIndex: index,
      kind: item.kind.rawValue,
      mediaType: description.mediaType.flatMap(Self.fileMediaType) ?? Self.octetStream,
      filename: keepsName ? description.displayName.map(FilenameSanitizer.sanitize) : nil,
      size: description.size ?? 0,
      paddedSize: 0,
      width: shown?.width,
      height: shown?.height,
      sourceUri: item.sourceUri,
      transferState: TransferState.preparing.rawValue)
  }

  /// `type` as a file may claim it: without parameters, lowercase, of a form
  /// the codec takes. The parameters start at the first `;`, as Kotlin's `substringBefore(';')`
  /// finds it, by code point rather than by character.
  static func fileMediaType(_ type: String) -> String? {
    let scalars = type.unicodeScalars
    let bare = scalars.firstIndex(of: ";").map { String(scalars[..<$0]) } ?? type
    let claimed = AndroidText.lowercase(KotlinText.trim(bare))
    return AttachmentDescriptorCodec.isFileMediaType(claimed) ? claimed : nil
  }
}
