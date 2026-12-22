/// Every conversation of the current user.
public struct GetConversationsUseCase: NoParamsUseCase {
  private let messageRepository: any MessageRepository

  public init(messageRepository: any MessageRepository) {
    self.messageRepository = messageRepository
  }

  public func callAsFunction() -> AsyncThrowingStream<[Conversation], any Error> {
    messageRepository.getConversations()
  }
}

/// The conversation stream with the hidden conversations in it, for the jobs that must still find
/// one: the whistle close at a transfer. A screen that lists conversations uses
/// `GetConversationsUseCase`, which leaves hidden ones out. Nyx-android's
/// `GetConversationsIncludingHiddenUseCase`.
public struct GetConversationsIncludingHiddenUseCase: NoParamsUseCase {
  private let messageRepository: any MessageRepository

  public init(messageRepository: any MessageRepository) {
    self.messageRepository = messageRepository
  }

  public func callAsFunction() -> AsyncThrowingStream<[Conversation], any Error> {
    messageRepository.getConversationsIncludingHidden()
  }
}

/// The hidden conversations, for the hidden list the secret code opens: nyx-android's
/// `GetHiddenConversationsUseCase`.
public struct GetHiddenConversationsUseCase: NoParamsUseCase {
  private let messageRepository: any MessageRepository

  public init(messageRepository: any MessageRepository) {
    self.messageRepository = messageRepository
  }

  public func callAsFunction() -> AsyncThrowingStream<[Conversation], any Error> {
    messageRepository.getHiddenConversations()
  }
}

/// Filters conversations by the selected filter: All, Messages (DIRECT), Groups (GROUP) or Unread,
/// with an optional search query.
///
/// Whistles are excluded from every branch, "All" included. The Chats tab is DIRECT and GROUP only;
/// a whistle is reachable exclusively from the Whistles tab, and that separation is the feature: a
/// source should not find a report to a newspaper sitting between their ordinary chats, where a
/// glance over a shoulder reads it as one more conversation.
///
/// The note to self is left out of every branch too: the screen pins its row above the list on its
/// own, whether or not the conversation exists yet.
///
/// Archived conversations are left out of the list and found by a search.
public struct FilterConversationsUseCase: Sendable {
  public init() {}

  /// The conversations `filter` keeps, narrowed to those `searchQuery` matches when it is not
  /// blank, pinned ones first and then the most recently updated.
  ///
  /// The query matches a conversation whose display name, last message or a participant's name
  /// contains it, by `SearchText`: case and accents are ignored.
  public func callAsFunction(
    conversations: [Conversation],
    filter: ChatFilter,
    searchQuery: String? = nil,
    includeArchived: Bool = false,
    keeping keptIds: Set<String> = []
  ) -> [Conversation] {
    // A hidden chat is never listed or found here, whatever the caller handed in
    let listed = conversations.filter { !$0.isHidden && (includeArchived || !$0.isArchived) }
    var filteredConversations =
      switch filter {
      // Not `listed` as-is: the repository stream also carries whistles, which belong to
      // their own tab.
      case .all: listed.filter { $0.type != .whistle && $0.type != .noteToSelf }
      case .messages: listed.filter { $0.type == .direct }
      case .groups: listed.filter { $0.type == .group }
      // `keptIds` are the rows the filter showed that were read since, which stay until it is left
      case .unread:
        listed.filter {
          $0.type != .whistle && $0.type != .noteToSelf
            && ($0.hasUnreadMessages || keptIds.contains($0.id))
        }
      }

    if let searchQuery, !searchQuery.isBlank {
      let matches = SearchText.matcher(for: searchQuery)
      filteredConversations = filteredConversations.filter { conversation in
        matches(conversation.displayName)
          || conversation.lastMessage.map { matches($0.content) } == true
          || conversation.participants.contains { matches($0.displayName) }
      }
    }

    return filteredConversations.byActivity()
  }
}

/// Searches conversations: validates the query, filters with `FilterConversationsUseCase`, and
/// returns the matches with their metadata.
public struct SearchConversationsUseCase: Sendable {
  /// The shortest query searched for, in UTF-16 code units once trimmed.
  static let minSearchLength = 1

  /// The longest query searched for, in UTF-16 code units once trimmed.
  static let maxSearchLength = 100

  /// The conversations a search found, with its metadata.
  public struct SearchResult: Sendable, Hashable {
    public var conversations: [Conversation]
    public var query: String
    public var totalFound: Int
    public var hasResults: Bool

    public init(conversations: [Conversation], query: String, totalFound: Int, hasResults: Bool) {
      self.conversations = conversations
      self.query = query
      self.totalFound = totalFound
      self.hasResults = hasResults
    }

    public var isEmpty: Bool { conversations.isEmpty }

    public var isValidQuery: Bool {
      !query.isBlank && query.kotlinLength >= SearchConversationsUseCase.minSearchLength
    }
  }

  /// The outcome of a search.
  public enum Result: Sendable {
    case success(SearchResult)
    case invalidQuery(reason: String)
    case error(any Error)
  }

  /// `FilterConversationsUseCase`, or what a test filters with.
  private let filterConversations:
    @Sendable (_ conversations: [Conversation], _ filter: ChatFilter, _ searchQuery: String?)
      throws -> [Conversation]

  public init(filterConversationsUseCase: FilterConversationsUseCase) {
    filterConversations = { conversations, filter, searchQuery in
      filterConversationsUseCase(
        conversations: conversations, filter: filter, searchQuery: searchQuery,
        includeArchived: true)
    }
  }

  init(
    filterConversations:
      @escaping @Sendable (
        _ conversations: [Conversation], _ filter: ChatFilter, _ searchQuery: String?
      ) throws -> [Conversation]
  ) {
    self.filterConversations = filterConversations
  }

  /// Searches `conversations` for `query`, trimmed, under `filter`: an invalid query for one
  /// shorter than `minSearchLength` or longer than `maxSearchLength`, and the filter's error as
  /// `.error`.
  public func callAsFunction(
    conversations: [Conversation],
    query: String,
    filter: ChatFilter = .all
  ) async -> Result {
    let sanitizedQuery = query.kotlinTrimmed
    if sanitizedQuery.kotlinLength < Self.minSearchLength {
      return .invalidQuery(
        reason: "Search query too short (minimum \(Self.minSearchLength) characters)")
    }
    if sanitizedQuery.kotlinLength > Self.maxSearchLength {
      return .invalidQuery(
        reason: "Search query too long (maximum \(Self.maxSearchLength) characters)")
    }
    do {
      let filteredConversations = try filterConversations(conversations, filter, sanitizedQuery)
      return .success(
        SearchResult(
          conversations: filteredConversations,
          query: sanitizedQuery,
          totalFound: filteredConversations.count,
          hasResults: !filteredConversations.isEmpty))
    } catch {
      return .error(error)
    }
  }

  /// Whether `query`, trimmed, is a query a search runs for, without running it.
  public func validateQuery(_ query: String) -> Bool {
    (Self.minSearchLength...Self.maxSearchLength).contains(query.kotlinTrimmed.kotlinLength)
  }

  /// Whether `query` should start a search: a valid query, or a blank one, which clears the search.
  public func shouldTriggerSearch(_ query: String) -> Bool {
    validateQuery(query) || query.isBlank
  }
}
