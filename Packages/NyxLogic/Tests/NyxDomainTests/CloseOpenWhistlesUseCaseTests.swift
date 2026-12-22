import NyxFoundation
import NyxLogicTestSupport
import Testing

@testable import NyxDomain

/// `CloseOpenWhistlesUseCase`. nyx-android has no test of its own for it; its behaviour is the
/// class's doc: open and pending whistles closed with `source_left`, a failed close skipped, the
/// pass bounded by its budget.
@Suite(.timeLimit(.minutes(1)))
struct CloseOpenWhistlesUseCaseTests {
  private let messages = FakeMessageRepository()
  private let whistles = FakeWhistleRepository()
  private let clock = TestClock()
  private let sink = RecordingLogSink()

  private func conversation(
    _ id: String, _ type: ConversationType, _ status: ConversationStatus
  ) -> Conversation {
    Conversation(
      id: id, name: id, participants: [], lastMessage: nil, unreadCount: 0, isPinned: false,
      createdAt: 0, updatedAt: 0, type: type, status: status, avatarUrl: nil)
  }

  private func useCase() -> CloseOpenWhistlesUseCase {
    CloseOpenWhistlesUseCase(
      getConversations: GetConversationsIncludingHiddenUseCase(messageRepository: messages),
      closeWhistle: CloseWhistleUseCase(whistleRepository: whistles), clock: clock,
      log: sink.log(.backup))
  }

  private func list(_ conversations: [Conversation]) {
    messages.stub { $0.getConversationsIncludingHidden = { TestStreams.of(conversations) } }
  }

  @Test("closes every open and pending whistle with source_left, and nothing else")
  func closesOpenAndPendingWhistles() async throws {
    list([
      conversation("w-active", .whistle, .active),
      conversation("w-pending", .whistle, .pending),
      conversation("w-closed", .whistle, .closed),
      conversation("d-1", .direct, .active),
      conversation("g-1", .group, .active),
    ])
    whistles.stub { $0.closeWhistle = { _, _ in .success(()) } }

    let closed = try await useCase()()

    #expect(closed == 2)
    #expect(
      whistles.calls == [
        .closeWhistle(conversationId: "w-active", reason: .sourceLeft),
        .closeWhistle(conversationId: "w-pending", reason: .sourceLeft),
      ])
  }

  @Test("a hidden open or pending whistle is closed with the others")
  func closesHiddenWhistles() async throws {
    var hidden = conversation("w-hidden", .whistle, .active)
    hidden.isHidden = true
    var hiddenPending = conversation("w-hidden-pending", .whistle, .pending)
    hiddenPending.isHidden = true
    var hiddenClosed = conversation("w-hidden-closed", .whistle, .closed)
    hiddenClosed.isHidden = true
    list([hidden, hiddenPending, hiddenClosed])
    whistles.stub { $0.closeWhistle = { _, _ in .success(()) } }

    let closed = try await useCase()()

    #expect(closed == 2)
    #expect(messages.calls == [.getConversationsIncludingHidden])
    #expect(
      whistles.calls == [
        .closeWhistle(conversationId: "w-hidden", reason: .sourceLeft),
        .closeWhistle(conversationId: "w-hidden-pending", reason: .sourceLeft),
      ])
  }

  @Test("a whistle that fails to close is skipped and not counted")
  func failedCloseIsSkipped() async throws {
    list([conversation("w-1", .whistle, .active), conversation("w-2", .whistle, .active)])
    whistles.stub {
      $0.closeWhistle = { id, _ in
        id == "w-1" ? .error(.generalError(message: "offline")) : .success(())
      }
    }

    let closed = try await useCase()()

    #expect(closed == 1)
    #expect(whistles.calls.count == 2)
  }

  @Test("a conversation list that fails closes nothing and is logged by its type")
  func failedListClosesNothing() async throws {
    messages.stub {
      $0.getConversationsIncludingHidden = { TestStreams.failing(TestFailure("/private/x")) }
    }

    let closed = try await useCase()()

    #expect(closed == 0)
    #expect(whistles.calls.isEmpty)
    #expect(sink.messages == ["Whistles not listed: TestFailure"])
  }

  @Test("the pass stops when the budget is spent, and counts what it closed")
  func stopsAtTheBudget() async throws {
    list([conversation("w-1", .whistle, .active), conversation("w-2", .whistle, .active)])
    let gate = TestGate()
    whistles.stub {
      $0.closeWhistle = { id, _ in
        if id == "w-2" { try? await gate.wait() }
        return .success(())
      }
    }
    let pass = Task { try await useCase()(budget: .seconds(15)) }
    await waitUntil { clock.sleeperCount == 1 && whistles.calls.count == 2 }

    clock.advance(by: .seconds(15))
    let closed = try await pass.value
    gate.open()

    #expect(closed == 1)
  }

  @Test("the default budget outlasts the wait for a whistle link and one send")
  func budgetOutlastsTheLinkWait() {
    #expect(CloseOpenWhistlesUseCase.budget == .seconds(90))
    #expect(CloseOpenWhistlesUseCase.budget > AppConstants.Whistle.closeWaitForLink)
  }

  @Test("a close that waits 20 s for its link still completes inside the default budget")
  func slowLinkCloseCompletes() async throws {
    list([conversation("w-1", .whistle, .active)])
    let gate = TestGate()
    whistles.stub {
      $0.closeWhistle = { _, _ in
        try? await gate.wait()
        return .success(())
      }
    }
    let pass = Task { try await useCase()() }
    await waitUntil { clock.sleeperCount == 1 && whistles.calls.count == 1 }

    clock.advance(by: .seconds(20))
    gate.open()
    let closed = try await pass.value

    #expect(closed == 1)
  }

  @Test("a cancelled caller is told so")
  func cancelledCallerIsTold() async {
    messages.stub { $0.getConversationsIncludingHidden = { AsyncThrowingStream { _ in } } }
    let pass = Task { try await useCase()() }
    await waitUntil { clock.sleeperCount == 1 }
    pass.cancel()

    await #expect(throws: CancellationError.self) { try await pass.value }
  }
}
