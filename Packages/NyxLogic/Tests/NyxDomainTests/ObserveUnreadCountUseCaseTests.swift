import NyxLogicTestSupport
import Testing

@testable import NyxDomain

/// `ObserveUnreadCountUseCase`: nyx-android's `ObserveUnreadCountUseCaseTest`.
@Suite(.timeLimit(.minutes(1)))
struct ObserveUnreadCountUseCaseTests {
  private let messageRepository = FakeMessageRepository()
  private let useCase: ObserveUnreadCountUseCase

  init() {
    useCase = ObserveUnreadCountUseCase(messageRepository: messageRepository)
  }

  @Test("should forward every unread count the repository emits")
  func forwardsCounts() async throws {
    messageRepository.stub { stubs in stubs.observeUnreadCount = { TestStreams.of(0, 3, 12) } }

    let emissions = try await collect(useCase())

    #expect(emissions == [0, 3, 12])
  }

  @Test("should emit zero when no conversation has unread messages")
  func zero() async throws {
    messageRepository.stub { stubs in stubs.observeUnreadCount = { TestStreams.of(0) } }

    let emissions = try await collect(useCase())

    #expect(emissions == [0])
  }
}
