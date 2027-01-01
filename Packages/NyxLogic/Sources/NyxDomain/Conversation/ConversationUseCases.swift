import NyxFoundation

/// Creates a new conversation.
public struct CreateConversationUseCase: Sendable {
  private let messageRepository: any MessageRepository

  public init(messageRepository: any MessageRepository) {
    self.messageRepository = messageRepository
  }

  /// The conversation the repository created, or the error it failed with.
  ///
  /// - Throws: `CancellationError` only: the caller's task is gone, and reporting a failure would
  ///   let it carry on as if it were not.
  public func callAsFunction(_ conversation: Conversation) async throws
    -> Swift.Result<Conversation, any Error>
  {
    do {
      return .success(try await messageRepository.createConversation(conversation))
    } catch let cancellation as CancellationError {
      throw cancellation
    } catch {
      return .failure(error)
    }
  }
}

/// Resolves the direct conversation belonging to a contact, so a tap on a recent-contact chip or a
/// people-search result can open the chat.
///
/// Both lists are derived from existing direct conversations, so a hit is the normal case. Nil
/// means the conversation went away between the list being built and the tap landing; the caller
/// treats that as "nothing to open", not as an error.
public struct GetConversationForContactUseCase: UseCase {
  private let messageRepository: any MessageRepository

  public init(messageRepository: any MessageRepository) {
    self.messageRepository = messageRepository
  }

  /// The conversation `contactUserId` participates in; nil for a blank id, without a lookup, and
  /// for a lookup that failed.
  ///
  /// - Throws: `CancellationError` only.
  public func callAsFunction(_ contactUserId: String) async throws -> Conversation? {
    if contactUserId.isBlank { return nil }

    do {
      return try await messageRepository.findConversationByParticipantDid(contactUserId)
    } catch let cancellation as CancellationError {
      throw cancellation
    } catch {
      return nil
    }
  }
}

/// The app-wide unread message count shown on the Chats tab badge: nyx-android's
/// `ObserveUnreadCountUseCase`.
///
/// Counts only ACTIVE conversations (a PENDING invitation is not a chat yet) and skips muted ones,
/// so muting a noisy group actually quiets the badge.
public struct ObserveUnreadCountUseCase: NoParamsSyncUseCase {
  private let messageRepository: any MessageRepository

  public init(messageRepository: any MessageRepository) {
    self.messageRepository = messageRepository
  }

  public func callAsFunction() -> AsyncThrowingStream<Int, any Error> {
    messageRepository.observeUnreadCount()
  }
}

/// The list actions that change several conversations at once: pin, mute, archive, mark read or
/// unread, hide or reveal. Each call is one transaction over every id, so a list never shows half a bulk
/// action. Mute also re-advertises each conversation's DID, as a single mute does
/// (`SetConversationMutedUseCase`). Nyx-android's `ChangeConversationsUseCase`.
public struct ChangeConversationsUseCase: Sendable {
  private let messageRepository: any MessageRepository
  private let clock: any NyxClock

  public init(messageRepository: any MessageRepository, clock: any NyxClock = SystemClock()) {
    self.messageRepository = messageRepository
    self.clock = clock
  }

  public func pin(_ conversationIds: [String], pinned: Bool) async throws {
    try await messageRepository.setConversationsPinned(
      conversationIds: conversationIds, pinned: pinned)
  }

  /// Mutes `conversationIds` for `duration` from now, or unmutes them when it is nil.
  public func mute(_ conversationIds: [String], for duration: MuteDuration?) async throws {
    try await messageRepository.setConversationsMuted(
      conversationIds: conversationIds,
      mutedUntil: duration?.until(from: clock.currentTimeMillis))
  }

  /// Archives or unarchives `conversationIds`; archiving also unpins them.
  public func archive(_ conversationIds: [String], archived: Bool) async throws {
    try await messageRepository.setConversationsArchived(
      conversationIds: conversationIds, archived: archived)
  }

  public func markRead(_ conversationIds: [String]) async throws {
    try await messageRepository.markConversationsRead(conversationIds: conversationIds)
  }

  public func markUnread(_ conversationIds: [String], unread: Bool) async throws {
    try await messageRepository.setConversationsMarkedUnread(
      conversationIds: conversationIds, unread: unread)
  }

  public func hide(_ conversationIds: [String], hidden: Bool) async throws {
    try await messageRepository.setConversationsHidden(
      conversationIds: conversationIds, hidden: hidden)
  }
}

/// Mutes or unmutes a conversation.
///
/// Muting is a notification preference: messages still arrive and still increment the
/// conversation's own unread counter, they are just left out of the app-wide unread badge. On a
/// connection that lists `push/1`, the repository also re-advertises our DID in the conversation
/// without the `message` wake type while it is muted (`docs/protocols/push.md`, "Advertise
/// attributes and hints").
public struct SetConversationMutedUseCase: UseCase {
  /// The outcome of the update. `error`'s `errorType` names the failure for the log: the failure's
  /// type (`BlankConversationId` for a blank id), never its text, which can quote ids or DIDs. The
  /// UI renders its own localized copy.
  public enum Result: Sendable, Hashable {
    case success(muted: Bool)
    case error(errorType: String)
  }

  private static let blankConversationId = "BlankConversationId"

  private let messageRepository: any MessageRepository
  private let clock: any NyxClock

  public init(messageRepository: any MessageRepository, clock: any NyxClock = SystemClock()) {
    self.messageRepository = messageRepository
    self.clock = clock
  }

  /// Mutes the conversation for `duration` from now, or unmutes it when `duration` is nil.
  ///
  /// - Throws: `CancellationError` only.
  public func callAsFunction(conversationId: String, duration: MuteDuration?) async throws
    -> Result
  {
    if conversationId.isBlank {
      return .error(errorType: Self.blankConversationId)
    }

    do {
      try await messageRepository.setConversationMuted(
        conversationId: conversationId, mutedUntil: duration?.until(from: clock.currentTimeMillis))
      return .success(muted: duration != nil)
    } catch let cancellation as CancellationError {
      throw cancellation
    } catch {
      return .error(errorType: errorTypeName(error))
    }
  }

  /// The conversation and the mute state to write, as one value for the view models, which take
  /// the use case as `any UseCase`; Android passes the two as arguments.
  public struct Params: Sendable, Hashable {
    public var conversationId: String
    public var duration: MuteDuration?

    public init(conversationId: String, duration: MuteDuration?) {
      self.conversationId = conversationId
      self.duration = duration
    }
  }

  /// `callAsFunction(conversationId:duration:)` with the two in `params`.
  ///
  /// - Throws: `CancellationError` only.
  public func callAsFunction(_ params: Params) async throws -> Result {
    try await callAsFunction(conversationId: params.conversationId, duration: params.duration)
  }
}

/// Keeps what is left in a chat's composer, or removes it: the draft the chat opens with and the
/// chat list previews.
public struct SetConversationDraftUseCase: Sendable {
  private let messageRepository: any MessageRepository

  public init(messageRepository: any MessageRepository) {
    self.messageRepository = messageRepository
  }

  public func callAsFunction(conversationId: String, text: String?, replyToId: String?)
    async throws
  {
    try await messageRepository.setConversationDraft(
      conversationId: conversationId, text: text, replyToId: replyToId)
  }
}

/// Blocks or unblocks the contact of a direct conversation. The error carries the failure's type
/// only, as `SetConversationMutedUseCase`'s does.
public struct SetConversationBlockedUseCase: Sendable {
  public enum Result: Sendable, Hashable {
    case success
    case error(errorType: String)
  }

  private let messageRepository: any MessageRepository
  private let owePeerProfile: OwePeerProfileUseCase?

  /// Unblocked, `owePeerProfile` owes our name to the contact again, since nothing was sent to a
  /// blocked chat; nil sends none.
  public init(
    messageRepository: any MessageRepository, owePeerProfile: OwePeerProfileUseCase? = nil
  ) {
    self.messageRepository = messageRepository
    self.owePeerProfile = owePeerProfile
  }

  /// - Throws: `CancellationError` only.
  public func callAsFunction(conversationId: String, blocked: Bool) async throws -> Result {
    if conversationId.isBlank { return .error(errorType: "BlankConversationId") }
    do {
      try await messageRepository.setConversationBlocked(
        conversationId: conversationId, blocked: blocked)
      if !blocked { await owePeerProfile?(conversationId, handshake: false) }
      return .success
    } catch let cancellation as CancellationError {
      throw cancellation
    } catch {
      return .error(errorType: errorTypeName(error))
    }
  }
}

/// Deletes a conversation and its local history.
///
/// No protocol message goes to the other participants of a chat unless the delete is for everyone
/// (`Params.forEveryone`), so they keep their copy of it. An ACTIVE group we are in is left first
/// (`docs/protocols/groups.md`, "Leaving and removal"), with the same leave the chat offers: its
/// members are told through the leave outbox, which outlives the delete, so the group stops sending
/// to us instead of sending to a DID nothing reads. A group that cannot be left stays as it is,
/// history included. A CLOSED group is deleted as any other conversation. The repository tells the
/// mediator, on a connection that lists `push/1`, that our DID in the conversation wakes nothing
/// any more.
///
/// ## For everyone
/// Offered where `DeleteReach.isOffered(for:)` says so, and a request, never a promise:
/// - an ACTIVE direct chat queues one `chat-delete` for its peer in the delete's own transaction,
///   and the control outbox sends it from a task of its own;
/// - an ACTIVE group is left with `"erase": true`, which asks the members to delete our messages;
/// - a PENDING or ACTIVE whistle first asks its organisation to erase the thread, synchronously.
///   When the organisation cannot be reached nothing is deleted, here or there, and the result is
///   `Result.unreachable`: the person is asked again, or deletes on this phone only.
///
/// Our own blobs of the conversation are asked to be dropped on the mediator in each case.
public struct DeleteConversationUseCase: UseCase {
  /// The outcome of the delete. `error`'s `errorType` names the failure for the log: the failure's
  /// type (`BlankConversationId` for a blank id, a refused leave's name such as `NotActiveGroup`),
  /// never its text, which can quote ids or DIDs. The UI renders its own localized copy.
  public enum Result: Sendable, Hashable {
    case success
    case error(errorType: String)
    /// A delete for everyone of a whistle that its organisation could not be asked about: nothing
    /// was deleted.
    case unreachable
    /// A linked device, a group the account administers: only the main device leaves it, so
    /// nothing was sent or deleted.
    case adminOnMainDevice
  }

  /// The conversation to delete, and whether the other side is asked to delete it too.
  public struct Params: Sendable, Hashable {
    public var conversationId: String
    public var forEveryone: Bool
    /// Who takes over a group we are the admin of, as the person picked; nil where nobody was
    /// asked.
    public var successor: String?

    public init(conversationId: String, forEveryone: Bool = false, successor: String? = nil) {
      self.conversationId = conversationId
      self.forEveryone = forEveryone
      self.successor = successor
    }
  }

  private static let blankConversationId = "BlankConversationId"

  private let messageRepository: any MessageRepository
  private let groupRepository: any GroupRepository
  private let whistleRepository: any WhistleRepository
  private let messageDeletion: any MessageDeletionRepository
  private let flush: FlushControlOutboxUseCase
  private let setups: any ChatSetupDirectory

  public init(
    messageRepository: any MessageRepository, groupRepository: any GroupRepository,
    whistleRepository: any WhistleRepository, messageDeletion: any MessageDeletionRepository,
    flush: FlushControlOutboxUseCase, setups: any ChatSetupDirectory
  ) {
    self.setups = setups
    self.messageRepository = messageRepository
    self.groupRepository = groupRepository
    self.whistleRepository = whistleRepository
    self.messageDeletion = messageDeletion
    self.flush = flush
  }

  /// `callAsFunction(_:)` of `Params(conversationId:forEveryone:)`.
  ///
  /// - Throws: `CancellationError` only.
  public func callAsFunction(_ conversationId: String, forEveryone: Bool = false) async throws
    -> Result
  {
    try await callAsFunction(Params(conversationId: conversationId, forEveryone: forEveryone))
  }

  /// - Throws: `CancellationError` only.
  public func callAsFunction(_ params: Params) async throws -> Result {
    let conversationId = params.conversationId
    if conversationId.isBlank {
      return .error(errorType: Self.blankConversationId)
    }

    do {
      // In a chat that is not set up on this device nothing reaches the other side, a leave
      // included: the copy here is all there is to delete
      let unready = await setups.isNotReady(conversationId)
      if params.forEveryone, !unready,
        let conversation = try await messageRepository.getConversationById(
          conversationId), DeleteReach.isOffered(for: conversation)
      {
        // A task of its own, which leaving the screen does not cancel between the frame that
        // asks the other side and the delete here
        let successor = params.successor
        return try await Task {
          try await deleteForEveryone(conversation, successor: successor)
        }.value
      }
      if !unready, try await isActiveGroupOfOurs(conversationId) {
        let heir = try await heir(of: conversationId, chosen: params.successor)
        let left = await groupRepository.leaveGroup(groupId: conversationId, successor: heir)
        // A leave that failed may still have committed before its delivery failed; only a group
        // we are still in keeps its history.
        if case .error(let failure) = left, try await isActiveGroupOfOurs(conversationId) {
          return notLeft(failure)
        }
      }
      try await messageRepository.deleteConversation(conversationId)
      return .success
    } catch let cancellation as CancellationError {
      throw cancellation
    } catch {
      return .error(errorType: errorTypeName(error))
    }
  }

  /// Who takes `groupId` over as we leave it: `chosen`, or, where nobody was asked, as with
  /// several chats at once, the member who has been in it the longest of those who can. Nil where
  /// we hand nothing on or nobody can.
  private func heir(of groupId: String, chosen: String?) async throws -> String? {
    if let chosen { return chosen }
    for try await admin in groupRepository.observeGroupAdmin(groupId: groupId) {
      return admin.isUs && admin.onMainDevice ? admin.successors.first : nil
    }
    return nil
  }

  /// What a delete comes to when the leave it starts with failed, and we are still in the group.
  private func notLeft(_ failure: AppError) -> Result {
    if failure.cause as? GroupFailure == .adminOnMainDevice { return .adminOnMainDevice }
    return .error(errorType: errorTypeName(failure))
  }

  private func deleteForEveryone(_ conversation: Conversation, successor: String?) async throws
    -> Result
  {
    let id = conversation.id
    // Read before the rows go: the blobs of our own messages
    let leftovers = try await messageDeletion.leftoversOf(conversationId: id)
    switch conversation.type {
    case .whistle:
      if case .error = await whistleRepository.eraseAtOrganisation(conversationId: id) {
        return .unreachable
      }
      // The blobs go on the whistle's own lane, which the delete ends, so they go first. The
      // organisation has answered, so success is the local delete's: awaited here, in the task
      // of its own that `callAsFunction` made, and a failure of it is the use case's
      await messageDeletion.clearLeftovers(conversationId: id, leftovers: leftovers)
      try await messageRepository.deleteConversation(id)
    case .group:
      if try await isActiveGroupOfOurs(id) {
        let heir = try await heir(of: id, chosen: successor)
        let left = await groupRepository.leaveGroup(groupId: id, eraseMine: true, successor: heir)
        if case .error(let failure) = left, try await isActiveGroupOfOurs(id) {
          return notLeft(failure)
        }
      }
      try await delete(id, leftovers: leftovers) {
        try await messageRepository.deleteConversation(id)
      }
    case .direct:
      // Read before the chat goes: what it owes is named by our DID in it
      let ourDid = conversation.participants.first(where: \.isCurrentUser)?.userId
      try await delete(id, leftovers: leftovers) {
        try await messageRepository.deleteConversation(id, forEveryone: true)
      }
      // Leaving the screen right after the tap must not cancel the send
      Task { [flush] in
        if let ourDid {
          _ = try? await flush(actedIn: ourDid)
        } else {
          _ = try? await flush()
        }
      }
    case .noteToSelf:
      break
    }
    return .success
  }

  /// Runs `delete` of the chat `id` and drops what it leaves behind: behind it, so that the rows
  /// and what they queue are stored before anything waits for a link, or ahead of it when the
  /// blobs are of an account that ends with the chat, a whistle's. A mailbox's blobs are asked of
  /// it by its DID, which the leftovers keep.
  private func delete(
    _ id: String, leftovers: ConversationLeftovers, _ delete: () async throws -> Void
  ) async throws {
    if leftovers.ownLane && leftovers.mailbox == nil {
      await messageDeletion.clearLeftovers(conversationId: id, leftovers: leftovers)
      try await delete()
      return
    }
    try await delete()
    Task { [messageDeletion] in
      await messageDeletion.clearLeftovers(conversationId: id, leftovers: leftovers)
    }
  }

  /// An ACTIVE group conversation we hold our own member record for.
  private func isActiveGroupOfOurs(_ conversationId: String) async throws -> Bool {
    guard let conversation = try await messageRepository.getConversationById(conversationId)
    else { return false }
    guard conversation.type == .group, conversation.status == .active else { return false }
    return try await groupRepository.getOurGroupDid(groupId: conversationId) != nil
  }
}

/// Resolves the note to self for the row that opens it, creating it the first time: nyx-android's
/// `OpenNoteToSelfUseCase`.
///
/// The chat list and the new-chat sheet offer the row before the conversation exists, so the tap
/// is what creates it. It does no navigation and sends nothing. A failure to read or write the
/// database propagates, so the caller does not open a chat that is not there.
public struct OpenNoteToSelfUseCase: Sendable {
  private let messageRepository: any MessageRepository

  public init(messageRepository: any MessageRepository) {
    self.messageRepository = messageRepository
  }

  public func callAsFunction() async throws -> Conversation {
    try await messageRepository.getOrCreateNoteToSelf()
  }
}
