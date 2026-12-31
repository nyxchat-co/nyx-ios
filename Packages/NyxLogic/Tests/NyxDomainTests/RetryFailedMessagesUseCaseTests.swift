import Foundation
import NyxFoundation
import NyxLogicTestSupport
import NyxProtocol
import Testing
import os

@testable import NyxDomain

/// `RetryFailedMessagesUseCase`: nyx-android's `RetryFailedMessagesUseCaseTest`.
///
/// The contracts pinned here:
/// 1. The outbox replays oldest first, so a conversation written offline arrives in the shape the
///    sender saw it rather than backwards.
/// 2. A message that has spent its budget is passed over instead of being pushed at the socket on
///    every reconnect for the life of the install, and gets that budget back once it succeeds or
///    leaves the outbox.
/// 3. A flapping connection cannot start a second sweep on top of the one already running.
/// 4. An outage or a cancellation mid-pass charges nobody, so one bad connection cannot exhaust the
///    whole outbox's budget and strand messages that were never undeliverable.
/// 5. An attachment message whose replay needs a transfer job waits for the app to be visible,
///    uncharged, and goes once it is; one past its window is left for the user's Resend.
///
/// The Android test drives a virtual clock with `runCurrent()`; these run on real threads and wait,
/// with a deadline, for the call each step is waiting for.
@Suite(.timeLimit(.minutes(1)))
struct RetryFailedMessagesUseCaseTests {
  private static let oldestId = "message-oldest"
  private static let newestId = "message-newest"
  private static let maxAttempts = RetryFailedMessagesUseCase.maxAttemptsPerMessage

  private let messageRepository = FakeMessageRepository()
  private let webSocketRepository = FakeWebSocketRepository(connected: true)
  private let transfers = FakeAttachmentTransferRepository()
  private let visibility = FakeAppVisibility(visible: true)

  /// The stubs by message id, as the Android test piles up its `whenever` lines.
  private let messages = StubTable<Message?>()
  private let resent = StubTable<Message?>()
  private let replays = StubTable<OutboxReplay>()

  init() {
    let messages = messages
    let resent = resent
    let replays = replays
    messageRepository.stub { stubs in
      stubs.getMessage = { messages.answer($0) ?? nil }
      stubs.resendMessage = { resent.answer($0) ?? nil }
    }
    // A text, unless a test says otherwise.
    transfers.stub { stubs in
      stubs.replayOf = { replays.answer($0) ?? .send }
    }
  }

  private func message(
    _ id: String, _ timestamp: Int64, type: MessageType = .text, status: MessageStatus = .failed
  ) -> Message {
    Message(
      id: id, conversationId: "conversation-uuid-1", senderId: "did:key:zSenderDid00000000000",
      content: "zdravo", timestamp: timestamp, status: status, type: type)
  }

  private func givenHeld(_ held: [Message]) {
    messageRepository.stub { stubs in stubs.heldOfflineMessages = { held } }
  }

  private func useCase(isolated: any IsolatedMailboxes = NoIsolatedMailboxes())
    -> RetryFailedMessagesUseCase
  {
    RetryFailedMessagesUseCase(
      messageRepository: messageRepository,
      resendMessageUseCase: ResendMessageUseCase(messageRepository: messageRepository),
      webSocketRepository: webSocketRepository,
      transfers: transfers,
      visibility: visibility,
      isolated: isolated)
  }

  private func givenFailed(_ failed: [Message]) {
    messageRepository.stub { stubs in stubs.getFailedMessages = { failed } }
  }

  private func resends(of messageId: String) -> Int {
    messageRepository.calls.filter { $0 == .resendMessage(messageId: messageId, byUser: false) }
      .count
  }

  private var resendIds: [String] {
    messageRepository.calls.compactMap { call in
      if case .resendMessage(let messageId, _) = call { messageId } else { nil }
    }
  }

  private var failedReads: Int {
    messageRepository.calls.filter { $0 == .getFailedMessages }.count
  }

  private func sent(_ message: Message) -> Message {
    var sent = message
    sent.status = .sent
    return sent
  }

  @Test("should replay the outbox in the order the repository hands it over")
  func oldestFirst() async throws {
    // The repository contract is oldest first.
    let oldest = message(Self.oldestId, 1_000)
    let newest = message(Self.newestId, 2_000)
    givenFailed([oldest, newest])
    messages.set(Self.oldestId, oldest)
    messages.set(Self.newestId, newest)
    resent.set(Self.oldestId, sent(oldest))
    resent.set(Self.newestId, sent(newest))

    let result = try await useCase()()

    #expect(result.attempted == 2)
    #expect(result.resent == 2)
    #expect(resendIds == [Self.oldestId, Self.newestId])
  }

  @Test(
    "a replay that fails holds the later messages of its chat for the next pass, in order, and no other chat"
  )
  func failedReplayHoldsItsChat() async throws {
    // Written offline in one chat: two that failed, the second refused once, and one still held;
    // and one in another chat.
    var elsewhere = message("m4", 2_500)
    elsewhere.conversationId = "conversation-uuid-2"
    let outbox = OSAllocatedUnfairLock(initialState: [
      message("m1", 1_000), message("m2", 2_000), elsewhere,
      message("m3", 3_000, status: .sending),
    ])
    let refusals = OSAllocatedUnfairLock(initialState: 1)
    messageRepository.stub { stubs in
      stubs.getFailedMessages = { outbox.withLock { $0.filter { $0.status == .failed } } }
      stubs.heldOfflineMessages = { outbox.withLock { $0.filter { $0.status == .sending } } }
      stubs.failHeld = { id in
        outbox.withLock { rows in
          if let index = rows.firstIndex(where: { $0.id == id }) { rows[index].status = .failed }
        }
      }
      stubs.getMessage = { id in outbox.withLock { $0.first { $0.id == id } } }
      stubs.resendMessage = { id in
        let refused =
          id == "m2"
          && refusals.withLock { left in
            defer { left -= 1 }
            return left > 0
          }
        return outbox.withLock { rows in
          guard let index = rows.firstIndex(where: { $0.id == id }) else { return nil }
          if !refused { rows[index].status = .sent }
          return rows[index]
        }
      }
    }
    let useCase = useCase()

    // The first pass, then the next one.
    _ = try await useCase()
    let firstPass = resendIds
    _ = try await useCase()

    // The held one was not sent ahead of the refused one but settled failed, out of the hold, and
    // went after it; the other chat did not wait.
    #expect(firstPass == ["m1", "m2", "m4"])
    #expect(messageRepository.calls.contains(.failHeld(messageId: "m3")))
    #expect(Array(resendIds.dropFirst(firstPass.count)) == ["m2", "m3"])
  }

  @Test("should report nothing to do when the outbox is empty")
  func emptyOutbox() async throws {
    let result = try await useCase()()

    #expect(result == RetryFailedMessagesUseCase.Result(attempted: 0, resent: 0, skipped: 0))
  }

  @Test("should pass over a message that has spent its retry budget")
  func spentBudget() async throws {
    // One message that never goes out.
    let failed = message(Self.oldestId, 1_000)
    givenFailed([failed])
    messages.set(Self.oldestId, failed)
    resent.set(Self.oldestId, failed)
    let useCase = useCase()

    // Swept once per attempt in the budget, then once more.
    for _ in 0..<Self.maxAttempts { _ = try await useCase() }
    let afterCap = try await useCase()

    // A permanently undeliverable message stops costing a send on every reconnect.
    #expect(afterCap.attempted == 0)
    #expect(afterCap.skipped == 1)
    #expect(resends(of: Self.oldestId) == Self.maxAttempts)
    #expect(!useCase.hasBudgetLeft(Self.oldestId))
  }

  @Test("should give a message a clean budget once it finally goes out")
  func cleanBudgetAfterSuccess() async throws {
    // One failure, then the connection recovers.
    let failed = message(Self.oldestId, 1_000)
    givenFailed([failed])
    messages.set(Self.oldestId, failed)
    resent.set(Self.oldestId, failed, sent(failed))
    let useCase = useCase()

    _ = try await useCase()
    let recovered = try await useCase()

    // A message that fails again much later starts over rather than inheriting a budget spent on
    // an outage that is long over.
    #expect(recovered.resent == 1)
    #expect(useCase.hasBudgetLeft(Self.oldestId))
  }

  @Test("should forget a message that is no longer failing")
  func forgetsRecovered() async throws {
    // One failure, then the message leaves the outbox (sent elsewhere, or deleted).
    let failed = message(Self.oldestId, 1_000)
    let outbox = Replies<[Message]>([failed], [])
    messageRepository.stub { stubs in stubs.getFailedMessages = { outbox.next() } }
    messages.set(Self.oldestId, failed)
    resent.set(Self.oldestId, failed)
    let useCase = useCase()

    _ = try await useCase()
    _ = try await useCase()

    // The ledger does not grow for the life of the process.
    #expect(useCase.hasBudgetLeft(Self.oldestId))
  }

  @Test("should refuse a second sweep while one is still running")
  func noSecondSweep() async throws {
    // A sweep parked inside the repository read.
    let gate = TestGate()
    messageRepository.stub { stubs in
      stubs.getFailedMessages = {
        try await gate.wait()
        return []
      }
    }
    let useCase = useCase()

    // A reconnect asks for a second sweep before the first one finishes.
    let firstSweep = Task { try await useCase() }
    #expect(await waitUntil { failedReads == 1 })
    let secondSweep = try await useCase()

    // The second request is a no-op, not a second pass over the same messages.
    #expect(secondSweep == RetryFailedMessagesUseCase.Result(attempted: 0, resent: 0, skipped: 0))

    gate.open()
    _ = try await firstSweep.value
    #expect(failedReads == 1)
  }

  @Test(
    "no log line of a failed reconcile or sweep carries a DID, the failure's text or a throwable")
  func noLogLineOfAFailedReconcileOrSweep() async throws {
    // Given a reconcile and an outbox read that throw, each naming a DID
    messageRepository.stub { stubs in
      stubs.failStaleSendingMessages = { _ in
        throw TestFailure("row for did:key:zPeer000 is busy")
      }
      stubs.getFailedMessages = { throw TestFailure("row for did:key:zPeer000 is gone") }
    }
    let sink = RecordingLogSink()
    let useCase = RetryFailedMessagesUseCase(
      messageRepository: messageRepository,
      resendMessageUseCase: ResendMessageUseCase(messageRepository: messageRepository),
      webSocketRepository: webSocketRepository, transfers: transfers, visibility: visibility,
      clock: SystemClock(), log: NyxLog(.chat, sink: sink, debugLevelsEnabled: true))

    // When
    _ = try await useCase()

    // Then both failures are logged by type only
    let warnings = sink.messages(at: .warning)
    #expect(warnings.contains("Could not reconcile rows stranded in SENDING: TestFailure"))
    #expect(warnings.contains("Outbox sweep failed: TestFailure"))
    #expect(sink.messages.allSatisfy { !$0.contains("did:") && !$0.contains("is busy") })
  }

  /// The second chat speaks from a mailbox.
  private struct SecondChatIsolated: IsolatedMailboxes {
    func isIsolated(_ ourDid: String) async -> Bool { ourDid == "did:mb:2" }
    func isolatedDid(ofConversation conversationId: String) async throws -> String? {
      conversationId == "conversation-uuid-2" ? "did:mb:2" : nil
    }
  }

  @Test("a chat with a mailbox of its own is replayed by its link-up and by no sweep")
  func mailboxChatWaitsForItsLink() async throws {
    let plain = message(Self.oldestId, 1_000)
    var boxed = message(Self.newestId, 2_000)
    boxed.conversationId = "conversation-uuid-2"
    givenFailed([plain, boxed])
    for row in [plain, boxed] {
      messages.set(row.id, row)
      resent.set(row.id, sent(row))
    }
    webSocketRepository.connected = true
    let useCase = useCase(isolated: SecondChatIsolated())

    _ = try await useCase()
    #expect(resendIds == [Self.oldestId])

    givenFailed([plain, boxed])
    try await useCase.fromMailbox("did:mb:other")
    #expect(resendIds == [Self.oldestId])
    try await useCase.fromMailbox("did:mb:2")
    #expect(resendIds == [Self.oldestId, Self.newestId])
  }

  @Test("a sweep settles no row of a chat that waits for its mailbox")
  func sweepLeavesMailboxRows() async throws {
    let useCase = useCase(isolated: SecondChatIsolated())

    _ = try await useCase()

    let chats = try #require(messageRepository.staleChats)
    #expect(try await chats("conversation-uuid-1"))
    #expect(try await !chats("conversation-uuid-2"))
  }

  @Test("the first pass of a mailbox settles its chat's rows whatever their age")
  func firstMailboxPassSettlesAnyAge() async throws {
    let useCase = useCase(isolated: SecondChatIsolated())

    let before = Int64(Date().timeIntervalSince1970 * 1_000)
    try await useCase.fromMailbox("did:mb:2")
    try await useCase.fromMailbox("did:mb:2")

    let bounds = messageRepository.calls.compactMap { call -> Int64? in
      if case .failStaleSendingMessages(let olderThan) = call { olderThan } else { nil }
    }
    #expect(bounds.count == 2)
    #expect(bounds[0] >= before)
    #expect(bounds[1] <= before - RetryFailedMessagesUseCase.staleSendingTimeoutMs + 5_000)
  }

  @Test("a mailbox's pass settles what a dead process left in its own chat, and in no other")
  func mailboxPassSettlesItsOwnChat() async throws {
    let useCase = useCase(isolated: SecondChatIsolated())

    try await useCase.fromMailbox("did:mb:2")

    let chats = try #require(messageRepository.staleChats)
    #expect(try await chats("conversation-uuid-2"))
    #expect(try await !chats("conversation-uuid-1"))
  }

  @Test("should settle rows stranded in SENDING before reading the outbox")
  func settlesStranded() async throws {
    // A row abandoned mid-send by a process death; nothing else ever revisits it.
    messageRepository.stub { stubs in stubs.failStaleSendingMessages = { _ in 1 } }

    let result = try await useCase()()

    // It is settled even when the outbox itself turns out to be empty.
    #expect(result.recovered == 1)
    let reconcile = try #require(messageRepository.calls.first)
    guard case .failStaleSendingMessages = reconcile else {
      Issue.record("Expected the reconcile first, was \(reconcile)")
      return
    }
  }

  @Test(
    "should replay the messages held offline from SENDING, in the order written, beside the failed")
  func replaysHeldBesideFailed() async throws {
    // Given a failed message between two written offline and held SENDING for the connection
    let heldFirst = message("held-1", 1_000, status: .sending)
    let heldLast = message("held-3", 3_000, status: .sending)
    let failed = message("failed-2", 2_000)
    givenFailed([failed])
    givenHeld([heldFirst, heldLast])
    messages.set("failed-2", failed)
    resent.set("failed-2", sent(failed))
    messageRepository.stub { stubs in
      stubs.resendHeld = { [self] id in sent(message(id, 0)) }
    }

    // When the connection's sweep runs
    let result = try await useCase()()

    // Then all three go in the order they were written, the held ones from SENDING
    #expect(
      messageRepository.calls.filter {
        switch $0 {
        case .resendHeld, .resendMessage: true
        default: false
        }
      } == [
        .resendHeld(messageId: "held-1"), .resendMessage(messageId: "failed-2", byUser: false),
        .resendHeld(messageId: "held-3"),
      ])
    #expect(result.resent == 3)
  }

  @Test("should replay a message held while the pass was running")
  func replaysMessageHeldMeanwhile() async throws {
    // Given a first read that finds one held message and a second that finds a later one
    let first = message("held-1", 1_000, status: .sending)
    let late = message("held-2", 2_000, status: .sending)
    let reads = OSAllocatedUnfairLock(initialState: 0)
    messageRepository.stub { stubs in
      stubs.heldOfflineMessages = {
        reads.withLock { reads in
          defer { reads += 1 }
          return reads == 0 ? [first] : [first, late]
        }
      }
      stubs.resendHeld = { [self] id in sent(message(id, 0)) }
    }

    // When
    let result = try await useCase()()

    // Then each is sent once, the late one in the same pass
    #expect(
      messageRepository.calls.filter {
        if case .resendHeld = $0 { true } else { false }
      } == [.resendHeld(messageId: "held-1"), .resendHeld(messageId: "held-2")])
    #expect(result.resent == 2)
  }

  @Test("should settle SENDING rows whatever their age in the first sweep of the process only")
  func firstSweepSettlesAnyAge() async throws {
    let sweep = useCase()

    let before = Int64(Date().timeIntervalSince1970 * 1_000)
    _ = try await sweep()
    _ = try await sweep()

    // Then the first read every row as stale, the second only those past the timeout
    let bounds = messageRepository.calls.compactMap { call -> Int64? in
      if case .failStaleSendingMessages(let olderThan) = call { olderThan } else { nil }
    }
    #expect(bounds.count == 2)
    #expect(bounds[0] >= before)
    #expect(bounds[1] <= before - RetryFailedMessagesUseCase.staleSendingTimeoutMs + 5_000)
  }

  @Test("should read the rows stranded in SENDING, then the failed ones, then the held ones")
  func readOrder() async throws {
    _ = try await useCase()()

    let reads = messageRepository.calls.map { call -> String in
      switch call {
      case .failStaleSendingMessages: "stale"
      case .getFailedMessages: "failed"
      case .heldOfflineMessages: "held"
      default: "other"
      }
    }
    #expect(Array(reads.prefix(3)) == ["stale", "failed", "held"])
  }

  @Test("should stop the pass and charge nobody when the connection drops mid-sweep")
  func connectionDrop() async throws {
    // Three queued messages and a connection that dies on the first send.
    let queued = [
      message(Self.oldestId, 1_000), message("message-second", 2_000),
      message(Self.newestId, 3_000),
    ]
    givenFailed(queued)
    for message in queued { messages.set(message.id, message) }
    let webSocket = webSocketRepository
    let first = queued[0]
    messageRepository.stub { stubs in
      stubs.resendMessage = { messageId in
        guard messageId == Self.oldestId else { return nil }
        webSocket.connected = false
        return first
      }
    }
    let useCase = useCase()

    let result = try await useCase()

    // The other two are never pushed at a socket that is gone.
    #expect(result.attempted == 1)
    #expect(result.resent == 0)
    #expect(resendIds == [Self.oldestId])

    // And nobody is charged for an outage.
    for message in queued {
      #expect(useCase.hasBudgetLeft(message.id), "\(message.id) kept its budget")
    }
  }

  @Test("should charge nobody when the sweep is cancelled mid-send")
  func cancelledMidSend() async throws {
    // A send parked when the connection flaps and the caller cancels the sweep.
    let failed = message(Self.oldestId, 1_000)
    givenFailed([failed])
    messages.set(Self.oldestId, failed)
    let calls = Replies<Bool>(true, false)
    messageRepository.stub { stubs in
      stubs.resendMessage = { _ in
        if calls.next() { try await awaitCancellation() }
        return failed
      }
    }
    let useCase = useCase()
    let cancelledSweep = Task { try await useCase() }
    #expect(await waitUntil { resends(of: Self.oldestId) == 1 })

    cancelledSweep.cancel()
    await #expect(throws: CancellationError.self) { _ = try await cancelledSweep.value }

    // The lock is free again and the interrupted send cost the message nothing.
    var afterCancel: [RetryFailedMessagesUseCase.Result] = []
    for _ in 0..<Self.maxAttempts { afterCancel.append(try await useCase()) }
    #expect(
      afterCancel.allSatisfy { $0.attempted == 1 && $0.skipped == 0 },
      "Every sweep after the cancellation replays the message: \(afterCancel)")
    #expect(try await useCase().skipped == 1)
  }

  @Test("should charge a genuine failure but not the send a cancellation interrupted")
  func genuineFailureVersusCancellation() async throws {
    // The socket stays up; the oldest message fails on its own merits, and the send of the newest,
    // in another chat so the failure does not hold it back, is still in flight when each sweep is
    // cancelled.
    let oldest = message(Self.oldestId, 1_000)
    var newest = message(Self.newestId, 2_000)
    newest.conversationId = "conversation-uuid-2"
    givenFailed([oldest, newest])
    messages.set(Self.oldestId, oldest)
    messages.set(Self.newestId, newest)
    messageRepository.stub { stubs in
      stubs.resendMessage = { messageId in
        if messageId == Self.newestId { try await awaitCancellation() }
        return messageId == Self.oldestId ? oldest : nil
      }
    }
    let useCase = useCase()

    // Every sweep in the budget is cancelled mid-send.
    for attempt in 1...Self.maxAttempts {
      let sweep = Task { try await useCase() }
      #expect(await waitUntil { resends(of: Self.newestId) == attempt })
      sweep.cancel()
      _ = try? await sweep.value
    }

    // Every cancellation caught the newest message mid-send, so each one exercised the rollback
    // rather than landing before the message was charged.
    #expect(resends(of: Self.newestId) == Self.maxAttempts)

    // The genuine failure ran out of retries, and the interrupted send kept its budget.
    #expect(!useCase.hasBudgetLeft(Self.oldestId))
    #expect(useCase.hasBudgetLeft(Self.newestId))
  }

  @Test("should keep charging a message that fails while the connection is fine")
  func keepsCharging() async throws {
    let failed = message(Self.oldestId, 1_000)
    givenFailed([failed])
    messages.set(Self.oldestId, failed)
    resent.set(Self.oldestId, failed)
    let useCase = useCase()

    for _ in 0..<Self.maxAttempts { _ = try await useCase() }

    // A permanently undeliverable message still runs out of retries.
    #expect(!useCase.hasBudgetLeft(Self.oldestId))
  }

  /// One attachment message whose replays a transfer job takes and then fails for good, as against
  /// a mediator with no `blob/1`: its status is the row as the repository holds it between sweeps.
  ///
  /// - Returns: What the job's failure does: the row back to FAILED.
  private func attachmentMessageFailingInItsJob() -> @Sendable () -> Void {
    let failed = message(Self.oldestId, 1_000, type: .file)
    let status = StateValue(MessageStatus.failed)
    replays.set(Self.oldestId, .transfer)
    let current: @Sendable () -> Message = {
      var message = failed
      message.status = status.value
      return message
    }
    messageRepository.stub { stubs in
      stubs.getFailedMessages = { status.value == .failed ? [failed] : [] }
      stubs.getMessage = { $0 == Self.oldestId ? current() : nil }
      stubs.resendMessage = { messageId in
        guard messageId == Self.oldestId else { return nil }
        // Handed to a transfer job: still SENDING.
        status.value = .sending
        return current()
      }
    }
    return { status.value = .failed }
  }

  @Test(
    "should keep charging an attachment message that its transfer job fails for good after each replay"
  )
  func chargesTransferFailures() async throws {
    let jobFailsIt = attachmentMessageFailingInItsJob()
    let useCase = useCase()

    // Each replay hands it to a job, which fails it again before the next reconnect.
    var sweeps: [RetryFailedMessagesUseCase.Result] = []
    for _ in 0..<Self.maxAttempts {
      sweeps.append(try await useCase())
      jobFailsIt()
    }
    let afterCap = try await useCase()

    // Handed over is not sent, so the budget runs out as for any dead message.
    #expect(sweeps.allSatisfy { $0.attempted == 1 && $0.inTransfer == 1 && $0.resent == 0 })
    #expect(afterCap.attempted == 0)
    #expect(afterCap.skipped == 1)
    #expect(resends(of: Self.oldestId) == Self.maxAttempts)
    #expect(!useCase.hasBudgetLeft(Self.oldestId))
  }

  @Test("should keep the charge of a message still in its transfer job across a sweep")
  func keepsChargeInTransfer() async throws {
    let jobFailsIt = attachmentMessageFailingInItsJob()
    let useCase = useCase()

    // A reconnect comes while the job still holds it, every time.
    for _ in 0..<Self.maxAttempts {
      _ = try await useCase()
      _ = try await useCase()
      jobFailsIt()
    }

    // A sweep that finds it SENDING does not give the budget back.
    #expect(!useCase.hasBudgetLeft(Self.oldestId))
    #expect(try await useCase().skipped == 1)
  }

  @Test("should give the budget back once the transfer job sends the message")
  func budgetBackAfterTransferSends() async throws {
    // The last replay of its budget handed it to a job.
    let jobFailsIt = attachmentMessageFailingInItsJob()
    let useCase = useCase()
    for _ in 0..<(Self.maxAttempts - 1) {
      _ = try await useCase()
      jobFailsIt()
    }
    _ = try await useCase()
    #expect(!useCase.hasBudgetLeft(Self.oldestId))

    // The job sends it.
    let sentMessage = sent(message(Self.oldestId, 1_000))
    messageRepository.stub { stubs in
      stubs.getMessage = { $0 == Self.oldestId ? sentMessage : nil }
    }
    _ = try await useCase()

    // A message that fails again much later starts over.
    #expect(useCase.hasBudgetLeft(Self.oldestId))
  }

  // MARK: Replays deferred to the foreground (docs/protocols/attachments.md, "Lifetimes")

  /// A failed attachment message whose replay `replay` says what it needs; its resend hands it to a
  /// job.
  private func failedAttachmentMessage(_ id: String, _ timestamp: Int64, _ replay: OutboxReplay)
    -> Message
  {
    let failed = message(id, timestamp, type: .file)
    replays.set(id, replay)
    messages.set(id, failed)
    var handedOver = failed
    handedOver.status = replay == .send ? .sent : .sending
    resent.set(id, handedOver)
    return failed
  }

  @Test(
    "should leave a replay that needs an upload in the background as it is, not attempted and its budget untouched"
  )
  func backgroundTransferLeft() async throws {
    // The app is in the background, as when the socket outlived the user leaving the app.
    visibility.visible = false
    let failed = failedAttachmentMessage(Self.oldestId, 1_000, .transfer)
    givenFailed([failed])
    let useCase = useCase()

    // Swept more often than the budget allows.
    var results: [RetryFailedMessagesUseCase.Result] = []
    for _ in 0...Self.maxAttempts { results.append(try await useCase()) }

    // Never handed to a job, and never charged.
    #expect(results.allSatisfy { $0.attempted == 0 && $0.deferred == 1 && $0.skipped == 0 })
    #expect(resendIds.isEmpty)
    #expect(useCase.hasBudgetLeft(Self.oldestId))
  }

  @Test("should hand a replay that needs an upload to the transfer layer while the app is visible")
  func visibleTransfer() async throws {
    let failed = failedAttachmentMessage(Self.oldestId, 1_000, .transfer)
    givenFailed([failed])

    let result = try await useCase()()

    #expect(result.attempted == 1)
    #expect(result.inTransfer == 1)
    #expect(result.deferred == 0)
    #expect(resendIds == [Self.oldestId])
  }

  @Test(
    "should replay an attachment message whose items are all uploaded in the background like a text"
  )
  func uploadedInBackground() async throws {
    // No job needed: its descriptor goes with the outbox.
    visibility.visible = false
    let uploaded = failedAttachmentMessage(Self.oldestId, 1_000, .send)
    let toUpload = failedAttachmentMessage(Self.newestId, 2_000, .transfer)
    givenFailed([uploaded, toUpload])

    let result = try await useCase()()

    // The uploaded one is sent; no replay started a job in the background.
    #expect(result.attempted == 1)
    #expect(result.resent == 1)
    #expect(result.deferred == 1)
    #expect(resendIds == [Self.oldestId])
  }

  @Test("should leave a replay past its window FAILED for the user's Resend, charging nothing")
  func expiredLeft() async throws {
    let failed = failedAttachmentMessage(Self.oldestId, 1_000, .expired)
    givenFailed([failed])
    let useCase = useCase()

    let result = try await useCase()

    // The outbox never sends it again: only a Resend does, as a new message.
    #expect(result.attempted == 0)
    #expect(result.expired == 1)
    #expect(resendIds.isEmpty)
    #expect(useCase.hasBudgetLeft(Self.oldestId))
  }

  @Test("should replay what it deferred once the app returns to the foreground, and only that")
  func replaysDeferredInForeground() async throws {
    // A sweep in the background deferred one replay, and a text failed on its own merits.
    visibility.visible = false
    let text = message(Self.newestId, 2_000)
    let failed = failedAttachmentMessage(Self.oldestId, 1_000, .transfer)
    givenFailed([failed, text])
    messages.set(Self.newestId, text)
    resent.set(Self.newestId, text)
    let useCase = useCase()
    #expect(try await useCase().deferred == 1)
    #expect(resends(of: Self.oldestId) == 0)
    let watching = Task { try await useCase.replayDeferredUntilCancelled() }
    #expect(await waitUntil { visibility.readerCount == 1 })

    // The app comes back.
    visibility.visible = true
    visibility.emitStart()

    // The deferred replay goes to its job now; the text waits for the next sweep.
    #expect(await waitUntil { resends(of: Self.oldestId) == 1 })
    #expect(resends(of: Self.newestId) == 1)
    #expect(try await useCase().deferred == 0)
    watching.cancel()
    _ = try? await watching.value
  }

  @Test("should replay nothing at a foreground start when nothing was deferred")
  func nothingDeferred() async throws {
    givenFailed([message(Self.oldestId, 1_000)])
    let useCase = useCase()
    let watching = Task { try await useCase.replayDeferredUntilCancelled() }
    #expect(await waitUntil { visibility.readerCount == 1 })

    visibility.emitStart()
    // Nothing to wait for: a start with nothing deferred reads nothing.
    try await Task.sleep(for: .milliseconds(100))

    #expect(failedReads == 0)
    #expect(resendIds.isEmpty)
    watching.cancel()
    _ = try? await watching.value
  }

  @Test("should run a sweep that comes while a deferred replay runs, after it")
  func sweepAfterDeferredReplay() async throws {
    // A deferred replay held inside its resend.
    visibility.visible = false
    let failed = failedAttachmentMessage(Self.oldestId, 1_000, .transfer)
    givenFailed([failed])
    let useCase = useCase()
    _ = try await useCase()
    let held = TestGate()
    var handedOver = failed
    handedOver.status = .sending
    let inTransfer = handedOver
    messageRepository.stub { stubs in
      stubs.resendMessage = { _ in
        try await held.wait()
        return inTransfer
      }
    }
    let watching = Task { try await useCase.replayDeferredUntilCancelled() }
    #expect(await waitUntil { visibility.readerCount == 1 })
    visibility.visible = true
    visibility.emitStart()
    #expect(await waitUntil { resends(of: Self.oldestId) == 1 })

    // A reconnect's sweep arrives meanwhile.
    let sweep = Task { try await useCase() }
    try await Task.sleep(for: .milliseconds(20))
    held.open()

    // It is not dropped as a duplicate of the deferred replay.
    #expect(try await sweep.value.inTransfer == 1)
    watching.cancel()
    _ = try? await watching.value
  }

  @Test("should survive a repository failure without taking the connection down with it")
  func survivesRepositoryFailure() async throws {
    messageRepository.stub { stubs in
      stubs.getFailedMessages = { throw TestFailure("database locked") }
    }

    let result = try await useCase()()

    // The sweep swallows it: a broken outbox must not break reconnection.
    #expect(result == RetryFailedMessagesUseCase.Result(attempted: 0, resent: 0, skipped: 0))
  }

  // MARK: - The sends held for an update

  private var staleSweeps: [Int64] {
    messageRepository.calls.compactMap { call in
      if case .failStaleSendingMessages(let olderThan) = call { olderThan } else { nil }
    }
  }

  @Test("should release the held sends, of any age, when the mediator takes the build again")
  func releasesHeldSends() async throws {
    // Given - the mediator refused this build, and the use case watches it
    let useCase = useCase()
    let watching = Task { try await useCase.releaseHeldUntilCancelled() }
    defer { watching.cancel() }
    webSocketRepository.updateRequired = UpdateRequired(minClient: 99)
    try await Task.sleep(for: .milliseconds(50))
    #expect(staleSweeps.isEmpty)

    // When - the refusal lifts
    webSocketRepository.updateRequired = nil

    // Then - one pass settles every SENDING row nothing is sending, whatever its age
    #expect(await waitUntil { staleSweeps.count == 1 })
    #expect(failedReads == 1)
  }

  @Test("should release nothing when the mediator never asked for an update")
  func releasesNothingWithoutARefusal() async throws {
    // Given
    let useCase = useCase()
    let watching = Task { try await useCase.releaseHeldUntilCancelled() }
    defer { watching.cancel() }

    // When - the value is nil from the start, and stays nil
    try await Task.sleep(for: .milliseconds(100))

    // Then
    #expect(staleSweeps.isEmpty)
    #expect(failedReads == 0)
  }
}
