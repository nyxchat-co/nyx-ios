import NyxFoundation
import NyxLogicTestSupport
import NyxProtocol
import Testing

@testable import NyxDomain

/// The whistle use cases nyx-android has no test of: `CloseWhistleUseCase`,
/// `RefreshOrgDirectoryUseCase` and `ObserveOrgDirectoryUseCase`, each a call handed to its
/// repository, the close behind a check of its id.
@Suite(.timeLimit(.minutes(1)))
struct WhistlePassThroughUseCaseTests {
  @Test("should close a whistle as the source leaving unless told otherwise")
  func closesAsSourceLeft() async {
    let repository = FakeWhistleRepository()
    repository.stub { $0.closeWhistle = { _, _ in .success(()) } }
    let useCase = CloseWhistleUseCase(whistleRepository: repository)

    let result = await useCase(conversationId: "whistle-1")
    _ = await useCase(conversationId: "whistle-2", reason: .expired)

    guard case .success = result else {
      Issue.record("expected the close to go through, got \(result)")
      return
    }
    #expect(
      repository.calls == [
        .closeWhistle(conversationId: "whistle-1", reason: .sourceLeft),
        .closeWhistle(conversationId: "whistle-2", reason: .expired),
      ])
  }

  @Test("should refuse a blank conversation id before the repository")
  func refusesBlankId() async {
    let repository = FakeWhistleRepository()

    let result = await CloseWhistleUseCase(whistleRepository: repository)(conversationId: " \n")

    #expect(result.failure?.kind == .validationError)
    #expect(result.failure?.message == "Conversation id is required")
    #expect(repository.calls.isEmpty)
  }

  @Test("should refresh the directory without forcing it unless told to")
  func refreshes() async {
    let repository = FakeOrgDirectoryRepository()
    let directory = OrgDirectory(
      version: 3, generatedAt: "2026-01-01T00:00:00Z", expiresAt: 1_769_817_600_000, orgs: [],
      keyId: "anchor-1")
    repository.stub { $0.refresh = { _ in .success(directory) } }
    let useCase = RefreshOrgDirectoryUseCase(orgDirectoryRepository: repository)

    let result = await useCase()
    _ = await useCase(force: true)

    guard case .success(let refreshed) = result else {
      Issue.record("expected the directory, got \(result)")
      return
    }
    #expect(refreshed == directory)
    #expect(repository.calls == [.refresh(force: false), .refresh(force: true)])
  }

  @Test("should stream the directory as the repository holds it")
  func observes() async {
    let repository = FakeOrgDirectoryRepository()

    var values: [OrgDirectory?] = []
    for await value in ObserveOrgDirectoryUseCase(orgDirectoryRepository: repository)() {
      values.append(value)
    }

    #expect(values == [nil])
    #expect(repository.calls == [.observeDirectory])
  }
}
