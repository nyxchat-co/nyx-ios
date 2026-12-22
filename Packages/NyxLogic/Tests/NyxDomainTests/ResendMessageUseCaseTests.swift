import NyxFoundation
import NyxLogicTestSupport
import Testing

@testable import NyxDomain

/// `ResendMessageUseCase`: nyx-android's `ResendMessageUseCaseTest`.
///
/// Two contracts are pinned here: a message that is not waiting to be resent is left alone, so the
/// automatic sweep and a user tap landing together cannot put two copies on the wire; and an
/// explicit request is always honoured, because the budget that stops the sweep replaying a dead
/// message belongs to `RetryFailedMessagesUseCase`, not to the retry button.
@Suite(.timeLimit(.minutes(1)))
struct ResendMessageUseCaseTests {
  private static let messageId = "message-uuid-1"
  private static let conversationId = "conversation-uuid-1"

  private let messageRepository = FakeMessageRepository()

  private func useCase() -> ResendMessageUseCase {
    ResendMessageUseCase(messageRepository: messageRepository)
  }

  private func message(_ status: MessageStatus) -> Message {
    Message(
      id: Self.messageId, conversationId: Self.conversationId,
      senderId: "did:key:zSenderDid00000000000", content: "zdravo", timestamp: 1_000,
      status: status, type: .text)
  }

  private func given(stored: MessageStatus, resent: MessageStatus? = nil) {
    let stored = message(stored)
    let resent = resent.map(message)
    messageRepository.stub { stubs in
      stubs.getMessage = { $0 == Self.messageId ? stored : nil }
      stubs.resendMessage = { $0 == Self.messageId ? resent : nil }
    }
  }

  private var resends: Int {
    messageRepository.calls.filter {
      if case .resendMessage(Self.messageId, _) = $0 { true } else { false }
    }.count
  }

  @Test("should report success when the failed message goes out")
  func success() async throws {
    given(stored: .failed, resent: .sent)

    let result = try await useCase()(Self.messageId)

    #expect((try? result.get()) != nil, "Expected success but was \(result)")
    #expect(resends == 1)
  }

  @Test("should send the outbox's replay as written earlier and the user's Retry as a send of now")
  func replayAndRetry() async throws {
    given(stored: .failed, resent: .sent)

    _ = try await useCase().replay(Self.messageId)
    _ = try await useCase()(Self.messageId)

    #expect(
      messageRepository.calls.compactMap {
        if case .resendMessage(_, let byUser) = $0 { byUser } else { nil }
      } == [false, true])
  }

  @Test("should tell a message sent from one handed to a transfer job")
  func inTransfer() async throws {
    // An attachment message with an item still to upload comes back SENDING.
    given(stored: .failed, resent: .sending)

    let handedOver = try await useCase()(Self.messageId)

    // Not a failure, and not sent either: the job can still fail it.
    #expect((try? handedOver.get()) == .inTransfer)

    // And a message that went out is sent.
    given(stored: .failed, resent: .sent)
    let sent = try await useCase()(Self.messageId)
    #expect((try? sent.get()) == .sent)
  }

  @Test("should send a message held offline from SENDING and read its outcome like a resend's")
  func resendsHeld() async throws {
    let outcomes: [(settled: MessageStatus?, expected: ResendMessageUseCase.Outcome?)] = [
      (.sent, .sent), (.delivered, .sent), (.sending, .inTransfer), (.failed, nil), (nil, nil),
    ]
    for (settled, expected) in outcomes {
      let after = settled.map(message)
      messageRepository.stub { $0.resendHeld = { _ in after } }

      let result = try await useCase().resendHeld(Self.messageId)

      #expect((try? result.get()) == expected, "settled \(String(describing: settled))")
    }
    // It is claimed from SENDING by the repository: the use case reads nothing first
    #expect(messageRepository.calls.allSatisfy { $0 == .resendHeld(messageId: Self.messageId) })
  }

  @Test("should report success when a receipt settles the message before the claim")
  func receiptBeforeClaim() async throws {
    // The recipient's receipt moves the row FAILED -> DELIVERED between the pre-read and the
    // repository's claim, so the claim hands it back without going on the wire.
    given(stored: .failed, resent: .delivered)

    let result = try await useCase()(Self.messageId)

    // Delivered is what the retry was for, and nothing else was sent.
    #expect((try? result.get()) != nil, "Expected success but was \(result)")
    #expect(
      messageRepository.calls == [
        .getMessage(messageId: Self.messageId),
        .resendMessage(messageId: Self.messageId, byUser: true),
      ])
  }

  @Test("should fail without touching the socket when the message is gone")
  func gone() async throws {
    let result = try await useCase()(Self.messageId)

    #expect(throws: ResendMessageUseCase.Failure.messageGone) { try result.get() }
    #expect(resends == 0)
  }

  @Test("should refuse a message that is not waiting to be resent")
  func notWaiting() async throws {
    // The sweep and a user tap can land on the same message; the loser must no-op.
    given(stored: .sent)

    let result = try await useCase()(Self.messageId)

    #expect(throws: ResendMessageUseCase.Failure.notAwaitingRetry) { try result.get() }
    #expect(resends == 0)
  }

  @Test("should replay a group message that reached somebody to its failed recipients")
  func groupReplay() async throws {
    given(stored: .sent)
    messageRepository.stub { stubs in
      stubs.resendToFailedRecipients = { $0 == Self.messageId ? true : nil }
    }

    let result = try await useCase()(Self.messageId)

    // It went through the replay to failed recipients, never the full resend.
    #expect((try? result.get()) == .sent)
    #expect(resends == 0)
  }

  @Test("should report failure while a failed recipient is still owed a copy")
  func groupStillOwed() async throws {
    given(stored: .delivered)
    messageRepository.stub { stubs in
      stubs.resendToFailedRecipients = { $0 == Self.messageId ? false : nil }
    }

    let result = try await useCase()(Self.messageId)

    // The sweep keeps it charged and listed.
    #expect(throws: ResendMessageUseCase.Failure.notDeliveredToEveryRecipient) {
      try result.get()
    }
  }

  @Test("should report failure when the message comes back FAILED again")
  func failedAgain() async throws {
    given(stored: .failed, resent: .failed)

    let result = try await useCase()(Self.messageId)

    #expect(throws: ResendMessageUseCase.Failure.notDelivered) { try result.get() }
  }

  @Test("should honour every explicit request, however many times it has failed")
  func honoursEveryRequest() async throws {
    given(stored: .failed, resent: .failed)
    let useCase = useCase()

    for _ in 0..<8 { _ = try await useCase(Self.messageId) }

    // The budget that stops the automatic sweep does not silence a retry button.
    #expect(resends == 8)
  }

  @Test("should fail a blank id without a lookup")
  func blankId() async throws {
    let result = try await useCase()("  ")

    #expect(throws: ResendMessageUseCase.Failure.messageIdRequired) { try result.get() }
    #expect(messageRepository.calls.isEmpty)
  }

  @Test(
    "no log line of a failed resend carries a DID, the failure's text or a throwable, and a cancellation is rethrown"
  )
  func repositoryErrors() async throws {
    let logSink = RecordingLogSink()
    let useCase = ResendMessageUseCase(
      messageRepository: messageRepository,
      log: NyxLog(.chat, sink: logSink, debugLevelsEnabled: true))
    messageRepository.stub { stubs in
      stubs.getMessage = { _ in
        throw TestFailure("Packing error: unknown recipient did:key:zRecipient000")
      }
    }

    let result = try await useCase(Self.messageId)

    #expect(throws: TestFailure("Packing error: unknown recipient did:key:zRecipient000")) {
      try result.get()
    }
    #expect(logSink.messages(at: .warning) == ["Resend failed: TestFailure"])
    #expect(logSink.messages.allSatisfy { !$0.contains("did:") && !$0.contains("Packing error") })

    messageRepository.stub { stubs in
      stubs.getMessage = { _ in throw CancellationError() }
    }
    await #expect(throws: CancellationError.self) { _ = try await useCase(Self.messageId) }
  }
}
