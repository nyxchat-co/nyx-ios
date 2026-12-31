import Foundation
import NyxFoundation
import NyxProtocol

/// The parameters of `SendAttachmentsUseCase`.
public struct SendAttachmentsParams: Sendable {
  /// The conversation the message goes into.
  public var conversationId: String
  /// Our DID in that conversation.
  public var senderId: String
  /// The text that goes with the items, or nil for none.
  public var caption: String?
  /// What the user picked, in the order the message shows them; empty for a voice note.
  public var items: [OutgoingAttachment]
  /// A recorded voice note the composer holds, sent alone, or nil.
  public var voiceNote: (any VoiceNoteDraft)?
  /// Send the one image or video as view-once: the other side opens it once and it is then deleted
  /// on both devices (`docs/protocols/attachments.md`). It takes no caption.
  public var viewOnce: Bool
  /// When the message is to be sent, epoch millis, or nil to send it now. A scheduled message is
  /// stored `scheduled` and its items are prepared and encrypted, but nothing is uploaded or sent
  /// until the time has come (`SendAttachmentsUseCase.fieldTime` and `fieldConversation` refuse a
  /// time in the past and a chat that takes no scheduled message).
  public var scheduledAt: Int64?

  public init(
    conversationId: String,
    senderId: String,
    caption: String?,
    items: [OutgoingAttachment],
    voiceNote: (any VoiceNoteDraft)? = nil,
    viewOnce: Bool = false,
    scheduledAt: Int64? = nil
  ) {
    self.conversationId = conversationId
    self.senderId = senderId
    self.caption = caption
    self.items = items
    self.voiceNote = voiceNote
    self.viewOnce = viewOnce
    self.scheduledAt = scheduledAt
  }
}

/// Sends an attachment message (`docs/protocols/attachments.md`, "On the device" step 1):
/// nyx-android's `SendAttachmentsUseCase`.
///
/// The message row (`SENDING`, the caption in `content`) and one `PREPARING` row per item, with
/// its source, are written in one transaction, so the bubble appears at once; then the message
/// goes to the transfer layer, which prepares and uploads the items and sends the descriptor once
/// every item is uploaded.
///
/// **A scheduled message** (`SendAttachmentsParams.scheduledAt`) is stored `scheduled` with its
/// time in the same transaction, its items `PREPARING` as for any message, and handed to the
/// transfer layer, which prepares and encrypts them and goes no further: no grant is asked for, no
/// byte is uploaded and no descriptor is built before the send at its time moves the row to
/// `SENDING` (`SendDueScheduledMessagesUseCase`), so nothing reaches the mediator or the blob store
/// early. Our features wait for that send too, and so does the notification permission's
/// first-transfer request.
///
/// The rows and the hand-over run on a task of their own, which the caller's cancellation does not
/// reach: a chat closed in between would otherwise leave a `SENDING` message no transfer is coming
/// for. Once handed over, the message no longer depends on the caller.
///
/// A voice note (`SendAttachmentsParams.voiceNote`) goes alone, as one item: it was encrypted when
/// its recording stopped, so its item is stored `ENCRYPTED`, with its waveform, and
/// the transfer layer only uploads it. The draft is the message's from then on.
///
/// This build sends plain files (`AttachmentKind.file`), photos (`AttachmentKind.image`,
/// re-encoded when they are prepared), videos (`AttachmentKind.video`, picked or recorded by the
/// in-app camera, transcoded when they are prepared) and voice notes.
///
/// Each refusal is an `AppError.validationError` whose `field` names what was refused
/// (`fieldItems`, `fieldCaption`, `fieldConversation` or `fieldVoiceNote`), so the composer can say
/// why in the user's language without reading the message.
///
/// **View once** (`SendAttachmentsParams.viewOnce`) is for exactly one photo or video, with no
/// caption, in a direct or group chat: a whistle thread, the note to self, a file, a voice note and
/// a message with more items or a caption are refused with `fieldItems`.
///
/// **Whistle threads** take what the thread's record says its organisation takes
/// (`WhistleAttachmentsRepository`), and only once the thread is active. A message is refused with
/// the `AttachmentRefusal` of the first rule it breaks, before anything is stored: no
/// `attachments/1` on record, a photo sent as a file, an item of a kind the thread does not
/// receive, and an item whose padded size is over the thread's `max_bytes` where it is known
/// before preparation (a file whose provider names its size, a voice note). A photo's size is held
/// to `max_bytes` once it is prepared, before its upload. A file there carries `document.<ext>`
/// rather than its picked name unless the user kept the name (`OutgoingNames.generic`).
///
/// A message the transfer layer took also asks for the notification permission's first-transfer
/// request (`docs/protocols/push.md`, "Registration"), which does nothing on an install that asked
/// before, and for our features to go with it in a group or a whistle thread, as a text does.
public struct SendAttachmentsUseCase: UseCase {
  /// Items per descriptor.
  public static let maxItems = 10

  /// The kinds this build prepares from a picked or recorded source; a voice note comes as
  /// `SendAttachmentsParams.voiceNote`.
  public static let sendableKinds: Set<AttachmentKind> = [.file, .image, .video]

  /// `field` of a refusal over the items: none, more than `maxItems`, or a kind this build does
  /// not send.
  public static let fieldItems = "items"

  /// `field` of a refusal over the caption: over its character limit or the chat byte budget.
  public static let fieldCaption = "caption"

  /// `field` of a refusal over the conversation: not found, or closed.
  public static let fieldConversation = "conversation"

  /// `field` of a refusal over a voice note: sent with other items, or gone.
  public static let fieldVoiceNote = "voiceNote"

  /// `field` of a refusal over the time a message is scheduled for: not in the future.
  public static let fieldTime = "time"

  private let messageRepository: any MessageRepository
  private let outgoingAttachments: any OutgoingAttachmentRepository
  private let whistleAttachments: any WhistleAttachmentsRepository
  private let transfers: any AttachmentTransferRepository
  private let requestNotificationPermission: RequestNotificationPermissionUseCase
  private let clock: any NyxClock
  private let log: NyxLog

  public init(
    messageRepository: any MessageRepository,
    outgoingAttachments: any OutgoingAttachmentRepository,
    whistleAttachments: any WhistleAttachmentsRepository,
    transfers: any AttachmentTransferRepository,
    requestNotificationPermission: RequestNotificationPermissionUseCase,
    clock: any NyxClock = SystemClock()
  ) {
    self.init(
      messageRepository: messageRepository,
      outgoingAttachments: outgoingAttachments,
      whistleAttachments: whistleAttachments,
      transfers: transfers,
      requestNotificationPermission: requestNotificationPermission,
      clock: clock,
      log: NyxLog(.attachments))
  }

  init(
    messageRepository: any MessageRepository,
    outgoingAttachments: any OutgoingAttachmentRepository,
    whistleAttachments: any WhistleAttachmentsRepository,
    transfers: any AttachmentTransferRepository,
    requestNotificationPermission: RequestNotificationPermissionUseCase,
    clock: any NyxClock,
    log: NyxLog
  ) {
    self.messageRepository = messageRepository
    self.outgoingAttachments = outgoingAttachments
    self.whistleAttachments = whistleAttachments
    self.transfers = transfers
    self.requestNotificationPermission = requestNotificationPermission
    self.clock = clock
    self.log = log
  }

  /// - Returns: the message as stored, `SENDING`, or `SCHEDULED` when it has a time.
  /// - Throws: `AppError.validationError` for no item or more than ten, a kind this build does not
  ///   send, a voice note with other items, a voice note that is gone, a caption over its limit, a
  ///   conversation that takes no attachment, or what a whistle thread refuses, with its
  ///   `AttachmentRefusal` (`AttachmentRefusal.of(_:)`), or a view-once message that is not one
  ///   photo or video without a caption in a direct or group chat; nothing is stored then, and a
  ///   voice note stays the composer's. What the repositories throw otherwise.
  public func callAsFunction(_ params: SendAttachmentsParams) async throws -> Message {
    let (conversation, message) = try await checked(params)
    let voiceNote = params.voiceNote
    let whistle = conversation.type == .whistle

    // The rows and the hand-over finish together, whatever becomes of the caller: on a task of
    // their own, which the caller's cancellation does not reach.
    let outgoingAttachments = outgoingAttachments
    let transfers = transfers
    let items = params.items
    let stored = try await Task {
      let names: OutgoingNames = whistle ? .generic : .picked
      let created =
        if let voiceNote {
          try await outgoingAttachments.createVoiceMessage(message, draft: voiceNote)
        } else {
          try await outgoingAttachments.createMessage(message, items: items, names: names)
        }
      try await transfers.enqueueSend(messageId: created.id)
      return created
    }.value

    if !conversation.isNoteToSelf && params.scheduledAt == nil {
      try await requestFirstTransferPermission(requestNotificationPermission, log: log)
    }
    return stored
  }

  /// One share sent to several chats at once: the same items in each, sent now, in chats with
  /// people. Each is checked, then every row of every chat is stored in one transaction before any
  /// message is handed to the transfer layer, so the first preparation of a source finds them all
  /// and gives each a copy of what it read.
  ///
  /// - Returns: the messages as stored, `SENDING`.
  /// - Throws: as `callAsFunction(_:)` does, and over `fieldConversation` for a whistle thread;
  ///   nothing is stored for any chat then.
  public func toSeveral(_ params: [SendAttachmentsParams]) async throws -> [Message] {
    guard let items = params.first?.items,
      params.allSatisfy({
        $0.items == items && $0.voiceNote == nil && $0.scheduledAt == nil && !$0.viewOnce
      })
    else {
      throw AppError.validationError(message: "One share, sent now", field: Self.fieldItems)
    }
    var checks: [(conversation: Conversation, message: Message)] = []
    for one in params { checks.append(try await checked(one)) }
    if checks.contains(where: { $0.conversation.type == .whistle }) {
      throw AppError.validationError(
        message: "A whistle thread takes a share alone", field: Self.fieldConversation)
    }

    let messages = checks.map(\.message)
    let outgoingAttachments = outgoingAttachments
    let transfers = transfers
    let log = log
    let stored = try await Task {
      let created = try await outgoingAttachments.createMessages(
        messages, items: items, names: .picked)
      // The rows are stored: a hand-over that fails leaves them for the transfer layer to find
      // after the next PIN, and fails no chat
      for message in created {
        do {
          try await transfers.enqueueSend(messageId: message.id)
        } catch {
          log.warning("A share was not handed over: \(errorTypeName(error))")
        }
      }
      return created
    }.value

    if checks.contains(where: { !$0.conversation.isNoteToSelf }) {
      try await requestFirstTransferPermission(requestNotificationPermission, log: log)
    }
    return stored
  }

  /// A message that passed every check, and its conversation; nothing is stored here.
  private func checked(_ params: SendAttachmentsParams) async throws -> (
    conversation: Conversation, message: Message
  ) {
    let voiceNote = params.voiceNote
    if voiceNote != nil {
      if !params.items.isEmpty {
        throw AppError.validationError(
          message: "A voice note is sent alone", field: Self.fieldVoiceNote)
      }
    } else {
      if !(1...Self.maxItems).contains(params.items.count) {
        throw AppError.validationError(
          message: "An attachment message carries 1 to \(Self.maxItems) items",
          field: Self.fieldItems)
      }
      if params.items.contains(where: { !Self.sendableKinds.contains($0.kind) }) {
        throw AppError.validationError(
          message: "This build sends files, photos, videos and voice notes only",
          field: Self.fieldItems)
      }
      if params.items.contains(where: { $0.sentAsFile && $0.kind != .file }) {
        throw AppError.validationError(
          message: "Only a file is sent as a file", field: Self.fieldItems)
      }
    }
    let caption = params.caption.map { MessageText.withoutNul($0).kotlinTrimmed } ?? ""
    if caption.kotlinLength > AppConstants.Validation.maxMessageLength
      || MessageText.isOverChatBudget(caption)
    {
      throw AppError.validationError(message: "Caption is too long", field: Self.fieldCaption)
    }

    guard let conversation = try await messageRepository.getConversationById(params.conversationId)
    else {
      throw AppError.validationError(
        message: "Conversation not found", field: Self.fieldConversation)
    }
    if conversation.status == .closed {
      throw AppError.validationError(
        message: "This conversation takes no attachments", field: Self.fieldConversation)
    }
    let now = clock.currentTimeMillis
    if let scheduledAt = params.scheduledAt {
      if !ScheduleRules.isAcceptable(at: scheduledAt, now: now) {
        throw AppError.validationError(
          message: "A message is scheduled for a time to come", field: Self.fieldTime)
      }
      if !ScheduleRules.takes(conversation) {
        throw AppError.validationError(
          message: "This conversation takes no scheduled message", field: Self.fieldConversation)
      }
    }
    let whistle = conversation.type == .whistle
    if params.viewOnce { try checkViewOnce(conversation, params, caption: caption) }
    if whistle { try await checkWhistle(conversation, params) }

    let message = Message(
      id: UUID().uuidString.lowercased(),
      conversationId: params.conversationId,
      senderId: params.senderId,
      content: caption,
      // A scheduled message's time stands in for the send's: the bubble sits at the bottom, in the
      // order it will go
      timestamp: params.scheduledAt ?? now,
      status: params.scheduledAt == nil ? .sending : .scheduled,
      type: (voiceNote != nil ? AttachmentKind.voice : params.items[0].kind).messageType,
      viewOnce: params.viewOnce,
      scheduledAt: params.scheduledAt)

    return (conversation, message)
  }

  /// What a view-once message needs: one photo or video, no caption, no voice note, in a direct or
  /// group chat that is not closed.
  ///
  /// - Throws: `AppError.validationError` over `fieldItems`.
  private func checkViewOnce(
    _ conversation: Conversation, _ params: SendAttachmentsParams, caption: String
  ) throws {
    let takesIt =
      params.voiceNote == nil && caption.isEmpty && params.items.count == 1
      && (params.items[0].kind == .image || params.items[0].kind == .video)
      && (conversation.type == .direct || conversation.type == .group)
    if !takesIt {
      throw AppError.validationError(
        message: "View once is one photo or video with no caption in a chat with people",
        field: Self.fieldItems)
    }
  }

  /// What a whistle thread refuses, in this order: a thread that is not active, or
  /// whose record lists no `attachments/1`; a photo sent as a file; an item of a kind the thread
  /// does not receive; an item whose padded size, where it is known now, is over its `max_bytes`.
  ///
  /// - Throws: `AppError.validationError` of the `AttachmentRefusal`.
  private func checkWhistle(_ conversation: Conversation, _ params: SendAttachmentsParams)
    async throws
  {
    if conversation.status != .active { throw AttachmentRefusal.notAccepted.error() }
    let support = try await whistleAttachments.support(conversationId: conversation.id)
    guard case .supported(let receive, _) = support else {
      throw AttachmentRefusal.notAccepted.error()
    }
    if params.items.contains(where: \.sentAsFile) { throw AttachmentRefusal.photoAsFile.error() }
    let voiceNote = params.voiceNote
    let kinds: [AttachmentKind] = voiceNote != nil ? [.voice] : params.items.map(\.kind)
    if kinds.contains(where: { !receive.contains($0) }) {
      throw AttachmentRefusal.kindNotAccepted.error()
    }
    var sized: [(AttachmentKind, Int64)] = []
    if let voiceNote {
      sized = [(.voice, voiceNote.paddedSize)]
    } else {
      for item in params.items {
        if let paddedSize = try await outgoingAttachments.paddedSizeOf(item) {
          sized.append((item.kind, paddedSize))
        }
      }
    }
    if sized.contains(where: { !support.accepts($0.0, paddedSize: $0.1) }) {
      throw AttachmentRefusal.tooLarge.error()
    }
  }
}
