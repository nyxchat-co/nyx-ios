import NyxFoundation
import NyxLogicTestSupport
import Testing

@testable import NyxDomain

/// `SearchPeopleUseCase`: nyx-android's `SearchPeopleUseCaseTest`.
///
/// 1. A search returns the matching people.
/// 2. Empty and blank queries go to the repository as they are.
/// 3. No results.
/// 4. The query and limit the repository is called with.
/// 5. Errors reach the caller. The repository's stream fails when it is read here, where Android's
///    repository call throws.
/// 6. Single-character and special-character queries.
@Suite(.timeLimit(.minutes(1)))
struct SearchPeopleUseCaseTests {
  private let recentContactsRepository = FakeRecentContactsRepository()
  private let searchPeopleUseCase: SearchPeopleUseCase

  init() {
    searchPeopleUseCase = SearchPeopleUseCase(recentContactsRepository: recentContactsRepository)
  }

  /// Makes a search for exactly `query` with the limit of 20 answer `stream`.
  private func givenSearch(
    _ query: String,
    _ stream: @escaping @Sendable () -> AsyncThrowingStream<[RecentContact], any Error>
  ) {
    recentContactsRepository.stub { stubs in
      stubs.searchPeople = { actual, limit in
        actual == query && limit == 20 ? stream() : TestStreams.of()
      }
    }
  }

  private func person(_ userId: String, _ name: String, _ lastContactedAt: Int64) -> RecentContact {
    RecentContact(
      userId: userId, conversationId: "chat-\(userId)", displayName: name, avatarUrl: nil,
      lastContactedAt: lastContactedAt)
  }

  @Test("successful search returns matching results")
  func matches() async throws {
    let now = SystemClock().currentTimeMillis
    let mockResults = [
      person("user1", "Alice Johnson", now), person("user2", "Alice Smith", now - 3_600_000),
    ]
    givenSearch("Alice") { TestStreams.of(mockResults) }

    let searchResults = try await collect(searchPeopleUseCase(.init(query: "Alice")))

    #expect(searchResults.count == 1)
    #expect(searchResults[0].count == 2)
    #expect(searchResults[0][0].displayName == "Alice Johnson")
    #expect(searchResults[0][1].displayName == "Alice Smith")
  }

  @Test(
    "any query goes to the repository as it is and its results come back",
    arguments: ["", "   ", "A", "test@email.com", "NonExistentUser"])
  func anyQuery(query: String) async throws {
    givenSearch(query) { TestStreams.of([]) }

    let searchResults = try await collect(searchPeopleUseCase(.init(query: query)))

    #expect(searchResults.count == 1)
    #expect(searchResults[0].isEmpty)
    #expect(recentContactsRepository.calls == [.searchPeople(query: query, limit: 20)])
  }

  @Test("repository exception propagates correctly")
  func repositoryError() async {
    givenSearch("Alice") { TestStreams.failing(TestFailure("Search error")) }

    await #expect(throws: TestFailure("Search error")) {
      _ = try await collect(searchPeopleUseCase(.init(query: "Alice")))
    }
  }

  @Test("multiple emissions handled correctly")
  func multipleEmissions() async throws {
    let now = SystemClock().currentTimeMillis
    let firstEmission = [person("user1", "Alice", now)]
    let secondEmission = [person("user1", "Alice", now), person("user2", "Alice Smith", now)]
    givenSearch("Alice") { TestStreams.of(firstEmission, secondEmission) }

    let emissions = try await collect(searchPeopleUseCase(.init(query: "Alice")))

    #expect(emissions.count == 2)
    #expect(emissions[0].count == 1)
    #expect(emissions[1].count == 2)
  }
}
