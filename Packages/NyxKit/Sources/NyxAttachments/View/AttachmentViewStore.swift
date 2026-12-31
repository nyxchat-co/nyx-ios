import Foundation
import NyxDomain
import NyxPersistence

/// What viewing reads (`docs/protocols/attachments.md`, "On the device"): an item's row and its
/// thumbnail, and the files its row names under `Application Support/attachments`.
///
/// The store and the file store come through closures, so building this builds neither: the image
/// loader holds it from the first image the app loads, which can be before any PIN. Every read
/// checks the session first (`sessionUsable`, `docs/protocols/push.md`, "What a woken app does")
/// and throws `AttachmentViewError` with `AttachmentViewError.Reason.sessionClosed` once it is not
/// usable, so a request or a player that runs past the app lock opens nothing.
///
/// A voice note still in the composer has no row: `readDraft` answers for its playback id, so it
/// plays from the file it was encrypted into and nothing is written anywhere else.
public final class AttachmentViewStore: Sendable {
  private let readItem: @Sendable (String) async throws -> AttachmentRecord?
  private let readDraft: @Sendable (String) -> AttachmentRecord?
  private let readThumbnail: @Sendable (String) async throws -> Data?
  private let readLinkPreviewThumb: @Sendable (String) async throws -> Data?
  private let readAvatar: @Sendable (String?) async throws -> Data?
  private let readContactPicture: @Sendable (String) async throws -> Data?
  private let fileStore: @Sendable () throws -> AttachmentFileStore
  private let session: any SessionUsableCheck

  /// The app's store, reading rows through `attachmentStore` and `messageStore` and files through
  /// `fileStore`, all built on their first read, and the drafts of the composer through `drafts`,
  /// which is asked for an id only when it is a draft's, so the image loader's early reads never
  /// build it.
  public convenience init(
    attachmentStore: @escaping @Sendable () throws -> AttachmentStore,
    messageStore: @escaping @Sendable () throws -> MessageStore,
    conversationStore: @escaping @Sendable () throws -> ConversationStore,
    accountStore: @escaping @Sendable () throws -> AccountStore,
    fileStore: @escaping @Sendable () throws -> AttachmentFileStore,
    drafts: @escaping @Sendable () -> VoiceDrafts,
    session: any SessionUsableCheck
  ) {
    self.init(
      readItem: { try await attachmentStore().getAttachment($0) },
      readThumbnail: { try await attachmentStore().getPreview($0)?.thumb },
      readLinkPreviewThumb: { try await messageStore().thumbOf(messageId: $0) },
      readAvatar: { conversationId in
        if let conversationId {
          return try await conversationStore().avatarJpeg(conversationId: conversationId)
        }
        return try await accountStore().avatarJpeg()
      },
      readContactPicture: {
        try await conversationStore().contactPictureJpeg(conversationId: $0)
      },
      fileStore: fileStore,
      session: session,
      readDraft: { playbackId in
        playbackId.hasPrefix(VoiceDraft.playbackPrefix) ? drafts().playbackItem(playbackId) : nil
      })
  }

  init(
    readItem: @escaping @Sendable (String) async throws -> AttachmentRecord?,
    readThumbnail: @escaping @Sendable (String) async throws -> Data?,
    readLinkPreviewThumb: @escaping @Sendable (String) async throws -> Data?,
    readAvatar: @escaping @Sendable (String?) async throws -> Data? = { _ in nil },
    readContactPicture: @escaping @Sendable (String) async throws -> Data? = { _ in nil },
    fileStore: @escaping @Sendable () throws -> AttachmentFileStore,
    session: any SessionUsableCheck,
    readDraft: @escaping @Sendable (String) -> AttachmentRecord? = { _ in nil }
  ) {
    self.readItem = readItem
    self.readDraft = readDraft
    self.readThumbnail = readThumbnail
    self.readLinkPreviewThumb = readLinkPreviewThumb
    self.readAvatar = readAvatar
    self.readContactPicture = readContactPicture
    self.fileStore = fileStore
    self.session = session
  }

  /// The item's row, key columns included, or nil when there is none. A voice note still in the
  /// composer has no row: its draft answers.
  func item(_ attachmentId: String) async throws -> AttachmentRecord? {
    try requireSession()
    if let draft = readDraft(attachmentId) { return draft }
    return try await readItem(attachmentId)
  }

  /// The item's stored thumbnail, or nil when it has none.
  func thumbnail(_ attachmentId: String) async throws -> Data? {
    try requireSession()
    return try await readThumbnail(attachmentId)
  }

  /// The stored link preview thumbnail of the message `messageId`, or nil when it has none.
  func linkPreviewThumb(_ messageId: String) async throws -> Data? {
    try requireSession()
    return try await readLinkPreviewThumb(messageId)
  }

  /// The stored picture of the conversation `conversationId`, or ours when that is nil; nil when
  /// there is none.
  func avatar(_ conversationId: String?) async throws -> Data? {
    try requireSession()
    return try await readAvatar(conversationId)
  }

  /// The picture the user put on the contact of the conversation `conversationId`, or nil when
  /// there is none.
  func contactPicture(_ conversationId: String) async throws -> Data? {
    try requireSession()
    return try await readContactPicture(conversationId)
  }

  /// The finished file `localFile` names.
  func fileFor(_ localFile: String) throws -> URL {
    try fileStore().fileFor(localFile)
  }

  /// The `.part` of `localFile`, while its download runs.
  func partialFileFor(_ localFile: String) throws -> URL {
    try fileStore().partialFileFor(localFile)
  }

  /// Throws `AttachmentViewError` with `AttachmentViewError.Reason.sessionClosed` when the session
  /// is not usable, for a read that goes on with a key after its row was read.
  func requireSession() throws {
    if !session.checkSessionUsable() { throw AttachmentViewError(.sessionClosed) }
  }

  var isSessionUsable: Bool { session.checkSessionUsable() }
}

/// How much of its object an item's file holds for viewing.
enum Readability: Sendable, Hashable {
  /// The whole object: a verified download, or the copy this device encrypted and sent.
  case whole

  /// A download in progress: its `.part` grows, and becomes the finished file when it is verified.
  case growing

  /// Nothing to read: not downloaded, expired, corrupt, refused, or still being prepared.
  case none
}

extension AttachmentRecord {
  /// What this item's file holds for viewing; nothing without a key.
  var readability: Readability {
    if blobKey == nil { return .none }
    if transferState == TransferState.downloading.rawValue { return .growing }
    if Self.wholeStates.contains(transferState) { return localFile != nil ? .whole : .none }
    return .none
  }

  /// The states whose file is the whole object: a received item once verified, and a sent item
  /// from its encryption on, a failed send included, since the file is written in full before the
  /// key is stored.
  private static let wholeStates: Set<String> = [
    TransferState.available.rawValue,
    TransferState.encrypted.rawValue,
    TransferState.uploading.rawValue,
    TransferState.uploaded.rawValue,
    TransferState.failed.rawValue,
  ]
}
