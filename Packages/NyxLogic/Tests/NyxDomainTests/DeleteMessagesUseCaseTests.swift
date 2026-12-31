import NyxLogicTestSupport
import Testing

@testable import NyxDomain

/// `DeleteMessagesUseCase`: the control outbox is flushed after a delete for everyone that
/// deleted something, and not otherwise.
@Suite(.timeLimit(.minutes(1)))
struct DeleteMessagesUseCaseTests {
  private let repository = FakeMessageDeletionRepository()
  private let outbox = FakeControlOutboxRepository()
  private let useCase: DeleteMessagesUseCase

  init() {
    useCase = DeleteMessagesUseCase(
      repository: repository, flush: FlushControlOutboxUseCase(repository: outbox))
  }

  @Test("flushes the outbox on its own task after a delete for everyone that deleted")
  func flushesAfterDeletingForEveryone() async throws {
    let deleted = try await useCase.forEveryone(conversationId: "c", messageIds: ["a", "b"])

    #expect(deleted == 2)
    #expect(await waitUntil { outbox.flushCount == 1 })
    #expect(outbox.calls == [.flushActedIn("c")])
  }

  @Test("flushes nothing when the repository refused, and for a delete for me")
  func flushesNothingElse() async throws {
    repository.stub { $0.deleteForEveryone = { _, _ in 0 } }

    #expect(try await useCase.forEveryone(conversationId: "c", messageIds: ["a"]) == 0)
    let forMe = try await useCase.forMe(conversationId: "c", messageIds: ["a"])

    #expect(forMe == DeleteForMeResult(removed: 1, kept: 0))
    #expect(
      repository.calls == [
        .deleteForEveryone(conversationId: "c", messageIds: ["a"]),
        .deleteForMe(conversationId: "c", messageIds: ["a"]),
      ])
    #expect(outbox.flushCount == 0)
  }
}
