import NyxLogicTestSupport
import Testing

@testable import NyxDomain

/// `SearchConversationsUseCase`: nyx-android's `SearchConversationsUseCaseTest`.
///
/// 1. Query validation (minimum and maximum length).
/// 2. Searches, filtered through `FilterConversationsUseCase`.
/// 3. The result's metadata (query, totalFound, hasResults).
/// 4. Invalid queries and errors.
///
/// Android mocks `FilterConversationsUseCase` with Mockito; the use case's internal initializer
/// takes the filter as a closure instead, which answers for the arguments a test expects.
@Suite(.timeLimit(.minutes(1)))
struct SearchConversationsUseCaseTests {
  private let testConversations = ChatFixtures.searchConversations()

  /// A search whose filter answers `answer` for exactly `conversations`, `filter` and `query`, and
  /// nothing otherwise, as an unstubbed Mockito mock does.
  private func searchUseCase(
    filter: ChatFilter = .all, query: String, answer: Result<[Conversation], TestFailure>
  ) -> SearchConversationsUseCase {
    let expected = testConversations
    return SearchConversationsUseCase { conversations, actualFilter, searchQuery in
      guard conversations == expected, actualFilter == filter, searchQuery == query else {
        return []
      }
      return try answer.get()
    }
  }

  private func success(_ result: SearchConversationsUseCase.Result) throws
    -> SearchConversationsUseCase.SearchResult
  {
    guard case .success(let searchResult) = result else {
      Issue.record("Should succeed, was \(result)")
      throw TestFailure("not a success")
    }
    return searchResult
  }

  private func invalidReason(_ result: SearchConversationsUseCase.Result) -> String? {
    if case .invalidQuery(let reason) = result { reason } else { nil }
  }

  @Test("successful search returns proper search result")
  func success() async throws {
    let useCase = searchUseCase(query: "Alice", answer: .success([testConversations[0]]))

    let result = try success(await useCase(conversations: testConversations, query: "Alice"))

    #expect(result.conversations.count == 1)
    #expect(result.query == "Alice")
    #expect(result.totalFound == 1)
    #expect(result.hasResults)
    #expect(!result.isEmpty)
    #expect(result.isValidQuery)
  }

  @Test("empty search results return proper metadata")
  func emptyResults() async throws {
    let useCase = searchUseCase(query: "NonExistent", answer: .success([]))

    let result = try success(await useCase(conversations: testConversations, query: "NonExistent"))

    #expect(result.conversations.isEmpty)
    #expect(result.query == "NonExistent")
    #expect(result.totalFound == 0)
    #expect(!result.hasResults)
    #expect(result.isEmpty)
    #expect(result.isValidQuery)
  }

  @Test("search with filter integration works correctly")
  func withFilter() async throws {
    let useCase = searchUseCase(
      filter: .messages, query: "Hello", answer: .success([testConversations[0]]))

    let result = try success(
      await useCase(conversations: testConversations, query: "Hello", filter: .messages))

    #expect(result.conversations.count == 1)
    #expect(result.query == "Hello")
    #expect(result.hasResults)
  }

  @Test("query too short returns invalid query error")
  func tooShort() async {
    let useCase = searchUseCase(query: "", answer: .success([]))

    let result = await useCase(conversations: testConversations, query: "")

    let reason = invalidReason(result)
    #expect(reason?.contains("minimum") == true, "Should return invalid query, was \(result)")
  }

  @Test("query too long returns invalid query error")
  func tooLong() async {
    let query = String(repeating: "a", count: 101)
    let useCase = searchUseCase(query: query, answer: .success([]))

    let result = await useCase(conversations: testConversations, query: query)

    let reason = invalidReason(result)
    #expect(reason?.contains("maximum") == true, "Should return invalid query, was \(result)")
  }

  @Test("query with whitespace is trimmed and validated")
  func trimmed() async throws {
    let useCase = searchUseCase(query: "Alice", answer: .success([testConversations[0]]))

    let result = try success(await useCase(conversations: testConversations, query: "  Alice  "))

    #expect(result.query == "Alice")
  }

  @Test("filter use case exception returns error result")
  func filterError() async {
    let failure = TestFailure("Database error")
    let useCase = searchUseCase(query: "Alice", answer: .failure(failure))

    let result = await useCase(conversations: testConversations, query: "Alice")

    guard case .error(let error) = result else {
      Issue.record("Should return error, was \(result)")
      return
    }
    #expect(error as? TestFailure == failure)
  }

  @Test("validate query helper works correctly")
  func validateQuery() {
    let useCase = SearchConversationsUseCase(
      filterConversationsUseCase: FilterConversationsUseCase())

    #expect(useCase.validateQuery("a"))
    #expect(useCase.validateQuery("Alice"))
    #expect(useCase.validateQuery(String(repeating: "a", count: 100)))

    #expect(!useCase.validateQuery(""))
    #expect(!useCase.validateQuery("   "))
    #expect(!useCase.validateQuery(String(repeating: "a", count: 101)))
  }

  @Test("should trigger search helper works correctly")
  func shouldTriggerSearch() {
    let useCase = SearchConversationsUseCase(
      filterConversationsUseCase: FilterConversationsUseCase())

    #expect(useCase.shouldTriggerSearch("Alice"))
    #expect(useCase.shouldTriggerSearch(""), "Blank should trigger (clears search)")
    #expect(useCase.shouldTriggerSearch("   "))

    #expect(!useCase.shouldTriggerSearch(String(repeating: "a", count: 101)))
  }

  @Test("search result metadata properties work correctly")
  func metadata() async throws {
    let useCase = searchUseCase(query: "Alice", answer: .success([testConversations[0]]))

    let searchResult = try success(await useCase(conversations: testConversations, query: "Alice"))

    #expect(!searchResult.isEmpty)
    #expect(searchResult.isValidQuery)
    #expect(searchResult.hasResults)
    #expect(searchResult.totalFound == 1)
    #expect(searchResult.conversations.count == searchResult.totalFound)
  }

  @Test("should search with the real filter when built from it")
  func realFilter() async throws {
    let useCase = SearchConversationsUseCase(
      filterConversationsUseCase: FilterConversationsUseCase())

    let result = try success(await useCase(conversations: testConversations, query: "alice"))

    #expect(result.conversations.map(\.id) == ["1"])
  }
}
