import NyxFoundation
import os

/// The recent contacts the search screen shows, most recently contacted first: nyx-android's
/// `GetRecentContactsUseCase`.
public struct GetRecentContactsUseCase: NoParamsUseCase {
  private let recentContactsRepository: any RecentContactsRepository

  public init(recentContactsRepository: any RecentContactsRepository) {
    self.recentContactsRepository = recentContactsRepository
  }

  /// The repository's stream of at most 10 recent contacts.
  public func callAsFunction() -> AsyncThrowingStream<[RecentContact], any Error> {
    recentContactsRepository.getRecentContacts(limit: 10)
  }
}

/// Searches people by name or username, for the search screen's "People" filter: nyx-android's
/// `SearchPeopleUseCase`.
public struct SearchPeopleUseCase: UseCase {
  /// The parameters of a people search.
  public struct Params: Sendable, Hashable {
    public var query: String

    public init(query: String) {
      self.query = query
    }
  }

  private let recentContactsRepository: any RecentContactsRepository

  public init(recentContactsRepository: any RecentContactsRepository) {
    self.recentContactsRepository = recentContactsRepository
  }

  /// The repository's stream of at most 20 people matching `params.query`.
  public func callAsFunction(_ params: Params) -> AsyncThrowingStream<[RecentContact], any Error> {
    recentContactsRepository.searchPeople(query: params.query, limit: 20)
  }
}

/// Searches every message across conversations, with each match's conversation for context.
///
/// 1. Searches message content in the database.
/// 2. Adds each match's conversation and sender.
/// 3. Keeps the conversation type asked for, if any; a direct search also covers the note to self,
///    whose messages are ordinary ones that nothing was sent for. An unscoped search leaves
///    whistles out, and no search finds a hidden conversation.
/// 4. Sorts the results most recent first.
/// 5. Flags our own messages through the conversation's current-user participant.
/// 6. Fails the stream when the search itself fails, so a screen can tell an error from "no
///    results".
/// 7. Names a group message from a member who left by their member row, since they are no longer
///    one of the conversation's participants.
public struct SearchMessagesUseCase: UseCase {
  /// The parameters of a message search.
  public struct Params: Sendable, Hashable {
    public var query: String
    /// The type of conversation to search in; nil searches all but whistles.
    public var conversationType: ConversationType?

    public init(query: String, conversationType: ConversationType? = nil) {
      self.query = query
      self.conversationType = conversationType
    }
  }

  /// `getLeftMemberNames()` ended without a value: Kotlin's `NoSuchElementException` from
  /// `Flow.first()`.
  struct NoLeftMemberNames: Error {}

  private let messageRepository: any MessageRepository
  private let groupRepository: any GroupRepository
  private let log: NyxLog

  public init(messageRepository: any MessageRepository, groupRepository: any GroupRepository) {
    self.init(
      messageRepository: messageRepository, groupRepository: groupRepository, log: NyxLog(.chat))
  }

  init(messageRepository: any MessageRepository, groupRepository: any GroupRepository, log: NyxLog)
  {
    self.messageRepository = messageRepository
    self.groupRepository = groupRepository
    self.log = log
  }

  /// One list of the messages matching `params.query`, trimmed, as the search runs when the stream
  /// is read: empty for a blank query or one shorter than two UTF-16 code units, without a search.
  ///
  /// A reader that is cancelled while the search runs ends the stream with no list: closing the
  /// screen cancels the search, and that is not a failed search.
  ///
  /// - Throws: whatever stopped the search. It is not an empty list: "no results" is an answer, and
  ///   a failed search has none.
  public func callAsFunction(_ params: Params) -> AsyncThrowingStream<
    [MessageSearchResult], any Error
  > {
    let emitted = OSAllocatedUnfairLock(initialState: false)
    return AsyncThrowingStream(unfolding: {
      let first = emitted.withLock { done in
        defer { done = true }
        return !done
      }
      guard first else { return nil }
      return try await results(for: params)
    })
  }

  /// The one list the stream for `params` emits, or nil when the search was cancelled.
  private func results(for params: Params) async throws -> [MessageSearchResult]? {
    let query = params.query.kotlinTrimmed

    if query.isBlank || query.kotlinLength < 2 {
      return []
    }

    do {
      return try await search(query, conversationType: params.conversationType)
    } catch is CancellationError {
      return nil
    } catch {
      log.error("Error searching messages: \(errorTypeName(error))")
      throw error
    }
  }

  private func search(_ query: String, conversationType: ConversationType?) async throws
    -> [MessageSearchResult]
  {
    let matchingMessages = try await messageRepository.searchMessages(query: query)

    if matchingMessages.isEmpty {
      return []
    }

    let conversationIds = distinctTexts(matchingMessages.map(\.conversationId))

    // The conversation of each match, for context.
    var conversationsMap: [CodeUnitKey: Conversation] = [:]
    for conversationId in conversationIds {
      if let conversation = try await messageRepository.getConversationById(conversationId) {
        conversationsMap[CodeUnitKey(conversationId)] = conversation
      }
    }

    // The names of the members who left each group, read only when a group is among the matches,
    // and what the user calls the members they know.
    let leftMemberNames: [String: [String: String]]
    let memberNicknames: [String: String]
    if conversationsMap.values.contains(where: { $0.type == .group }) {
      leftMemberNames = try await firstLeftMemberNames()
      memberNicknames = try await groupRepository.getMemberNicknames()
    } else {
      leftMemberNames = [:]
      memberNicknames = [:]
    }

    let results = matchingMessages.compactMap { message -> MessageSearchResult? in
      guard let conversation = conversationsMap[CodeUnitKey(message.conversationId)] else {
        return nil
      }

      // A hidden conversation's messages never surface: the conversation is resolved by id, which
      // finds hidden rows too, so the flag is checked here for every filter.
      if conversation.isHidden {
        return nil
      }

      if let conversationType, !Self.matches(conversation.type, scope: conversationType) {
        return nil
      }

      // Whistles never surface in an unscoped search. This search is reached from the Chats tab,
      // and its results carry the message text and the organisation's name, so an untargeted
      // query typed anywhere in the app would otherwise put the contents of a report on screen
      // next to ordinary chat results. A caller that explicitly asks for WHISTLE still gets them.
      if conversationType == nil, conversation.type == .whistle {
        return nil
      }

      // The user's name for the sender, then theirs from the participants, then from the members
      // who left a group.
      let sender = conversation.participants.first { $0.userId.isSameText(as: message.senderId) }
      let leftMemberName = value(in: leftMemberNames, forText: conversation.id)
        .flatMap { value(in: $0, forText: message.senderId) }
        .flatMap { $0.isBlank ? nil : $0 }
      let nickname = memberNicknames[message.senderId] ?? conversation.nicknameOf(message.senderId)
      let senderName = nickname ?? sender?.displayName ?? leftMemberName ?? "Unknown"

      return MessageSearchResult(
        messageId: message.id,
        conversationId: message.conversationId,
        conversationName: conversation.displayName,
        conversationAvatarUrl: conversation.avatarUrl,
        conversationType: conversation.type,
        senderName: senderName,
        senderId: message.senderId,
        messageContent: message.content,
        timestamp: message.timestamp,
        // Our own participant carries the DID we use in this conversation, which is what
        // senderId holds for messages we sent.
        isFromCurrentUser: sender?.isCurrentUser == true,
        conversationPicture: conversation.pictureRef)
    }
    return results.stableSorted { $0.timestamp > $1.timestamp }
  }

  /// Whether a conversation of `type` answers a search scoped to `scope`: the note to self rides
  /// with `direct`.
  private static func matches(_ type: ConversationType, scope: ConversationType) -> Bool {
    type == scope || (scope == .direct && type == .noteToSelf)
  }

  /// The first value of `getLeftMemberNames()`, as Kotlin's `Flow.first()` reads it.
  private func firstLeftMemberNames() async throws -> [String: [String: String]] {
    for try await names in groupRepository.getLeftMemberNames() {
      return names
    }
    try Task.checkCancellation()
    throw NoLeftMemberNames()
  }
}
