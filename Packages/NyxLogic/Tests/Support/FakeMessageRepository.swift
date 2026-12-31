import NyxDomain
import NyxProtocol
import os

/// An in-memory `MessageRepository` for tests: every call is recorded in `calls`, and each answers
/// with its stub in `Stubs`, which a test replaces through `stub(_:)`.
///
/// An unstubbed lookup finds nothing, an unstubbed write succeeds and an unstubbed stream ends
/// without an element: Mockito's defaults, without its nulls where Swift has no optional.
public final class FakeMessageRepository: MessageRepository {
  /// One call to the repository, with its arguments.
  public enum Call: Hashable, Sendable {
    case getConversations
    case getConversationsIncludingHidden
    case getHiddenConversations
    case getMessageWindow(conversationId: String, limit: Int)
    case getMessageHoldingAttachment(conversationId: String, attachmentId: String)
    case positionOf(conversationId: String, messageId: String)
    case getUnreadAnchor(conversationId: String, currentUserId: String)
    case resolveQuoted(conversationId: String, refs: Set<MessageRef>)
    case getSearchablePage(
      conversationId: String, afterTimestamp: Int64, afterId: String, limit: Int)
    case getMessage(messageId: String)
    case findMessage(senderDid: String, wireId: String)
    case sendMessage(Message)
    case storeForSending([Message])
    case sendStored(messageId: String)
    case saveIncomingMessage(Message)
    case adoptedTimer(ChatTimer)
    case isTombstoned(senderDid: String, wireId: String)
    case resendMessage(messageId: String, byUser: Bool)
    case flushWhistleQueue(conversationId: String, includeFailed: Bool)
    case flushGroupQueue(groupId: String)
    case flushAwaitingSession(ourDid: String, peerDid: String)
    case resendUndelivered(ourDid: String, peerDid: String, haveUntil: Int64?)
    case pairsAwaitingSession
    case resendToFailedRecipients(messageId: String, byUser: Bool)
    case getFailedMessages
    case failStaleSendingMessages(olderThan: Int64)
    case heldOfflineMessages
    case resendHeld(messageId: String)
    case failHeld(messageId: String)
    case sendDeliveredReceipt(conversationId: String, senderDid: String, ids: [String])
    case markDelivered(messageId: String)
    case markRecipientDelivered(messageId: String, recipientDid: String)
    case deleteMessage(messageId: String)
    case markMessagesAsRead(conversationId: String, messageIds: [String])
    case markConversationAsRead(conversationId: String)
    case markConversationsRead(conversationIds: [String])
    case setConversationsPinned(conversationIds: [String], pinned: Bool)
    case setConversationsMuted(conversationIds: [String], mutedUntil: Int64?)
    case setConversationsArchived(conversationIds: [String], archived: Bool)
    case setConversationsMarkedUnread(conversationIds: [String], unread: Bool)
    case setConversationsHidden(conversationIds: [String], hidden: Bool)
    case searchMessages(query: String)
    case createConversation(Conversation)
    case updateConversationStatus(conversationId: String, status: ConversationStatus)
    case updateConversationStatusWithLock(
      conversationId: String, expectedStatus: ConversationStatus, newStatus: ConversationStatus)
    case getOrCreateNoteToSelf
    case getConversationById(String)
    case findConversationByParticipantDid(String)
    case findPendingDirectConversations(peerDid: String)
    case deleteConversation(String)
    case deleteConversationForEveryone(String)
    case removePendingDirectConversation(String, moveMessagesTo: String)
    case removeEmptyPendingDirect(String)
    case foldDirectConversation(String, into: String)
    case setConversationMuted(conversationId: String, mutedUntil: Int64?)
    case setConversationDraft(conversationId: String, text: String?, replyToId: String?)
    case setConversationBlocked(conversationId: String, blocked: Bool)
    case observeUnreadCount
  }

  /// What each member answers.
  public struct Stubs: Sendable {
    public var getConversations: @Sendable () -> AsyncThrowingStream<[Conversation], any Error> = {
      TestStreams.of()
    }
    public var getConversationsIncludingHidden:
      @Sendable () -> AsyncThrowingStream<[Conversation], any Error> = { TestStreams.of() }
    public var getHiddenConversations:
      @Sendable () -> AsyncThrowingStream<[Conversation], any Error> =
        { TestStreams.of() }
    public var getMessageWindow:
      @Sendable (_ conversationId: String, _ limit: Int) -> AsyncThrowingStream<
        MessageWindow, any Error
      > = { _, _ in TestStreams.of() }
    public var getMessageHoldingAttachment:
      @Sendable (_ conversationId: String, _ attachmentId: String) -> AsyncThrowingStream<
        Message?, any Error
      > = { _, _ in TestStreams.of() }
    public var positionOf:
      @Sendable (_ conversationId: String, _ messageId: String) async throws -> Int? = { _, _ in
        nil
      }
    public var getUnreadAnchor:
      @Sendable (_ conversationId: String, _ currentUserId: String) async throws -> UnreadAnchor? =
        {
          _, _ in nil
        }
    public var resolveQuoted:
      @Sendable (_ conversationId: String, _ refs: Set<MessageRef>) async throws -> [MessageRef:
        String] = { _, _ in [:] }
    public var getSearchablePage:
      @Sendable (
        _ conversationId: String, _ afterTimestamp: Int64, _ afterId: String, _ limit: Int
      ) async throws -> [SearchableMessage] = { _, _, _, _ in [] }
    public var getMessage: @Sendable (_ messageId: String) async throws -> Message? = { _ in nil }
    public var findMessage:
      @Sendable (_ senderDid: String, _ wireId: String) async throws -> Message? = { _, _ in nil }
    public var sendMessage: @Sendable (Message) async throws -> Message = { $0 }
    public var storeForSending: @Sendable ([Message]) async throws -> [Message] = { $0 }
    public var sendStored: @Sendable (_ messageId: String) async throws -> Message? = { _ in nil }
    /// Whether the message was new; unstubbed, it is.
    public var saveIncomingMessage: @Sendable (Message) async throws -> IncomingSave = { _ in
      IncomingSave(stored: true)
    }
    /// Whether a tombstone gates the message; unstubbed, none does.
    public var isTombstoned:
      @Sendable (_ senderDid: String, _ wireId: String) async throws -> Bool =
        { _, _ in false }
    public var resendMessage: @Sendable (_ messageId: String) async throws -> Message? = { _ in
      nil
    }
    public var flushWhistleQueue:
      @Sendable (_ conversationId: String, _ includeFailed: Bool) async throws -> Void = { _, _ in
      }
    public var flushGroupQueue: @Sendable (_ groupId: String) async -> Void = { _ in }
    public var flushAwaitingSession:
      @Sendable (_ ourDid: String, _ peerDid: String) async throws ->
        Void = { _, _ in }
    public var resendUndelivered:
      @Sendable (_ ourDid: String, _ peerDid: String, _ haveUntil: Int64?) async throws -> Void = {
        _, _, _ in
      }
    public var pairsAwaitingSession: @Sendable () async throws -> [RatchetPair] = { [] }
    public var resendToFailedRecipients: @Sendable (_ messageId: String) async throws -> Bool? = {
      _ in nil
    }
    public var getFailedMessages: @Sendable () async throws -> [Message] = { [] }
    public var failStaleSendingMessages: @Sendable (_ olderThan: Int64) async throws -> Int = {
      _ in 0
    }
    public var heldOfflineMessages: @Sendable () async throws -> [Message] = { [] }
    public var resendHeld: @Sendable (_ messageId: String) async throws -> Message? = { _ in nil }
    public var failHeld: @Sendable (_ messageId: String) async throws -> Void = { _ in }
    public var sendDeliveredReceipt:
      @Sendable (_ conversationId: String, _ senderDid: String, _ ids: [String]) async throws ->
        Void = { _, _, _ in }
    public var markDelivered: @Sendable (_ messageId: String) async throws -> Bool = { _ in false }
    public var markRecipientDelivered:
      @Sendable (_ messageId: String, _ recipientDid: String) async throws -> Bool = { _, _ in
        false
      }
    public var deleteMessage: @Sendable (_ messageId: String) async throws -> Void = { _ in }
    public var markMessagesAsRead:
      @Sendable (_ conversationId: String, _ messageIds: [String]) async throws -> Void = { _, _ in
      }
    public var markConversationAsRead: @Sendable (_ conversationId: String) async throws -> Void = {
      _ in
    }
    public var markConversationsRead: @Sendable (_ conversationIds: [String]) async throws -> Void =
      { _ in }
    public var setConversationsPinned:
      @Sendable (_ conversationIds: [String], _ pinned: Bool) async throws -> Void = { _, _ in }
    public var setConversationsMuted:
      @Sendable (_ conversationIds: [String], _ mutedUntil: Int64?) async throws -> Void = {
        _, _ in
      }
    public var setConversationsArchived:
      @Sendable (_ conversationIds: [String], _ archived: Bool) async throws -> Void = { _, _ in }
    public var setConversationsMarkedUnread:
      @Sendable (_ conversationIds: [String], _ unread: Bool) async throws -> Void = { _, _ in }
    public var setConversationsHidden:
      @Sendable (_ conversationIds: [String], _ hidden: Bool) async throws -> Void = { _, _ in }
    public var searchMessages: @Sendable (_ query: String) async throws -> [Message] = { _ in [] }
    public var createConversation: @Sendable (Conversation) async throws -> Conversation = { $0 }
    public var updateConversationStatus:
      @Sendable (_ conversationId: String, _ status: ConversationStatus) async throws -> Void = {
        _, _ in
      }
    public var updateConversationStatusWithLock:
      @Sendable (
        _ conversationId: String, _ expectedStatus: ConversationStatus,
        _ newStatus: ConversationStatus
      ) async throws -> Bool = { _, _, _ in false }
    public var getOrCreateNoteToSelf: @Sendable () async throws -> Conversation = {
      .noteToSelf(id: "note")
    }
    public var getConversationById:
      @Sendable (_ conversationId: String) async throws ->
        Conversation? = { _ in nil }
    public var findConversationByParticipantDid:
      @Sendable (_ participantDid: String) async throws -> Conversation? = { _ in nil }
    public var findPendingDirectConversations:
      @Sendable (_ peerDid: String) async throws -> [Conversation] = { _ in [] }
    public var deleteConversation: @Sendable (_ conversationId: String) async throws -> Void = {
      _ in
    }
    public var removePendingDirectConversation:
      @Sendable (_ conversationId: String, _ moveMessagesTo: String) async throws -> Bool = {
        _, _ in false
      }
    public var removeEmptyPendingDirect: @Sendable (_ conversationId: String) async throws -> Bool =
      { _ in false }
    public var foldDirectConversation:
      @Sendable (_ conversationId: String, _ keptId: String) async throws -> Bool = { _, _ in
        false
      }
    public var setConversationMuted:
      @Sendable (_ conversationId: String, _ mutedUntil: Int64?) async throws -> Void = { _, _ in }
    public var setConversationDraft:
      @Sendable (_ conversationId: String, _ text: String?, _ replyToId: String?) async throws
        -> Void = { _, _, _ in }
    public var setConversationBlocked:
      @Sendable (_ conversationId: String, _ blocked: Bool) async throws -> Void = { _, _ in }
    public var observeUnreadCount: @Sendable () -> AsyncThrowingStream<Int, any Error> = {
      TestStreams.of()
    }

    public init() {}
  }

  private struct State: Sendable {
    var calls: [Call] = []
    var stubs = Stubs()
    var staleChats: (@Sendable (String) async throws -> Bool)?
  }

  private let state = OSAllocatedUnfairLock(initialState: State())

  public init() {}

  /// Every call so far, in the order it was made.
  public var calls: [Call] { state.withLock { $0.calls } }

  /// Which chats the last `failStaleSendingMessages(olderThan:in:)` was for.
  public var staleChats: (@Sendable (String) async throws -> Bool)? {
    state.withLock { $0.staleChats }
  }

  /// Changes the stubs; calls made from then on answer with the new ones.
  public func stub(_ update: (inout Stubs) -> Void) {
    state.withLockUnchecked { update(&$0.stubs) }
  }

  private func record<Stub>(_ call: Call, _ stub: (Stubs) -> Stub) -> Stub {
    state.withLockUnchecked { state in
      state.calls.append(call)
      return stub(state.stubs)
    }
  }

  public func getConversations() -> AsyncThrowingStream<[Conversation], any Error> {
    record(.getConversations, \.getConversations)()
  }

  public func getConversationsIncludingHidden() -> AsyncThrowingStream<[Conversation], any Error> {
    record(.getConversationsIncludingHidden, \.getConversationsIncludingHidden)()
  }

  public func getHiddenConversations() -> AsyncThrowingStream<[Conversation], any Error> {
    record(.getHiddenConversations, \.getHiddenConversations)()
  }

  public func getMessageWindow(conversationId: String, limit: Int) -> AsyncThrowingStream<
    MessageWindow, any Error
  > {
    record(.getMessageWindow(conversationId: conversationId, limit: limit), \.getMessageWindow)(
      conversationId, limit)
  }

  public func getMessageHoldingAttachment(conversationId: String, attachmentId: String)
    -> AsyncThrowingStream<Message?, any Error>
  {
    record(
      .getMessageHoldingAttachment(conversationId: conversationId, attachmentId: attachmentId),
      \.getMessageHoldingAttachment)(conversationId, attachmentId)
  }

  public func positionOf(conversationId: String, messageId: String) async throws -> Int? {
    try await record(
      .positionOf(conversationId: conversationId, messageId: messageId), \.positionOf)(
        conversationId, messageId)
  }

  public func getUnreadAnchor(conversationId: String, currentUserId: String) async throws
    -> UnreadAnchor?
  {
    try await record(
      .getUnreadAnchor(conversationId: conversationId, currentUserId: currentUserId),
      \.getUnreadAnchor)(conversationId, currentUserId)
  }

  public func resolveQuoted(conversationId: String, refs: Set<MessageRef>) async throws
    -> [MessageRef: String]
  {
    try await record(
      .resolveQuoted(conversationId: conversationId, refs: refs), \.resolveQuoted)(
        conversationId, refs)
  }

  public func getSearchablePage(
    conversationId: String, afterTimestamp: Int64, afterId: String, limit: Int
  ) async throws -> [SearchableMessage] {
    try await record(
      .getSearchablePage(
        conversationId: conversationId, afterTimestamp: afterTimestamp, afterId: afterId,
        limit: limit),
      \.getSearchablePage)(conversationId, afterTimestamp, afterId, limit)
  }

  public func getMessage(messageId: String) async throws -> Message? {
    try await record(.getMessage(messageId: messageId), \.getMessage)(messageId)
  }

  public func findMessage(senderDid: String, wireId: String) async throws -> Message? {
    try await record(.findMessage(senderDid: senderDid, wireId: wireId), \.findMessage)(
      senderDid, wireId)
  }

  public func sendMessage(_ message: Message) async throws -> Message {
    try await record(.sendMessage(message), \.sendMessage)(message)
  }

  public func storeForSending(_ messages: [Message]) async throws -> [Message] {
    try await record(.storeForSending(messages), \.storeForSending)(messages)
  }

  @discardableResult
  public func sendStored(messageId: String) async throws -> Message? {
    try await record(.sendStored(messageId: messageId), \.sendStored)(messageId)
  }

  @discardableResult
  public func saveIncomingMessage(_ message: Message) async throws -> IncomingSave {
    try await record(.saveIncomingMessage(message), \.saveIncomingMessage)(message)
  }

  /// Records the message as `saveIncomingMessage(_:)` does, then the timer it carried.
  @discardableResult
  public func saveIncomingMessage(_ message: Message, timer: ChatTimer) async throws
    -> IncomingSave
  {
    let stored = try await record(.saveIncomingMessage(message), \.saveIncomingMessage)(message)
    state.withLockUnchecked { $0.calls.append(.adoptedTimer(timer)) }
    return stored
  }

  public func isTombstoned(senderDid: String, wireId: String) async throws -> Bool {
    try await record(.isTombstoned(senderDid: senderDid, wireId: wireId), \.isTombstoned)(
      senderDid, wireId)
  }

  public func resendMessage(messageId: String, byUser: Bool) async throws -> Message? {
    try await record(.resendMessage(messageId: messageId, byUser: byUser), \.resendMessage)(
      messageId)
  }

  public func flushWhistleQueue(conversationId: String, includeFailed: Bool) async throws {
    try await record(
      .flushWhistleQueue(conversationId: conversationId, includeFailed: includeFailed),
      \.flushWhistleQueue)(conversationId, includeFailed)
  }

  public func flushGroupQueue(groupId: String) async {
    await record(.flushGroupQueue(groupId: groupId), \.flushGroupQueue)(groupId)
  }

  public func flushAwaitingSession(ourDid: String, peerDid: String) async throws {
    try await record(
      .flushAwaitingSession(ourDid: ourDid, peerDid: peerDid), \.flushAwaitingSession)(
        ourDid, peerDid)
  }

  public func resendUndelivered(ourDid: String, peerDid: String, haveUntil: Int64?) async throws {
    try await record(
      .resendUndelivered(ourDid: ourDid, peerDid: peerDid, haveUntil: haveUntil),
      \.resendUndelivered)(ourDid, peerDid, haveUntil)
  }

  public func pairsAwaitingSession() async throws -> [RatchetPair] {
    try await record(.pairsAwaitingSession, \.pairsAwaitingSession)()
  }

  public func resendToFailedRecipients(messageId: String, byUser: Bool) async throws -> Bool? {
    try await record(
      .resendToFailedRecipients(messageId: messageId, byUser: byUser), \.resendToFailedRecipients)(
        messageId)
  }

  public func getFailedMessages() async throws -> [Message] {
    try await record(.getFailedMessages, \.getFailedMessages)()
  }

  public func failStaleSendingMessages(
    olderThan: Int64, in chats: @escaping @Sendable (String) async throws -> Bool
  ) async throws -> Int {
    state.withLock { $0.staleChats = chats }
    return try await record(
      .failStaleSendingMessages(olderThan: olderThan), \.failStaleSendingMessages)(
        olderThan)
  }

  public func heldOfflineMessages() async throws -> [Message] {
    try await record(.heldOfflineMessages, \.heldOfflineMessages)()
  }

  public func resendHeld(messageId: String) async throws -> Message? {
    try await record(.resendHeld(messageId: messageId), \.resendHeld)(messageId)
  }

  public func failHeld(messageId: String) async throws {
    try await record(.failHeld(messageId: messageId), \.failHeld)(messageId)
  }

  public func sendDeliveredReceipt(conversationId: String, senderDid: String, ids: [String])
    async throws
  {
    try await record(
      .sendDeliveredReceipt(conversationId: conversationId, senderDid: senderDid, ids: ids),
      \.sendDeliveredReceipt)(conversationId, senderDid, ids)
  }

  public func markDelivered(messageId: String) async throws -> Bool {
    try await record(.markDelivered(messageId: messageId), \.markDelivered)(messageId)
  }

  public func markRecipientDelivered(messageId: String, recipientDid: String) async throws -> Bool {
    try await record(
      .markRecipientDelivered(messageId: messageId, recipientDid: recipientDid),
      \.markRecipientDelivered)(messageId, recipientDid)
  }

  public func deleteMessage(messageId: String) async throws {
    try await record(.deleteMessage(messageId: messageId), \.deleteMessage)(messageId)
  }

  public func markMessagesAsRead(conversationId: String, messageIds: [String]) async throws {
    try await record(
      .markMessagesAsRead(conversationId: conversationId, messageIds: messageIds),
      \.markMessagesAsRead)(conversationId, messageIds)
  }

  public func markConversationAsRead(conversationId: String) async throws {
    try await record(
      .markConversationAsRead(conversationId: conversationId), \.markConversationAsRead)(
        conversationId)
  }

  public func markConversationsRead(conversationIds: [String]) async throws {
    try await record(
      .markConversationsRead(conversationIds: conversationIds), \.markConversationsRead)(
        conversationIds)
  }

  public func setConversationsPinned(conversationIds: [String], pinned: Bool) async throws {
    try await record(
      .setConversationsPinned(conversationIds: conversationIds, pinned: pinned),
      \.setConversationsPinned)(conversationIds, pinned)
  }

  public func setConversationsMuted(conversationIds: [String], mutedUntil: Int64?) async throws {
    try await record(
      .setConversationsMuted(conversationIds: conversationIds, mutedUntil: mutedUntil),
      \.setConversationsMuted)(conversationIds, mutedUntil)
  }

  public func setConversationsArchived(conversationIds: [String], archived: Bool) async throws {
    try await record(
      .setConversationsArchived(conversationIds: conversationIds, archived: archived),
      \.setConversationsArchived)(conversationIds, archived)
  }

  public func setConversationsMarkedUnread(conversationIds: [String], unread: Bool) async throws {
    try await record(
      .setConversationsMarkedUnread(conversationIds: conversationIds, unread: unread),
      \.setConversationsMarkedUnread)(conversationIds, unread)
  }

  public func setConversationsHidden(conversationIds: [String], hidden: Bool) async throws {
    try await record(
      .setConversationsHidden(conversationIds: conversationIds, hidden: hidden),
      \.setConversationsHidden)(conversationIds, hidden)
  }

  public func searchMessages(query: String) async throws -> [Message] {
    try await record(.searchMessages(query: query), \.searchMessages)(query)
  }

  public func createConversation(_ conversation: Conversation) async throws -> Conversation {
    try await record(.createConversation(conversation), \.createConversation)(conversation)
  }

  public func updateConversationStatus(conversationId: String, status: ConversationStatus)
    async throws
  {
    try await record(
      .updateConversationStatus(conversationId: conversationId, status: status),
      \.updateConversationStatus)(conversationId, status)
  }

  public func updateConversationStatusWithLock(
    conversationId: String,
    expectedStatus: ConversationStatus,
    newStatus: ConversationStatus
  ) async throws -> Bool {
    try await record(
      .updateConversationStatusWithLock(
        conversationId: conversationId, expectedStatus: expectedStatus, newStatus: newStatus),
      \.updateConversationStatusWithLock)(conversationId, expectedStatus, newStatus)
  }

  public func getOrCreateNoteToSelf() async throws -> Conversation {
    try await record(.getOrCreateNoteToSelf, \.getOrCreateNoteToSelf)()
  }

  public func getConversationById(_ conversationId: String) async throws -> Conversation? {
    try await record(.getConversationById(conversationId), \.getConversationById)(conversationId)
  }

  public func findConversationByParticipantDid(_ participantDid: String) async throws
    -> Conversation?
  {
    try await record(
      .findConversationByParticipantDid(participantDid), \.findConversationByParticipantDid)(
        participantDid)
  }

  public func findPendingDirectConversations(peerDid: String) async throws -> [Conversation] {
    try await record(
      .findPendingDirectConversations(peerDid: peerDid), \.findPendingDirectConversations)(peerDid)
  }

  public func deleteConversation(_ conversationId: String, forEveryone: Bool) async throws {
    try await record(
      forEveryone
        ? .deleteConversationForEveryone(conversationId) : .deleteConversation(conversationId),
      \.deleteConversation)(conversationId)
  }

  public func removePendingDirectConversation(_ conversationId: String, moveMessagesTo: String)
    async throws -> Bool
  {
    try await record(
      .removePendingDirectConversation(conversationId, moveMessagesTo: moveMessagesTo),
      \.removePendingDirectConversation)(conversationId, moveMessagesTo)
  }

  public func removeEmptyPendingDirect(_ conversationId: String) async throws -> Bool {
    try await record(.removeEmptyPendingDirect(conversationId), \.removeEmptyPendingDirect)(
      conversationId)
  }

  public func foldDirectConversation(_ conversationId: String, into keptId: String) async throws
    -> Bool
  {
    try await record(
      .foldDirectConversation(conversationId, into: keptId), \.foldDirectConversation)(
        conversationId, keptId)
  }

  public func setConversationMuted(conversationId: String, mutedUntil: Int64?) async throws {
    try await record(
      .setConversationMuted(conversationId: conversationId, mutedUntil: mutedUntil),
      \.setConversationMuted)(conversationId, mutedUntil)
  }

  public func setConversationDraft(conversationId: String, text: String?, replyToId: String?)
    async throws
  {
    try await record(
      .setConversationDraft(conversationId: conversationId, text: text, replyToId: replyToId),
      \.setConversationDraft)(conversationId, text, replyToId)
  }

  public func setConversationBlocked(conversationId: String, blocked: Bool) async throws {
    try await record(
      .setConversationBlocked(conversationId: conversationId, blocked: blocked),
      \.setConversationBlocked)(conversationId, blocked)
  }

  public func observeUnreadCount() -> AsyncThrowingStream<Int, any Error> {
    record(.observeUnreadCount, \.observeUnreadCount)()
  }
}
