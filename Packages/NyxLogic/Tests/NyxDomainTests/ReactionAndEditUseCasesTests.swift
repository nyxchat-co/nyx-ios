import NyxLogicTestSupport
import Testing

@testable import NyxDomain

/// `ReactToMessageUseCase` and `EditMessageUseCase`: nyx-android's `ReactionAndEditUseCasesTest`.
/// What the repository did decides whether the outbox is flushed.
@Suite(.timeLimit(.minutes(1)))
struct ReactionAndEditUseCasesTests {
  private let outbox = FakeControlOutboxRepository()
  private let sink = RecordingLogSink()

  private var flush: FlushControlOutboxUseCase {
    FlushControlOutboxUseCase(repository: outbox, log: sink.log(.chat))
  }

  @Test(
    "flushes after a reaction was set or taken back, and after nothing else",
    arguments: [(ReactionOutcome.set, 1), (.removed, 1), (.refused, 0)])
  func reacts(outcome: ReactionOutcome, flushes: Int) async throws {
    outbox.stub { $0.react = { _, _ in outcome } }

    let result = try await ReactToMessageUseCase(repository: outbox, flush: flush)(
      ReactToMessageParams(messageId: "m1", emoji: "👍"))

    #expect(result == outcome)
    #expect(outbox.calls.first == .react(messageId: "m1", emoji: "👍"))
    #expect(await waitUntil { outbox.flushCount == flushes })
  }

  @Test(
    "flushes after an edit and after nothing else",
    arguments: [(EditOutcome.edited, 1), (.unchanged, 0), (.invalid, 0), (.refused, 0)])
  func edits(outcome: EditOutcome, flushes: Int) async throws {
    outbox.stub { $0.editMessage = { _, _ in outcome } }

    let result = try await EditMessageUseCase(repository: outbox, flush: flush)(
      EditMessageParams(messageId: "m1", text: "new"))

    #expect(result == outcome)
    #expect(outbox.calls.first == .editMessage(messageId: "m1", text: "new"))
    #expect(await waitUntil { outbox.flushCount == flushes })
  }
}
