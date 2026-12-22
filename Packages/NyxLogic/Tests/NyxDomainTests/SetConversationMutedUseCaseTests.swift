import NyxFoundation
import NyxLogicTestSupport
import Testing

@testable import NyxDomain

/// `SetConversationMutedUseCase`: nyx-android's `SetConversationMutedUseCaseTest`.
@Suite(.timeLimit(.minutes(1)))
struct SetConversationMutedUseCaseTests {
  private let messageRepository = FakeMessageRepository()
  private let useCase: SetConversationMutedUseCase

  init() {
    useCase = SetConversationMutedUseCase(
      messageRepository: messageRepository, clock: ManualClock(wallMillis: Self.now))
  }

  private static let now: Int64 = 1_700_000_000_000

  private func isError(_ result: SetConversationMutedUseCase.Result) -> Bool {
    if case .error = result { true } else { false }
  }

  @Test(
    "should mute the conversation until the duration after now has passed",
    arguments: [
      (MuteDuration.hour, Int64(1_700_003_600_000)),
      (.eightHours, 1_700_028_800_000),
      (.day, 1_700_086_400_000),
      (.week, 1_700_604_800_000),
      (.always, .max),
    ])
  func mute(duration: MuteDuration, mutedUntil: Int64) async throws {
    let result = try await useCase(conversationId: "conversation-1", duration: duration)

    #expect(result == .success(muted: true))
    #expect(
      messageRepository.calls == [
        .setConversationMuted(conversationId: "conversation-1", mutedUntil: mutedUntil)
      ])
  }

  @Test("should unmute the conversation when there is no duration")
  func unmute() async throws {
    let result = try await useCase(conversationId: "conversation-1", duration: nil)

    #expect(result == .success(muted: false))
    #expect(
      messageRepository.calls == [
        .setConversationMuted(conversationId: "conversation-1", mutedUntil: nil)
      ])
  }

  @Test("should return Error without touching repository when id is blank")
  func blankId() async throws {
    let result = try await useCase(conversationId: "", duration: .day)

    #expect(result == .error(errorType: "BlankConversationId"))
    #expect(messageRepository.calls.isEmpty)
  }

  @Test("should return Error naming only the failure's type when repository throws")
  func repositoryThrows() async throws {
    // Given - The failure's text names a DID
    messageRepository.stub { stubs in
      stubs.setConversationMuted = { _, _ in
        throw TestFailure("no conversation for did:peer:2.Ez6LSbob")
      }
    }

    let result = try await useCase(conversationId: "conversation-1", duration: .day)

    // Then - The error carries the type, never the text
    #expect(result == .error(errorType: "TestFailure"))
    #expect(!"\(result)".contains("did:"))
    #expect(!"\(result)".contains("no conversation"))
  }

  // iOS: the view models call the use case through `UseCase`, with the two values in `Params`.

  @Test("should write the conversation and the state of its Params, as the two arguments do")
  func params() async throws {
    let mute = try await useCase(.init(conversationId: "conversation-1", duration: .always))
    let unmute = try await useCase(.init(conversationId: "conversation-2", duration: nil))
    let blank = try await useCase(.init(conversationId: " ", duration: .always))

    #expect(mute == .success(muted: true) && unmute == .success(muted: false) && isError(blank))
    #expect(
      messageRepository.calls == [
        .setConversationMuted(conversationId: "conversation-1", mutedUntil: .max),
        .setConversationMuted(conversationId: "conversation-2", mutedUntil: nil),
      ])
  }
}
