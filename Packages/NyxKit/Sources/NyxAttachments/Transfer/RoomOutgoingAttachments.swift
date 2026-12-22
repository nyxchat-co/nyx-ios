import Foundation
import NyxBlobCrypto
import NyxDomain
import NyxFoundation
import NyxL10n
import NyxPersistence
import NyxProtocol

/// `OutgoingAttachments` over the `attachments` rows: the port of nyx-android's
/// `data/attachments/transfer/RoomOutgoingAttachments.kt`, under its name, as `RoomWrites` keeps
/// its.
///
/// The descriptor is built from the uploaded items each time it goes out, never stored: the message
/// row keeps the caption in `content`, and the keys stay in the item rows.
///
/// In a group, a member takes the descriptor only when its stored features list `attachments/1`,
/// receive every item's kind and take every item's padded size; every other member, one
/// whose features have not arrived included, gets the basic message of the attachments protocol
/// under the same id: the caption, then a line in the sender's language for the kind of the first
/// item.
///
/// In a whistle thread no item carries the name the source picked unless it is a file whose name
/// the source kept: a file the row holds no name for goes as `document.<ext>` (`GenericFilenames`),
/// and no other kind carries a `filename` member.
public final class RoomOutgoingAttachments: OutgoingAttachments, Sendable {
  /// Senders omit thumbnails in groups of more than 32 members.
  static let maxMembersWithThumbnails = 32

  private let attachmentStore: AttachmentStore
  private let sources: any AttachmentSources
  private let files: AttachmentFileStore
  private let transfers: @Sendable () throws -> TransferManager
  private let fallbackLine: @Sendable (AttachmentKind) -> String
  private let log: NyxLog

  /// The rows' side of the send path, with the fallback lines in the app's language; the transfer
  /// layer is built on first use.
  public convenience init(
    attachmentStore: AttachmentStore,
    sources: any AttachmentSources,
    files: AttachmentFileStore,
    transfers: @escaping @Sendable () throws -> TransferManager
  ) {
    self.init(
      attachmentStore: attachmentStore, sources: sources,
      files: files, transfers: transfers,
      fallbackLine: { L10n.string(Self.fallbackLineOf($0)) })
  }

  /// The rows' side of the send path with `fallbackLine`, the line of each kind.
  init(
    attachmentStore: AttachmentStore,
    sources: any AttachmentSources,
    files: AttachmentFileStore,
    transfers: @escaping @Sendable () throws -> TransferManager,
    fallbackLine: @escaping @Sendable (AttachmentKind) -> String,
    log: NyxLog = NyxLog(.attachments)
  ) {
    self.attachmentStore = attachmentStore
    self.sources = sources
    self.files = files
    self.transfers = transfers
    self.fallbackLine = fallbackLine
    self.log = log
  }

  public func hasItems(_ messageId: String) async throws -> Bool {
    try await attachmentStore.countForMessage(messageId) > 0
  }

  public func descriptorReplayable(_ messageId: String) async throws -> Bool {
    try await transfers().descriptorReplayable(messageId: messageId)
  }

  public func replayOf(_ messageId: String) async throws -> OutboxReplay {
    try await transfers().replayOf(messageId: messageId)
  }

  public func resumeClaimed(_ messageId: String) async throws -> ResendStep {
    try await transfers().resend(messageId)
  }

  public func resendAsNew(_ messageId: String) async throws -> String? {
    try await transfers().resendAsNew(messageId)
  }

  public func cancel(_ messageId: String) async throws -> Bool {
    try await transfers().cancel(messageId: messageId)
  }

  public func deleteItemsOf(_ messageId: String) async throws -> [String] {
    let localFiles = try await attachmentStore.getAttachmentsForMessage(messageId)
      .flatMap(TransferStore.filesOf)
    _ = try await attachmentStore.deletePreviewsForMessage(messageId)
    _ = try await attachmentStore.deleteForMessage(messageId)
    return localFiles
  }

  public func payloadOf(
    _ messageId: String, caption: String, recipientDids: [String],
    conversationType: ConversationType, timer: ChatTimer? = nil, viewOnce: Bool = false
  ) async throws -> AttachmentPayload? {
    let rows = try await attachmentStore.getAttachmentsForMessage(messageId)
    if rows.isEmpty || rows.contains(where: { !$0.isIn(.uploaded) }) { return nil }
    let isGroup = conversationType == .group
    let genericNames = conversationType == .whistle
    var items: [AttachmentDescriptorItem] = []
    for row in rows {
      guard let item = try await descriptorItemOf(row, genericNames: genericNames) else {
        return nil
      }
      items.append(item)
    }

    // Thumbnails are left out in groups of more than 32 members, us included
    let includeThumbnails = !isGroup || recipientDids.count + 1 <= Self.maxMembersWithThumbnails
    let built: DescriptorBuildResult
    do {
      built = try AttachmentDescriptorCodec.build(
        text: caption.isEmpty ? nil : caption, items: items, captionLimit: .chat,
        includeThumbnails: includeThumbnails, timer: timer, viewOnce: viewOnce)
    } catch {
      // The type only: the error names the rule, never a value, but stays out all the same
      log.error("Descriptor not built: \(errorTypeName(error))")
      return nil
    }
    let descriptor: JSONObject
    switch built {
    case .built(let body):
      descriptor = body
    case .tooLarge:
      log.error("Descriptor over the sender limit")
      return nil
    }

    let recipients = Self.distinct(recipientDids)
    // A built descriptor has 1 to 10 items
    let line = fallbackLine(items[0].kind)
    let fallbackText = caption.isEmpty ? line : "\(caption)\n\n\(line)"
    return AttachmentPayload(
      descriptor: descriptor, fallbackText: fallbackText, descriptorRecipients: recipients)
  }

  public func staleState(_ messageId: String) async throws -> StaleAttachments {
    let rows = try await attachmentStore.getAttachmentsForMessage(messageId)
    for row in rows where row.isIn(.preparing) {
      if await !isSourceKept(row) { return .sourceLost }
    }
    let inTransfer = rows.contains { row in
      TransferStore.inTransferStates.contains { KotlinText.equals($0, row.transferState) }
    }
    return inTransfer ? .inTransfer : .none
  }

  public func failForLostSource(_ messageId: String) async throws -> Bool {
    try await transfers().failForLostSource(messageId)
  }

  public func localFilesOf(_ conversationId: String) async throws -> [String] {
    try await attachmentStore.getLocalFileNamesForConversation(conversationId)
  }

  public func deleteLocalFiles(_ localFiles: [String]) async throws {
    await files.deleteFiles(localFiles)
  }

  public func pickedSourcesOf(_ conversationId: String) async throws -> [String] {
    try await attachmentStore.getPickedSourcesForConversation(conversationId)
  }

  public func releaseSources(_ sourceUris: [String]) {
    sourceUris.forEach(sources.releaseGrant)
  }

  /// Whether `row`'s source can still be read: a picked URI this device holds a grant on, or this
  /// device's own copy, still on disk under its key.
  private func isSourceKept(_ row: AttachmentRecord) async -> Bool {
    guard let source = row.sourceUri else { return false }
    if !AttachmentFileStore.isLocalFileName(source) { return sources.isGranted(source) }
    return row.blobKey != nil ? await files.exists(source) : false
  }

  /// `dids` with each repeat after its first left out, code unit for code unit, as Kotlin's
  /// `toSet()` keeps them.
  private static func distinct(_ dids: [String]) -> [String] {
    var seen = Set<CodeUnitKey>()
    return dids.filter { seen.insert(CodeUnitKey($0)).inserted }
  }

  /// `row` as a descriptor item; with `genericNames`, under the whistle names of
  /// `GenericFilenames`.
  private func descriptorItemOf(_ row: AttachmentRecord, genericNames: Bool) async throws
    -> AttachmentDescriptorItem?
  {
    guard
      let kind = AttachmentKind.allCases.first(where: { KotlinText.equals($0.rawValue, row.kind) }),
      let blobId = row.blobId, let key = row.blobKey, let digest = row.digest
    else { return nil }
    // A plain file has no preview, and nothing is read for it
    let preview = kind == .file ? nil : try await attachmentStore.getPreview(row.id)
    let filename: String?
    if !genericNames {
      filename = row.filename
    } else if kind == .file {
      filename =
        row.filename
        ?? GenericFilenames.document(sniffedType: row.sniffedType, claimedType: row.mediaType)
    } else {
      filename = nil
    }
    return AttachmentDescriptorItem(
      kind: kind, mediaType: row.mediaType, blobId: blobId, key: key, digest: digest,
      size: row.size, paddedSize: row.paddedSize, width: row.width, height: row.height,
      durationMs: row.durationMs, thumbnail: preview?.thumb, waveform: preview?.waveform,
      filename: filename)
  }

  /// The fallback line of `kind`.
  static func fallbackLineOf(_ kind: AttachmentKind) -> L10nKey {
    switch kind {
    case .image: .attachmentFallbackPhoto
    case .video: .attachmentFallbackVideo
    case .voice: .attachmentFallbackVoice
    case .file: .attachmentFallbackFile
    }
  }
}
