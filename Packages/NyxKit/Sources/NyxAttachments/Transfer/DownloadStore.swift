import Foundation
import NyxDomain
import NyxPersistence

/// The rows the receiver's downloads read and write (`docs/protocols/attachments.md`, "On the
/// device"), in SQLCipher.
///
/// A received item moves `REMOTE → DOWNLOADING → AVAILABLE`, or ends `EXPIRED`, `CORRUPT` or
/// `REFUSED`; those states belong to received items only, so the queries here go by state.
///
/// Built only after the session check: the transfer layer reaches it through a closure, as
/// Android's `dagger.Lazy`, so a job in a process with no session opens no database.
///
/// `update(_:from:)` writes the whole row but keeps the columns other code moves by
/// compare-and-set (`peer_fetch_state`, `peer_delete_state`) as the row holds them in its
/// transaction, where Android writes them back as the writer last read them (`docs/parity.md`).
public final class DownloadStore: Sendable {
  /// Who sent a received message, and the kind of conversation it is in: what the policy and the
  /// transport go by.
  public struct Origin: Sendable, Hashable, CustomStringConvertible, CustomDebugStringConvertible,
    CustomReflectable
  {
    public let senderDid: String
    public let conversationType: ConversationType
    /// Whether the conversation has a mailbox of the maximum anonymity mode.
    public let mailbox: Bool

    /// Whether the chat waits for a DID of this device (`TransferStore.waitsForOwnDid`).
    public let waits: Bool

    public init(
      senderDid: String, conversationType: ConversationType, mailbox: Bool = false,
      waits: Bool = false
    ) {
      self.senderDid = senderDid
      self.conversationType = conversationType
      self.mailbox = mailbox
      self.waits = waits
    }

    /// The lane its transfers run in.
    public var lane: TransferLane {
      TransferLane.of(conversationType, mailbox: mailbox || waits)
    }

    /// The DID stays out, so an origin never leaks it into a log.
    public var description: String {
      "Origin(conversationType=\(conversationType.rawValue))"
    }

    public var debugDescription: String { description }

    public var customMirror: Mirror {
      Mirror(self, children: ["conversationType": conversationType], displayStyle: .struct)
    }
  }

  private let attachmentStore: AttachmentStore
  private let messageStore: MessageStore
  private let conversationStore: ConversationStore
  private let mailboxStore: MailboxStore?
  private let transaction: any DatabaseTransactionRunner
  private let waitsForOwnDid: @Sendable (String) async throws -> Bool

  public init(
    attachmentStore: AttachmentStore, messageStore: MessageStore,
    conversationStore: ConversationStore, mailboxStore: MailboxStore? = nil,
    transaction: any DatabaseTransactionRunner,
    waitsForOwnDid: @escaping @Sendable (String) async throws -> Bool
  ) {
    self.waitsForOwnDid = waitsForOwnDid
    self.attachmentStore = attachmentStore
    self.messageStore = messageStore
    self.conversationStore = conversationStore
    self.mailboxStore = mailboxStore
    self.transaction = transaction
  }

  public func item(_ itemId: String) async throws -> AttachmentRecord? {
    try await attachmentStore.getAttachment(itemId)
  }

  public func items(_ messageId: String) async throws -> [AttachmentRecord] {
    try await attachmentStore.getAttachmentsForMessage(messageId)
  }

  /// `messageId`'s origin, or nil when the message or its conversation is gone, or the
  /// conversation's type is unknown.
  public func origin(_ messageId: String) async throws -> Origin? {
    guard let message = try await messageStore.getMessageById(messageId),
      let conversation = try await conversationStore.getConversationById(message.conversationId),
      let type = ConversationType.allCases.first(where: {
        KotlinText.equals($0.rawValue, conversation.type)
      })
    else { return nil }
    let mailbox =
      try await mailboxStore?.runsOnMailbox(conversation: message.conversationId) ?? false
    return Origin(
      senderDid: message.senderId, conversationType: type, mailbox: mailbox,
      waits: try await waits(conversation: message.conversationId))
  }

  /// `TransferStore.waitsForOwnDid` for `conversationId`.
  public func waits(conversation conversationId: String) async throws -> Bool {
    try await waitsForOwnDid(conversationId)
  }

  /// Every item of `lane` being downloaded, oldest message first; every lane's when `lane` is nil.
  public func downloading(lane: TransferLane? = .main) async throws -> [AttachmentRecord] {
    let items = try await attachmentStore.getItemsInStates(states: [
      TransferState.downloading.rawValue
    ])
    guard let lane else { return items }
    var lanes: [CodeUnitKey: TransferLane] = [:]
    var inLane: [AttachmentRecord] = []
    for item in items {
      let key = CodeUnitKey(item.messageId)
      if lanes[key] == nil {
        lanes[key] = try await origin(item.messageId)?.lane ?? .main
      }
      if lanes[key] == lane { inLane.append(item) }
    }
    return inLane
  }

  /// What this device already holds of `item`'s blob, under another row (the attachments protocol
  /// "The app helps"), as far as it says something of `item`:
  /// - an `AVAILABLE` copy first, which the caller checks again under `item`'s own descriptor;
  /// - otherwise a row that found the blob `EXPIRED`: `gone` is the mediator's answer for the blob
  ///   id, whoever named it;
  /// - otherwise a `CORRUPT` row with `item`'s descriptor values (`key`, `digest`, `size` and
  ///   `padded_size`), whose checks `item` would fail the same way.
  ///
  /// Narrower than "by blob id" in the attachments protocol: a `CORRUPT` row of another descriptor
  /// failed under its own key or digest, which says nothing of `item`'s, so a peer who names
  /// someone else's blob id with a key of its own cannot make that blob `CORRUPT` here for everyone
  /// else. A `REFUSED` row is the receiver's policy for its own descriptor and fetched nothing, so
  /// it is never passed on. Nil when there is nothing to go by, or `item` has no blob id.
  public func heldCopy(_ item: AttachmentRecord) async throws -> AttachmentRecord? {
    guard let blobId = item.blobId else { return nil }
    let held = try await attachmentStore.getItemsOfBlob(
      blobId: blobId, states: Self.heldStates, excludedId: item.id)
    return held.first { $0.isIn(.available) }
      ?? held.first { $0.isIn(.expired) }
      ?? held.first { $0.isIn(.corrupt) && $0.hasDescriptorValues(of: item) }
  }

  /// Writes `item` as it now is, by compare-and-set: only while its row is still in `from`, the
  /// state its writer last stored or read. So a download that is late never brings back an item
  /// that another download settled or that a delete took meanwhile. The row's `peer_fetch_state`
  /// and `peer_delete_state` stay as the row holds them, and so do its `conversation_id` and
  /// `message_timestamp`: a fold of a leftover conversation that ran since the writer read the item
  /// has refiled them with the message.
  ///
  /// - Returns: false, writing nothing, when the row is gone or no longer the writer's.
  public func update(_ item: AttachmentRecord, from: TransferState) async throws -> Bool {
    let attachmentStore = attachmentStore
    return try await transaction {
      guard let row = try await attachmentStore.getAttachment(item.id), row.isIn(from) else {
        return false
      }
      var write = item
      write.peerFetchState = row.peerFetchState
      write.peerDeleteState = row.peerDeleteState
      write.conversationId = row.conversationId
      write.messageTimestamp = row.messageTimestamp
      return try await attachmentStore.updateAttachment(write) > 0
    }
  }

  /// Moves `itemId` from one of `from` to `to` by compare-and-set; true when it moved.
  public func transition(_ itemId: String, from: [TransferState], to: TransferState) async throws
    -> Bool
  {
    try await attachmentStore.transitionItem(
      attachmentId: itemId, from: from.map(\.rawValue), to: to.rawValue) > 0
  }

  /// The states of another row of a blob that can spare an item its grant.
  private static let heldStates = [
    TransferState.available.rawValue,
    TransferState.expired.rawValue,
    TransferState.corrupt.rawValue,
  ]
}

extension AttachmentRecord {
  /// Whether this row's descriptor names `other`'s key, digest and sizes: the values every check of
  /// the attachments protocol goes by.
  fileprivate func hasDescriptorValues(of other: AttachmentRecord) -> Bool {
    guard let key = blobKey, let digest else { return false }
    return size == other.size && paddedSize == other.paddedSize
      && other.blobKey == key && other.digest == digest
  }
}
