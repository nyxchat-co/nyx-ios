import NyxFoundation
import NyxLogicTestSupport
import Testing

@testable import NyxDomain

/// `GetRecentContactsUseCase`: nyx-android's `GetRecentContactsUseCaseTest`.
///
/// 1. A retrieval returns the repository's stream of recent contacts.
/// 2. An empty list.
/// 3. The repository call and its data.
/// 4. The limit of 10 contacts.
/// 5. Errors reach the caller. The repository's stream fails when it is read here, where Android's
///    repository call throws.
@Suite(.timeLimit(.minutes(1)))
struct GetRecentContactsUseCaseTests {
  private let recentContactsRepository = FakeRecentContactsRepository()
  private let getRecentContactsUseCase: GetRecentContactsUseCase

  init() {
    getRecentContactsUseCase = GetRecentContactsUseCase(
      recentContactsRepository: recentContactsRepository)
  }

  private func givenRecent(
    _ stream: @escaping @Sendable () -> AsyncThrowingStream<[RecentContact], any Error>
  ) {
    recentContactsRepository.stub { stubs in
      stubs.getRecentContacts = { limit in limit == 10 ? stream() : TestStreams.of() }
    }
  }

  private func contact(_ userId: String, _ name: String, _ lastContactedAt: Int64) -> RecentContact
  {
    RecentContact(
      userId: userId, conversationId: "chat-\(userId)", displayName: name, avatarUrl: nil,
      lastContactedAt: lastContactedAt)
  }

  @Test("successful retrieval returns flow of recent contacts")
  func returnsContacts() async throws {
    let now = SystemClock().currentTimeMillis
    let mockContacts = [contact("user1", "Alice", now), contact("user2", "Bob", now - 3_600_000)]
    givenRecent { TestStreams.of(mockContacts) }

    let contacts = try await collect(getRecentContactsUseCase())

    #expect(contacts.count == 1)
    #expect(contacts[0].count == 2)
    #expect(contacts[0][0].displayName == "Alice")
    #expect(contacts[0][1].displayName == "Bob")
  }

  @Test("empty repository returns empty flow")
  func empty() async throws {
    givenRecent { TestStreams.of([]) }

    let contacts = try await collect(getRecentContactsUseCase())

    #expect(contacts.count == 1)
    #expect(contacts[0].isEmpty)
  }

  @Test("repository exception propagates correctly")
  func repositoryError() async {
    givenRecent { TestStreams.failing(TestFailure("Repository error")) }

    await #expect(throws: TestFailure("Repository error")) {
      _ = try await collect(getRecentContactsUseCase())
    }
  }

  @Test("multiple emissions handled correctly")
  func multipleEmissions() async throws {
    let now = SystemClock().currentTimeMillis
    let firstEmission = [contact("user1", "Alice", now)]
    let secondEmission = [contact("user1", "Alice", now), contact("user2", "Bob", now - 3_600_000)]
    givenRecent { TestStreams.of(firstEmission, secondEmission) }

    let emissions = try await collect(getRecentContactsUseCase())

    #expect(emissions.count == 2)
    #expect(emissions[0].count == 1)
    #expect(emissions[1].count == 2)
  }
}
