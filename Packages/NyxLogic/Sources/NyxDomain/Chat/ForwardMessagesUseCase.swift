import Foundation
import NyxFoundation

/// What a forward is asked to do.
public struct ForwardParams: Sendable, Hashable, CustomStringConvertible {
  /// The chat the messages are in.
  public var sourceConversationId: String
  /// The messages, in any order; they go in the order they were sent.
  public var messageIds: [String]
  /// The chats they go to.
  public var targetConversationIds: [String]
  /// A text of the user's that follows the forwarded messages in each chat, or nil for none.
  public var comment: String?

  public init(
    sourceConversationId: String, messageIds: [String], targetConversationIds: [String],
    comment: String?
  ) {
    self.sourceConversationId = sourceConversationId
    self.messageIds = messageIds
    self.targetConversationIds = targetConversationIds
    self.comment = comment
  }

  // The ids and the comment are the user's own words and chats
  public var description: String {
    "ForwardParams(messages=\(messageIds.count), targets=\(targetConversationIds.count))"
  }
}

/// What a forward set going.
public struct ForwardResult: Sendable, Hashable {
  /// The chats the messages are being sent to.
  public var targets: Int
  /// The chats left out because they take no forward: a whistle thread, a closed or pending chat,
  /// or one that is gone.
  public var refusedTargets: Int

  public init(targets: Int, refusedTargets: Int) {
    self.targets = targets
    self.refusedTargets = refusedTargets
  }
}

/// Forwards messages to other chats: each message goes to each chat as a new message of ours,
/// under a new id, with no mark of where it came from and no reference to it. nyx-android's
/// `ForwardMessagesUseCase`.
///
/// - **Text** is sent as a text (`SendMessageUseCase`); the target chat's lifetime applies to it as
///   to any message sent there.
/// - **Attachment messages** are made again: each item is encrypted under a new key from this
///   device's own copy of it and uploaded as a new blob (`ForwardAttachmentRepository`,
/// `docs/protocols/attachments.md`, "Lifetimes"), and the source's blob and key are never used. The
/// caption goes with them.
/// - **The comment** follows the forwarded messages in each chat.
///
/// Everything is checked before anything is sent, and a refusal is an `AppError.validationError`
/// whose `field` says what was refused (`fieldMessages`, `fieldItems`, `fieldTargets`,
/// `fieldSource` or `fieldComment`): no message at all, more than `ForwardRules.maxMessages`, one that is deleted,
/// view-once, a system line or an attachment message whose items are not on this device; no target
/// or more than `ForwardRules.maxTargets`, or none that takes a forward; a source that is a whistle
/// thread (never forwarded from, since the thread is the organisation's record); a comment over the
/// chat budget. A target that takes no forward (a whistle thread among them) is left out and
/// counted in `ForwardResult.refusedTargets`.
///
/// The sending runs on tasks of their own, one for each chat, the chat's messages in order: a chat
/// that is offline does not hold up the others, and leaving the screen does not stop a forward the
/// user confirmed. A message that fails in one chat does not stop the rest; it stays there as a
/// failed message the user can resend.
public struct ForwardMessagesUseCase: Sendable {
  /// `field` of a refusal over the messages.
  public static let fieldMessages = "messages"
  /// `field` of a refusal over an attachment that is not on this device.
  public static let fieldItems = "items"
  /// `field` of a refusal over the chats they go to.
  public static let fieldTargets = "targets"
  /// `field` of a refusal over the chat they come from.
  public static let fieldSource = "source"
  /// `field` of a refusal over the comment.
  public static let fieldComment = "comment"

  private let messageRepository: any MessageRepository
  private let groupRepository: any GroupRepository
  private let sendMessage: SendMessageUseCase
  private let forwardAttachments: any ForwardAttachmentRepository
  private let transfers: any AttachmentTransferRepository
  private let requestNotificationPermission: RequestNotificationPermissionUseCase
  private let clock: any NyxClock
  private let spread: @Sendable ([String]) async -> Void
  private let log: NyxLog

  public init(
    messageRepository: any MessageRepository,
    groupRepository: any GroupRepository,
    sendMessage: SendMessageUseCase,
    forwardAttachments: any ForwardAttachmentRepository,
    transfers: any AttachmentTransferRepository,
    requestNotificationPermission: RequestNotificationPermissionUseCase,
    clock: any NyxClock = SystemClock(),
    spread: @escaping @Sendable ([String]) async -> Void = { _ in }
  ) {
    self.init(
      messageRepository: messageRepository, groupRepository: groupRepository,
      sendMessage: sendMessage, forwardAttachments: forwardAttachments, transfers: transfers,
      requestNotificationPermission: requestNotificationPermission, clock: clock,
      spread: spread, log: NyxLog(.chat))
  }

  init(
    messageRepository: any MessageRepository,
    groupRepository: any GroupRepository,
    sendMessage: SendMessageUseCase,
    forwardAttachments: any ForwardAttachmentRepository,
    transfers: any AttachmentTransferRepository,
    requestNotificationPermission: RequestNotificationPermissionUseCase,
    clock: any NyxClock,
    spread: @escaping @Sendable ([String]) async -> Void = { _ in },
    log: NyxLog
  ) {
    self.messageRepository = messageRepository
    self.groupRepository = groupRepository
    self.sendMessage = sendMessage
    self.forwardAttachments = forwardAttachments
    self.transfers = transfers
    self.requestNotificationPermission = requestNotificationPermission
    self.clock = clock
    self.spread = spread
    self.log = log
  }

  @discardableResult
  public func callAsFunction(_ params: ForwardParams) async throws -> ForwardResult {
    let ids = distinct(params.messageIds)
    if !(1...ForwardRules.maxMessages).contains(ids.count) {
      throw AppError.validationError(
        message: "A forward carries 1 to \(ForwardRules.maxMessages) messages",
        field: Self.fieldMessages)
    }
    let targetIds = distinct(params.targetConversationIds)
    if !(1...ForwardRules.maxTargets).contains(targetIds.count) {
      throw AppError.validationError(
        message: "A forward goes to 1 to \(ForwardRules.maxTargets) chats",
        field: Self.fieldTargets)
    }
    let comment = params.comment.map { MessageText.withoutNul($0).kotlinTrimmed } ?? ""
    if MessageText.isOverChatBudget(comment) {
      throw AppError.validationError(message: "Comment is too long", field: Self.fieldComment)
    }

    guard let source = try await messageRepository.getConversationById(params.sourceConversationId),
      ForwardRules.canForwardFrom(source)
    else {
      throw AppError.validationError(
        message: "Messages of this chat are not forwarded", field: Self.fieldSource)
    }
    var messages: [Message] = []
    for id in ids {
      guard let message = try await messageRepository.getMessage(messageId: id),
        message.conversationId.isSameText(as: source.id), ForwardRules.canForward(message)
      else {
        throw AppError.validationError(
          message: "A message cannot be forwarded", field: Self.fieldMessages)
      }
      if message.type != .text, !(try await forwardAttachments.isForwardable(messageId: id)) {
        throw AppError.validationError(
          message: "An item of the message is not on this device", field: Self.fieldItems)
      }
      messages.append(message)
    }
    let inOrder = messages.sorted { $0.timestamp < $1.timestamp }

    var targets: [Conversation] = []
    for id in targetIds {
      if let target = try await messageRepository.getConversationById(id),
        ForwardRules.acceptsForward(target)
      {
        targets.append(target)
      }
    }
    if targets.isEmpty {
      throw AppError.validationError(
        message: "None of the chats takes a forward", field: Self.fieldTargets)
    }

    await spread(targets.map(\.id))
    for target in targets {
      guard let ourDid = try await ourDid(in: target) else { continue }
      Task { await forward(inOrder, comment: comment, into: target, as: ourDid) }
    }
    return ForwardResult(targets: targets.count, refusedTargets: targetIds.count - targets.count)
  }

  private func distinct(_ ids: [String]) -> [String] {
    var seen = Set<CodeUnitKey>()
    return ids.filter { seen.insert(CodeUnitKey($0)).inserted }
  }

  /// Sends `messages` and then `comment` into `target`, in order; a message that fails is logged,
  /// by its type only, and the rest go on.
  private func forward(
    _ messages: [Message], comment: String, into target: Conversation, as ourDid: String
  ) async {
    for message in messages {
      do {
        if message.type == .text {
          _ = try await sendMessage(
            SendMessageParams(
              conversationId: target.id, content: message.content, senderId: ourDid))
        } else if !(try await forwardAttachment(message, into: target, as: ourDid)) {
          log.warning("An item was gone before it could be forwarded")
        }
      } catch is CancellationError {
        return
      } catch {
        log.warning("A message was not forwarded: \(errorTypeName(error))")
      }
    }
    if comment.isEmpty { return }
    do {
      _ = try await sendMessage(
        SendMessageParams(conversationId: target.id, content: comment, senderId: ourDid))
    } catch is CancellationError {
      return
    } catch {
      log.warning("A comment was not sent: \(errorTypeName(error))")
    }
  }

  /// Makes `message` again in `target` under a new id, with its items encrypted afresh, and hands
  /// it to the transfer layer.
  ///
  /// - Returns: false when an item could not be copied.
  private func forwardAttachment(
    _ message: Message, into target: Conversation, as ourDid: String
  ) async throws -> Bool {
    let draft = Message(
      id: UUID().uuidString.lowercased(), conversationId: target.id, senderId: ourDid,
      content: message.content, timestamp: clock.currentTimeMillis, status: .sending,
      type: message.type)
    guard
      let created = try await forwardAttachments.createForward(
        draft, sourceMessageId: message.id)
    else { return false }
    try await transfers.enqueueSend(messageId: created.id)
    if !target.isNoteToSelf {
      try await requestFirstTransferPermission(requestNotificationPermission, log: log)
    }
    log.debug("Forwarded an attachment message")
    return true
  }

  /// Our DID in `conversation`: the one the user is the participant under, or the group DID; nil
  /// when it has none.
  private func ourDid(in conversation: Conversation) async throws -> String? {
    switch conversation.type {
    case .group: try await groupRepository.getOurGroupDid(groupId: conversation.id)
    default: conversation.participants.first(where: \.isCurrentUser)?.userId
    }
  }
}
