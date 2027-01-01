/// The three calls the transfer layer makes for the blobs of one lane: the grants, and the bytes
/// up and down.
public struct BlobLane: Sendable {
  public let grants: any BlobGrants
  public let uploads: any BlobUploads
  public let downloads: any BlobDownloads
  /// Whether the lane is a mailbox's.
  public let mailbox: Bool

  public init(
    grants: any BlobGrants, uploads: any BlobUploads, downloads: any BlobDownloads,
    mailbox: Bool = false
  ) {
    self.mailbox = mailbox
    self.grants = grants
    self.uploads = uploads
    self.downloads = downloads
  }
}

/// The blob lane of the whistle threads (`docs/protocols/attachments.md`), kept apart from the main
/// account's: the grants are asked on the whistle account's own link, and the bytes move through
/// Tor to the mediator's onion relay. Nothing of a whistle thread's blobs reaches the main
/// socket, `BlobGrants` or the clearnet `BlobHttpClient`. The port of nyx-android's
/// `WhistleBlobLanes`.
public protocol WhistleBlobLanes: Sendable {
  /// The lane of the whistle thread `conversationId`, or nil when it is no whistle thread, or its
  /// account cannot be named.
  func laneOf(conversationId: String) async throws -> BlobLane?

  /// The control requests of the mailbox `mailboxDid`, named by its DID because its chat may be
  /// gone by the time one is asked; nil where there are no mailboxes.
  func grantsOf(mailboxDid: String) -> (any BlobGrants)?

  /// Forgets what the lanes kept of the accounts: the app lock and a logout call it
  /// (`TransferManager.stopForLock()`).
  func clear()
}

extension WhistleBlobLanes {
  public func grantsOf(mailboxDid: String) -> (any BlobGrants)? { nil }
  public func clear() {}
}

/// No whistle lane: the transfer layer of a build or a test that has no whistles.
struct NoWhistleBlobLanes: WhistleBlobLanes {
  func laneOf(conversationId: String) async -> BlobLane? { nil }
}

/// Why a chat of the whistle lane has work, which says when it may reach the network.
public enum WhistleWork: Sendable {
  /// The person sent something in this chat: it goes as soon as the chat's link is up.
  case sentByHand

  /// The person tapped a download in this chat: it starts as soon as the chat's link is up.
  case tappedDownload

  /// Work that nothing in this chat asked for just now, such as a released message, a copy of a
  /// share to several chats or a cancel: a chat whose account is held waits its turn.
  case queued
}

/// What the transfer manager asks of the whistle lane's transfers: a pass over one chat's queue,
/// the stop of one message's, and the stop of all.
public protocol WhistleTransferDriver: Sendable {
  /// Work of the whistle lane arrived in `conversationId`: it runs if the app is in the
  /// foreground, and at the next foregrounding if not.
  func kick(conversationId: String, for work: WhistleWork)

  /// Stops the pass working on `messageId`, or the pass in flight when it is nil.
  func cancelRunning(messageId: String?)

  /// Stops the lane: the app lock or a logout. Nothing runs until `resume()`.
  func stop()

  /// The PIN: the lane runs again, over what is stored.
  func resume()
}

/// What `WhistleTransfers` asks of the runner of the whistle lane: `TransferRunner`, or a test's
/// fake.
/// What the passes over one chat have done: how many steps went through, and how many messages
/// failed for good.
public struct PassTally: Sendable, Equatable {
  public var moved: Int
  public var failed: Int

  public init(moved: Int = 0, failed: Int = 0) {
    self.moved = moved
    self.failed = failed
  }
}

public protocol WhistleLanePasses: Sendable {
  /// One pass over `phases` of the messages of `conversationId`.
  func run(
    _ phases: Set<TransferPhase>, conversationId: String?,
    onPhase: @escaping @Sendable (TransferPhase) async throws -> Void
  ) async throws -> TransferPassResult

  /// The conversations that have work for a pass.
  func conversationsWithWork() async throws -> Set<String>

  /// Whether a pass over `conversationId` would reach the network now: an item to upload, a
  /// descriptor to send or a tapped download. Preparation alone reaches nothing.
  func needsNetwork(conversationId: String) async throws -> Bool

  /// What the passes over `conversationId` have done so far, to tell how one turn went.
  func tally(conversationId: String) -> PassTally

  /// Stops the pass working on `messageId`, or the passes in flight when it is nil.
  func cancelRunning(messageId: String?)
}

extension TransferRunner: WhistleLanePasses {}

/// No whistle lane: the transfer layer of a test that has no whistles.
struct NoWhistleTransfers: WhistleTransferDriver {
  func kick(conversationId: String, for work: WhistleWork) {}
  func cancelRunning(messageId: String?) {}
  func stop() {}
  func resume() {}
}
