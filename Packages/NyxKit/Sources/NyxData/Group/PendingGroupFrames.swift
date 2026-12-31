import NyxDomain
import NyxFoundation
import NyxPersistence
import NyxProtocol
import os

/// Holds the chat, attachment and group-info frames of a group member the roster does not name yet,
/// and the group-info frames that arrived before the roster recorded the group's creator: the port
/// of nyx-android's `PendingGroupFrames`.
///
/// A member's first message can arrive before the roster that adds them, and the handlers could
/// not file it, so it was dropped and ACKed. `hold` keeps it in the database instead, so it
/// survives a restart, and `release` hands it to the handlers again, oldest first, once a roster
/// has added the sender. The group is the one our own group DID in the frame's `to` belongs to,
/// since the frame names no group.
///
/// The buffer is bounded: `AppConstants.Group.maxPendingFramesPerGroup` frames per group, of which
/// one sender holds `maxPendingFramesPerSender`, `maxPendingBytesPerGroup` bytes of which one
/// sender holds `maxPendingBytesPerSender`, for `pendingFrameMaxAgeMs`. A frame whose text or
/// descriptor is over the size a handler accepts is not held at all. A sender's bounds are applied
/// before the group's, so one that mints many DIDs pushes out its own frames first. What exceeds a
/// bound is dropped silently, and the rows go with the conversation and when we leave or are
/// removed. A sender who never becomes a member leaves nothing but rows that age out, and no
/// handler retries them.
///
/// A handler that fails during `release` leaves its frame kept, and `release` throws once every
/// frame has had its turn, so the roster that triggered it is not ACKed and is applied again,
/// which changes nothing. A frame the handler holds again, its sender still unknown, stays kept.
///
/// The handlers are taken as closures because they hold this buffer themselves.
public final class PendingGroupFrames: PendingGroupFrameBuffer {
  private struct FrameKey: Hashable, Sendable {
    let senderDid: String
    let wireId: String
  }

  private struct Releasing {
    var keys = Set<FrameKey>()
    var heldAgain = Set<FrameKey>()
  }

  private let frameStore: GroupPendingFrameStore
  private let memberStore: GroupMemberStore
  private let messageRepository: any MessageRepository
  private let chatHandler: @Sendable () -> IncomingChatMessageHandler
  private let attachmentHandler: @Sendable () -> IncomingAttachmentMessageHandler
  private let controlHandler: @Sendable () -> IncomingControlFrameHandler
  private let relayStale: @Sendable (String) async throws -> Void
  private let clock: any NyxClock
  private let releasing = OSAllocatedUnfairLock(initialState: Releasing())
  private let log = NyxLog(.groups)

  public init(
    database: NyxDatabase,
    messageRepository: any MessageRepository,
    chatHandler: @escaping @Sendable () -> IncomingChatMessageHandler,
    attachmentHandler: @escaping @Sendable () -> IncomingAttachmentMessageHandler,
    controlHandler: @escaping @Sendable () -> IncomingControlFrameHandler,
    relayStale: @escaping @Sendable (String) async throws -> Void,
    clock: any NyxClock = SystemClock()
  ) {
    frameStore = GroupPendingFrameStore(database: database)
    memberStore = GroupMemberStore(database: database)
    self.messageRepository = messageRepository
    self.chatHandler = chatHandler
    self.attachmentHandler = attachmentHandler
    self.controlHandler = controlHandler
    self.relayStale = relayStale
    self.clock = clock
  }

  public func hold(frame: String, from: String, wireId: String) async throws {
    let key = FrameKey(senderDid: from, wireId: wireId)
    let keptByRelease = releasing.withLock { state in
      guard state.keys.contains(key) else { return false }
      state.heldAgain.insert(key)
      return true
    }
    if keptByRelease { return }
    guard let json = try? JSONObject(parsing: frame), Self.isWithinHandlerLimits(json) else {
      log.debug("Frame over the size its handler accepts dropped")
      return
    }
    guard let groupId = try await groupAddressedBy(json),
      try await messageRepository.getConversationById(groupId) != nil
    else {
      log.debug("Frame from a DID no conversation knows dropped")
      return
    }
    let now = clock.currentTimeMillis
    try await frameStore.deleteOlderThan(cutoff: now - AppConstants.Group.pendingFrameMaxAgeMs)
    try await frameStore.insert(
      GroupPendingFrameRecord(
        groupId: groupId, senderDid: from, wireId: wireId, frame: frame, receivedAt: now))
    try await frameStore.trimSender(
      groupId: groupId, senderDid: from, keep: AppConstants.Group.maxPendingFramesPerSender)
    try await frameStore.trimSenderBytes(
      groupId: groupId, senderDid: from, keepBytes: AppConstants.Group.maxPendingBytesPerSender)
    try await frameStore.trimGroup(
      groupId: groupId, keep: AppConstants.Group.maxPendingFramesPerGroup)
    try await frameStore.trimGroupBytes(
      groupId: groupId, keepBytes: AppConstants.Group.maxPendingBytesPerGroup)
    log.debug("Frame from a sender the roster does not name yet kept")
  }

  public func release(groupId: String) async throws {
    try await pruneExpired()
    var firstFailure: (any Error)?
    for row in try await frameStore.getReleasable(groupId: groupId) {
      let key = FrameKey(senderDid: row.senderDid, wireId: row.wireId)
      releasing.withLock { $0.keys.insert(key) }
      defer {
        releasing.withLock { state in
          state.keys.remove(key)
          state.heldAgain.remove(key)
        }
      }
      do {
        try await handle(row.frame)
        if !releasing.withLock({ $0.heldAgain.contains(key) }) {
          // Its sender has a chat only now, so our other devices can get their copy only now
          try await relayStale(row.frame)
          try await frameStore.delete(id: row.id)
        }
      } catch is CancellationError {
        throw CancellationError()
      } catch {
        log.error("Kept frame failed on release: \(errorTypeName(error))")
        firstFailure = firstFailure ?? error
      }
    }
    if let firstFailure { throw firstFailure }
  }

  /// Drops every kept frame older than `pendingFrameMaxAgeMs`, in every group.
  public func pruneExpired() async throws {
    try await frameStore.deleteOlderThan(
      cutoff: clock.currentTimeMillis - AppConstants.Group.pendingFrameMaxAgeMs)
  }

  private func handle(_ frame: String) async throws {
    let type = (try? JSONObject(parsing: frame))?.optString("type", fallback: "") ?? ""
    if KotlinText.equals(type, DIDCommType.basicMessage.rawValue) {
      try await chatHandler().handleMessage(frame)
    } else if KotlinText.equals(type, DIDCommType.attachment.rawValue) {
      try await attachmentHandler().handleMessage(frame)
    } else if KotlinText.equals(type, DIDCommType.groupInfo.rawValue) {
      try await controlHandler().handleMessage(frame)
    }
  }

  /// Whether the handler of `frame`'s type would take its body: a chat text within
  /// `MessageText.maxChatTextBytes`, a descriptor within what a receiver accepts, which the
  /// inbound pipeline measured on the wire.
  private static func isWithinHandlerLimits(_ frame: JSONObject) -> Bool {
    let type = frame.optString("type", fallback: "")
    if KotlinText.equals(type, DIDCommType.basicMessage.rawValue) {
      return frame.optString("body", fallback: "").utf8.count <= MessageText.maxChatTextBytes
    }
    if KotlinText.equals(type, DIDCommType.attachment.rawValue) {
      return (InboundBodySize.of(frame) ?? .max) <= AttachmentDescriptorCodec.receiverMaxBodyBytes
    }
    if KotlinText.equals(type, DIDCommType.groupInfo.rawValue) {
      return (InboundBodySize.of(frame) ?? .max) <= ProfileCodec.maxAvatarBase64Length + 4_096
    }
    return false
  }

  private func groupAddressedBy(_ frame: JSONObject) async throws -> String? {
    guard let to = frame.optJSONArray("to") else { return nil }
    for index in to.indices {
      let did = to.optString(index)
      if !KotlinText.isBlank(did), let groupId = try await memberStore.findGroupIdByOurDid(did) {
        return groupId
      }
    }
    return nil
  }
}
