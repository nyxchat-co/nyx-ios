import Foundation
import NyxFoundation
public import NyxProtocol

/// What a change to a scheduled message came to.
public enum ScheduledChange: Sendable, Hashable {
  /// The message changed.
  case done

  /// The message was sent, deleted or never scheduled by the time the change reached it: nothing
  /// changed.
  case gone
}

/// The parameters of `ScheduleMessageUseCase`; `at` is when the text is to be sent.
public struct ScheduleMessageParams: Sendable, Hashable {
  public var conversationId: String
  public var content: String
  public var senderId: String
  public var at: Int64
  public var replyTo: ReplyTo?
  public var linkPreview: LinkPreview?
  public var mentions: [Mention]

  public init(
    conversationId: String, content: String, senderId: String, at: Int64, replyTo: ReplyTo? = nil,
    linkPreview: LinkPreview? = nil, mentions: [Mention] = []
  ) {
    self.conversationId = conversationId
    self.content = content
    self.senderId = senderId
    self.at = at
    self.replyTo = replyTo
    self.linkPreview = linkPreview
    self.mentions = mentions
  }
}

/// Schedules a text of ours: nyx-android's `ScheduleMessageUseCase`. The row is stored `scheduled`
/// with its time, in its time order at the bottom of the chat, and nothing leaves the device. An
/// attachment message is scheduled through `SendAttachmentsUseCase` with its time.
///
/// Refused, with nothing stored, as `AppError.validationError` over `fieldTime` for a time that is
/// not in the future, `fieldConversation` for a chat that takes no scheduled message
/// (`ScheduleRules.takes(_:)`: not a whistle thread, not the note to self), and with no field for a
/// text over the chat budget.
public struct ScheduleMessageUseCase: UseCase {
  /// `field` of a refusal over the time.
  public static let fieldTime = "time"

  /// `field` of a refusal over the conversation.
  public static let fieldConversation = "conversation"

  private let messageRepository: any MessageRepository
  private let scheduled: any ScheduledMessageRepository
  private let clock: any NyxClock

  public init(
    messageRepository: any MessageRepository, scheduled: any ScheduledMessageRepository,
    clock: any NyxClock = SystemClock()
  ) {
    self.messageRepository = messageRepository
    self.scheduled = scheduled
    self.clock = clock
  }

  public func callAsFunction(_ params: ScheduleMessageParams) async throws -> Message {
    if !ScheduleRules.isAcceptable(at: params.at, now: clock.currentTimeMillis) {
      throw AppError.validationError(
        message: "A message is scheduled for a time to come", field: Self.fieldTime)
    }
    if MessageText.isOverChatBudget(params.content) {
      throw AppError.validationError(message: "Message is too long")
    }
    let conversation = try await messageRepository.getConversationById(params.conversationId)
    if !ScheduleRules.takes(conversation) {
      throw AppError.validationError(
        message: "This conversation takes no scheduled message", field: Self.fieldConversation)
    }

    let message = Message(
      id: UUID().uuidString.lowercased(),
      conversationId: params.conversationId,
      senderId: params.senderId,
      content: params.content,
      // Its time stands in for the send's: the bubble sits at the bottom, in the order it will go
      timestamp: params.at,
      status: .scheduled,
      type: .text,
      replyTo: params.replyTo,
      linkPreview: params.linkPreview,
      mentions: conversation?.type == .group
        ? MentionsCodec.validated(params.mentions, text: params.content) : [],
      scheduledAt: params.at)
    return try await scheduled.storeScheduled(message)
  }
}

/// Moves a scheduled message to another time: nyx-android's `RescheduleMessageUseCase`. The new
/// time is held to the same rule as the first: strictly in the future, `AppError.validationError`
/// over `ScheduleMessageUseCase.fieldTime` otherwise. The timer follows the row by itself
/// (`ScheduledMessageRepository.observeNextScheduledAt()`).
public struct RescheduleMessageUseCase: Sendable {
  private let scheduled: any ScheduledMessageRepository
  private let clock: any NyxClock

  public init(scheduled: any ScheduledMessageRepository, clock: any NyxClock = SystemClock()) {
    self.scheduled = scheduled
    self.clock = clock
  }

  public func callAsFunction(_ messageId: String, at: Int64) async throws -> ScheduledChange {
    if !ScheduleRules.isAcceptable(at: at, now: clock.currentTimeMillis) {
      throw AppError.validationError(
        message: "A message is scheduled for a time to come",
        field: ScheduleMessageUseCase.fieldTime)
    }
    return try await scheduled.reschedule(messageId, at: at) ? .done : .gone
  }
}

/// Replaces the text of a scheduled message, held to the same budget as a send: nyx-android's
/// `EditScheduledMessageUseCase`. The text as typed is stored, trimmed; one with nothing in it is
/// refused with `AppError.validationError`, since an empty message would have nothing to send.
///
/// A scheduled message with attachment items takes the new text as its caption, which may be
/// empty, under the rules of a caption at send (`SendAttachmentsUseCase`): U+0000 removed, at most
/// `AppConstants.Validation.maxMessageLength` characters, and none at all on a view-once message
/// (`SendAttachmentsUseCase.fieldCaption` when refused). Otherwise the message would be built at
/// its time, refused there and fail for good.
public struct EditScheduledMessageUseCase: Sendable {
  private let scheduled: any ScheduledMessageRepository

  public init(scheduled: any ScheduledMessageRepository) {
    self.scheduled = scheduled
  }

  public func callAsFunction(
    _ messageId: String, text: String, hasAttachments: Bool, viewOnce: Bool = false
  ) async throws -> ScheduledChange {
    let trimmed = MessageText.withoutNul(text).kotlinTrimmed
    if MessageText.isOverChatBudget(trimmed) {
      throw AppError.validationError(message: "Message is too long")
    }
    if !hasAttachments && !MessageText.hasText(trimmed) {
      throw AppError.validationError(message: "A message has text to send")
    }
    if hasAttachments {
      if viewOnce && !trimmed.isEmpty {
        throw AppError.validationError(
          message: "A view-once message takes no caption",
          field: SendAttachmentsUseCase.fieldCaption)
      }
      if trimmed.kotlinLength > AppConstants.Validation.maxMessageLength {
        throw AppError.validationError(
          message: "Caption is too long", field: SendAttachmentsUseCase.fieldCaption)
      }
    }
    return try await scheduled.editText(messageId, text: trimmed) ? .done : .gone
  }
}

/// Sends a scheduled message now, ahead of its time ("Send now"), through the path a due one takes.
public struct SendScheduledNowUseCase: Sendable {
  private let sendDue: SendDueScheduledMessagesUseCase

  public init(sendDue: SendDueScheduledMessagesUseCase) {
    self.sendDue = sendDue
  }

  public func callAsFunction(_ messageId: String) async throws -> ScheduledChange {
    try await sendDue.sendNow(messageId) ? .done : .gone
  }
}

/// Deletes a scheduled message with its items and files; nothing of it had left the device.
public struct CancelScheduledMessageUseCase: Sendable {
  private let scheduled: any ScheduledMessageRepository

  public init(scheduled: any ScheduledMessageRepository) {
    self.scheduled = scheduled
  }

  public func callAsFunction(_ messageId: String) async throws -> ScheduledChange {
    try await scheduled.cancel(messageId) ? .done : .gone
  }
}
