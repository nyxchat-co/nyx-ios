import NyxLogicTestSupport
import Testing

@testable import NyxDomain

/// The use cases over the control outbox and the view-once look.
///
/// The port of nyx-android's `SetChatTimerUseCaseTest`, with the cases of its
/// `FlushControlOutboxUseCaseTest`, `OpenViewOnceUseCaseTest` and `ConsumeViewOnceUseCaseTest`.
@Suite(.timeLimit(.minutes(1)))
struct ControlOutboxUseCasesTests {
  private let outbox = FakeControlOutboxRepository()
  private let lifetime = FakeMessageLifetimeRepository()
  private let sink = RecordingLogSink()

  private var flush: FlushControlOutboxUseCase {
    FlushControlOutboxUseCase(repository: outbox, log: sink.log(.chat))
  }

  // MARK: Flush

  @Test("a flush runs one pass of the repository and returns what it did")
  func flushRunsAPass() async throws {
    outbox.stub { $0.flush = { ControlFlushSummary(sent: 2, dropped: 1, owed: 3) } }

    let summary = try await flush()

    #expect(summary == ControlFlushSummary(sent: 2, dropped: 1, owed: 3))
    #expect(outbox.calls == [.flush])
  }

  @Test("a failed pass is logged by its type and owes the rows again")
  func flushSwallowsAFailure() async throws {
    struct Refused: Error {}
    outbox.stub { $0.flush = { throw Refused() } }

    let summary = try await flush()

    #expect(summary == ControlFlushSummary(sent: 0, dropped: 0, owed: 0))
    #expect(sink.messages.contains { $0.contains("Control outbox flush failed") })
    #expect(!sink.messages.joined().contains("Refused()"))
  }

  @Test("a cancelled pass is cancelled, not swallowed")
  func flushPassesACancellation() async {
    outbox.stub { $0.flush = { throw CancellationError() } }

    await #expect(throws: CancellationError.self) { try await flush() }
  }

  // MARK: Set the timer

  @Test("a changed timer is stored and then flushed on a task of its own")
  func setStoresAndFlushes() async throws {
    let setTimer = SetChatTimerUseCase(repository: outbox, flush: flush)

    let change = try await setTimer(SetChatTimerParams(conversationId: "chat-1", secs: 3_600))

    #expect(change == .changed)
    #expect(await waitUntil { outbox.flushCount == 1 })
    #expect(outbox.calls.first == .setChatTimer(conversationId: "chat-1", secs: 3_600))
  }

  @Test("an unchanged or refused timer sends nothing")
  func setUnchangedFlushesNothing() async throws {
    let setTimer = SetChatTimerUseCase(repository: outbox, flush: flush)

    for answer in [TimerChange.unchanged, .refused] {
      outbox.stub { $0.setChatTimer = { _, _ in answer } }
      #expect(
        try await setTimer(SetChatTimerParams(conversationId: "chat-1", secs: 300)) == answer)
    }

    try? await Task.sleep(for: .milliseconds(50))
    #expect(outbox.flushCount == 0)
  }

  // MARK: View once

  @Test("the look is the caller's once, and a refusal is no look")
  func openAnswersByTheRepository() async throws {
    let open = OpenViewOnceUseCase(lifetime: lifetime)

    #expect(try await open("message-1"))
    lifetime.stub { $0.openViewOnce = { _ in .refused } }
    #expect(try await !open("message-1"))
    #expect(
      lifetime.calls == [
        .openViewOnce(messageId: "message-1"), .openViewOnce(messageId: "message-1"),
      ])
  }

  @Test("consuming asks the repository to delete the item of the message")
  func consumeDeletes() async throws {
    let consume = ConsumeViewOnceUseCase(lifetime: lifetime)

    try await consume("message-1")

    #expect(lifetime.calls == [.consumeViewOnce(messageId: "message-1")])
  }
}
