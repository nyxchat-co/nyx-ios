import NyxFoundation
import NyxProtocol

/// The parameters of `ShareToChatsUseCase`.
///
/// Its description leaves out the text and the ids: the user's own words and chats.
public struct ShareToChatsParams: Sendable, CustomStringConvertible, CustomDebugStringConvertible {
  /// The share as the picker shows it.
  public var content: SharedContent
  /// The text that goes with it, as the user left the field.
  public var text: String
  /// The chats it goes to.
  public var targetConversationIds: [String]

  public init(content: SharedContent, text: String, targetConversationIds: [String]) {
    self.content = content
    self.text = text
    self.targetConversationIds = targetConversationIds
  }

  public var description: String {
    "ShareToChatsParams(content=\(content), targets=\(targetConversationIds.count))"
  }

  public var debugDescription: String { description }
}

/// How a share went to several chats.
public struct ShareToChatsResult: Sendable, Hashable, CustomStringConvertible,
  CustomDebugStringConvertible
{
  /// The chats it is being sent to.
  public var targets: [String]
  /// The picked chats that no longer take it.
  public var refusedTargets: [String]

  public init(targets: [String], refusedTargets: [String]) {
    self.targets = targets
    self.refusedTargets = refusedTargets
  }

  public var description: String {
    "ShareToChatsResult(targets=\(targets.count), refused=\(refusedTargets.count))"
  }

  public var debugDescription: String { description }
}

/// Sends a share to several chats without opening one (`docs/protocols/attachments.md`, "On the
/// device"): nyx-android's `ShareToChatsUseCase`. Each chat gets one message of its own, as its
/// composer would have made it: the items with the text as their caption, or the text alone. The
/// messages of all the chats are stored in one step before the first is sent
/// (`SendAttachmentsUseCase.toSeveral`, `MessageRepository.storeForSending`), so a closed or locked
/// app loses none of them, and each item is prepared once while every chat gets a file and a key of
/// its own. The chats and their number are those a forward takes (`ForwardRules`); no link preview
/// is fetched. The chats are told of first (`spread`), so that at Maximum their mailboxes are
/// written one after a gap of the other.
///
/// Everything is checked before anything is sent, and a refusal is an `AppError.validationError`
/// whose `field` says what was refused; after one, or after a failure to read or to store, the
/// share still waits in `PendingShareStore`. It is taken from there only when the sends start, so it
/// is sent once. They run on tasks of their own, so they finish whatever becomes of the picker: a
/// message that fails after it was stored stays in its chat to be sent again.
public struct ShareToChatsUseCase: UseCase {
  /// `field` of a refusal over the chats: none that takes the share, or more than
  /// `ForwardRules.maxTargets`.
  public static let fieldTargets = "targets"
  /// `field` of a refusal over the text: over the caption's or the chat's limit.
  public static let fieldText = "text"
  /// `field` of a refusal over an item that cannot be sent, or a share with nothing left in it.
  public static let fieldItems = "items"
  /// `field` of a refusal over an item over the largest size.
  public static let fieldTooLarge = "tooLarge"
  /// `field` of a refusal over a video that is too long.
  public static let fieldTooLong = "tooLong"

  private let messageRepository: any MessageRepository
  private let groupRepository: any GroupRepository
  private let classifyPicked: ClassifyPickedAttachmentsUseCase
  private let sendAttachments: SendAttachmentsUseCase
  private let pendingShare: PendingShareStore
  private let clock: any NyxClock
  private let spread: @Sendable ([String]) async -> Void
  private let log: NyxLog

  public init(
    messageRepository: any MessageRepository,
    groupRepository: any GroupRepository,
    classifyPicked: ClassifyPickedAttachmentsUseCase,
    sendAttachments: SendAttachmentsUseCase,
    pendingShare: PendingShareStore,
    clock: any NyxClock = SystemClock(),
    spread: @escaping @Sendable ([String]) async -> Void = { _ in }
  ) {
    self.messageRepository = messageRepository
    self.groupRepository = groupRepository
    self.classifyPicked = classifyPicked
    self.sendAttachments = sendAttachments
    self.pendingShare = pendingShare
    self.clock = clock
    self.spread = spread
    self.log = NyxLog(.chat)
  }

  /// - Returns: the chats it goes to, or nil when the share no longer waits (it was sent, replaced
  ///   or dropped): nothing was sent then.
  public func callAsFunction(_ params: ShareToChatsParams) async throws -> ShareToChatsResult? {
    var known: Set<CodeUnitKey> = []
    let targetIds = params.targetConversationIds.filter { known.insert(CodeUnitKey($0)).inserted }
    if !(1...ForwardRules.maxTargets).contains(targetIds.count) { try refuse(Self.fieldTargets) }
    var targets: [(conversationId: String, ourDid: String)] = []
    for id in targetIds {
      guard let conversation = try await messageRepository.getConversationById(id),
        ForwardRules.acceptsForward(conversation),
        let ourDid = try await groupRepository.sendingDid(in: conversation)
      else { continue }
      targets.append((conversation.id, ourDid))
    }
    if targets.isEmpty { try refuse(Self.fieldTargets) }

    let items = try await itemsOf(params.content)
    let text = MessageText.withoutNul(params.text).kotlinTrimmed
    if items.isEmpty && !MessageText.hasText(text) { try refuse(Self.fieldItems) }
    if MessageText.isOverChatBudget(text)
      || (!items.isEmpty && text.kotlinLength > AppConstants.Validation.maxMessageLength)
    {
      try refuse(Self.fieldText)
    }

    // Told before any of it is stored: at Maximum their mailboxes then take turns
    await spread(targets.map(\.conversationId))
    // Nothing suspends between taking the share and starting its sends, so no lock or cancel can
    // lose it
    guard let ticket = pendingShare.take(params.content) else { return nil }
    let chosen = targets
    // On a task of its own and awaited: the caller hears whether every chat's message was stored,
    // and leaving changes nothing
    try await Task {
      // To several chats, their attachments take turns where an account is held
      try await SendsInTurn.$active.withValue(chosen.count > 1) {
        do {
          if items.isEmpty {
            try await sendText(chosen, text)
          } else {
            let caption = MessageText.hasText(text) ? text : nil
            _ = try await sendAttachments.toSeveral(
              chosen.map {
                SendAttachmentsParams(
                  conversationId: $0.conversationId, senderId: $0.ourDid, caption: caption,
                  items: items)
              })
          }
        } catch {
          // Nothing was stored: the share waits again
          pendingShare.putBack(params.content, ticket: ticket)
          throw error
        }
      }
    }.value
    let sentTo = chosen.map(\.conversationId)
    let sent = Set(sentTo.map { CodeUnitKey($0) })
    return ShareToChatsResult(
      targets: sentTo, refusedTargets: targetIds.filter { !sent.contains(CodeUnitKey($0)) })
  }

  /// What the composer of one chat would hold for `content`; all of it, or a refusal.
  private func itemsOf(_ content: SharedContent) async throws -> [OutgoingAttachment] {
    var picks: [ClassifiedPicks] = []
    for (uris, fromPhotoPicker) in [(content.media, true), (content.documents, false)]
    where !uris.isEmpty {
      picks.append(
        try await classifyPicked(
          ClassifyPickedAttachmentsParams(uris: uris, fromPhotoPicker: fromPhotoPicker)))
    }
    if picks.contains(where: { !$0.tooLarge.isEmpty }) { try refuse(Self.fieldTooLarge) }
    if picks.contains(where: { !$0.tooLong.isEmpty }) { try refuse(Self.fieldTooLong) }
    let items = picks.flatMap { $0.items.map(\.item) }
    if items.count < content.media.count + content.documents.count { try refuse(Self.fieldItems) }
    return items
  }

  /// Stores `text` as a message of every chat of `targets`, then sends each on its own, so a chat
  /// that waits holds up no other.
  private func sendText(_ targets: [(conversationId: String, ourDid: String)], _ text: String)
    async throws
  {
    let stored = try await messageRepository.storeForSending(
      targets.map {
        Message.createTextMessage(
          conversationId: $0.conversationId, senderId: $0.ourDid, content: text, clock: clock)
      })
    Task {
      for message in stored { Task { await send(message.id) } }
    }
  }

  private func send(_ messageId: String) async {
    do {
      try await messageRepository.sendStored(messageId: messageId)
    } catch {
      // The row stays, to be sent again
      log.warning("A share was not sent: \(errorTypeName(error))")
    }
  }

  private func refuse(_ field: String) throws -> Never {
    throw AppError.validationError(message: "The share cannot be sent", field: field)
  }
}
