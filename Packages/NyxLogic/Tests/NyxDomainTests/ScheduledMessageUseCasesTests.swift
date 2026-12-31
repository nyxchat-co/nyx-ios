import NyxFoundation
import NyxLogicTestSupport
import Testing

@testable import NyxDomain

/// Scheduling a text, and changing or ending a scheduled message from its menu: the port of
/// nyx-android's `ScheduleMessageUseCaseTest` and `ScheduledMessageUseCasesTest`.
@Suite(.timeLimit(.minutes(1)))
struct ScheduledMessageUseCasesTests {
  private let messages = FakeMessageRepository()
  private let scheduled = FakeScheduledMessageRepository()
  private let clock = FixedClock(now: 1_000)

  private func chat(_ type: ConversationType?, _ status: ConversationStatus = .active) {
    let conversation = type.map {
      Conversation(
        id: "c", name: nil, participants: [], lastMessage: nil, unreadCount: 0, isPinned: false,
        createdAt: 0, updatedAt: 0, type: $0, status: status, avatarUrl: nil)
    }
    messages.stub { $0.getConversationById = { _ in conversation } }
  }

  private func waiting(_ id: String = "m", at: Int64 = 5_000, content: String = "hello") -> Message
  {
    Message(
      id: id, conversationId: "c", senderId: "me", content: content, timestamp: at,
      status: .scheduled, type: .text, scheduledAt: at)
  }

  private func validationField(_ work: () async throws -> some Any) async -> String?? {
    do {
      _ = try await work()
      return nil
    } catch AppError.validationError(_, _, let field, _) {
      return .some(field)
    } catch {
      return nil
    }
  }

  // MARK: Scheduling

  @Test("stores a scheduled message at its time, in its time order, and sends nothing")
  func storesWithItsTime() async throws {
    chat(.direct)
    let useCase = ScheduleMessageUseCase(
      messageRepository: messages, scheduled: scheduled, clock: clock)

    let stored = try await useCase(
      ScheduleMessageParams(conversationId: "c", content: "Good morning", senderId: "me", at: 5_000)
    )

    #expect(stored.status == .scheduled)
    #expect(stored.scheduledAt == 5_000)
    #expect(stored.timestamp == 5_000)
    #expect(scheduled.rows == [stored])
    #expect(scheduled.claims.isEmpty)
  }

  @Test(
    "refuses a time that is not ahead, a chat that takes none, and a text over the budget, and stores nothing",
    arguments: [
      (ConversationType.direct, 1_000 as Int64, "Hi", ScheduleMessageUseCase.fieldTime as String?),
      (.direct, 999, "Hi", ScheduleMessageUseCase.fieldTime),
      (.whistle, 5_000, "Hi", ScheduleMessageUseCase.fieldConversation),
      (.noteToSelf, 5_000, "Hi", ScheduleMessageUseCase.fieldConversation),
      (.direct, 5_000, String(repeating: "x", count: 200_000), nil),
    ])
  func refuses(type: ConversationType, at: Int64, content: String, field: String?) async {
    chat(type)
    let useCase = ScheduleMessageUseCase(
      messageRepository: messages, scheduled: scheduled, clock: clock)

    let refused = await validationField {
      try await useCase(
        ScheduleMessageParams(conversationId: "c", content: content, senderId: "me", at: at))
    }

    #expect(refused == .some(field))
    #expect(scheduled.rows.isEmpty)
  }

  @Test("refuses a chat that is gone")
  func refusesAGoneChat() async {
    chat(nil)
    let useCase = ScheduleMessageUseCase(
      messageRepository: messages, scheduled: scheduled, clock: clock)

    let refused = await validationField {
      try await useCase(
        ScheduleMessageParams(conversationId: "c", content: "Hi", senderId: "me", at: 5_000))
    }

    #expect(refused == .some(ScheduleMessageUseCase.fieldConversation))
  }

  // MARK: Changing and ending

  @Test("moves to a time ahead and refuses one that is not")
  func reschedules() async throws {
    scheduled.rows = [waiting()]
    let reschedule = RescheduleMessageUseCase(scheduled: scheduled, clock: clock)

    #expect(try await reschedule("m", at: 9_000) == .done)
    #expect(scheduled.rows.map(\.scheduledAt) == [9_000])
    let refused = await validationField { try await reschedule("m", at: 1_000) }
    #expect(refused == .some(ScheduleMessageUseCase.fieldTime))
    #expect(scheduled.rows.map(\.scheduledAt) == [9_000])
  }

  @Test("says gone for a message that was sent or deleted meanwhile")
  func saysGone() async throws {
    scheduled.rows = [waiting()]
    _ = try await scheduled.sendScheduled("m", at: 2_000)

    #expect(
      try await RescheduleMessageUseCase(scheduled: scheduled, clock: clock)("m", at: 9_000)
        == .gone)
    #expect(
      try await EditScheduledMessageUseCase(scheduled: scheduled)(
        "m", text: "text", hasAttachments: false) == .gone)
    #expect(try await CancelScheduledMessageUseCase(scheduled: scheduled)("m") == .gone)
  }

  @Test(
    "replaces the text trimmed and stripped of NUL, with a caption allowed to be empty",
    arguments: [
      ("  new text \n", false, "new text"),
      ("a\u{0}b", true, "ab"),
      ("", true, ""),
      ("  ", true, ""),
    ])
  func editsText(text: String, hasAttachments: Bool, stored: String) async throws {
    scheduled.rows = [waiting()]

    let change = try await EditScheduledMessageUseCase(scheduled: scheduled)(
      "m", text: text, hasAttachments: hasAttachments, viewOnce: false)

    #expect(change == .done)
    #expect(scheduled.rows.map(\.content) == [stored])
  }

  @Test(
    "refuses an empty text, a text over the budget, a long caption and a caption on view once",
    arguments: [
      ("   ", false, false, nil as String?),
      (String(repeating: "x", count: 200_000), false, false, nil),
      (
        String(repeating: "x", count: AppConstants.Validation.maxMessageLength + 1), true, false,
        SendAttachmentsUseCase.fieldCaption
      ),
      ("a line", true, true, SendAttachmentsUseCase.fieldCaption),
    ])
  func refusesAnEdit(text: String, hasAttachments: Bool, viewOnce: Bool, field: String?) async {
    scheduled.rows = [waiting()]
    let edit = EditScheduledMessageUseCase(scheduled: scheduled)

    let refused = await validationField {
      try await edit("m", text: text, hasAttachments: hasAttachments, viewOnce: viewOnce)
    }

    #expect(refused == .some(field))
    #expect(scheduled.rows.map(\.content) == ["hello"])
  }

  @Test("deletes a scheduled message")
  func cancels() async throws {
    scheduled.rows = [waiting()]

    #expect(try await CancelScheduledMessageUseCase(scheduled: scheduled)("m") == .done)

    #expect(scheduled.rows.isEmpty)
  }

  @Test("sends now through the pass that sends what is due, once")
  func sendsNow() async throws {
    scheduled.rows = [waiting()]
    let sendNow = SendScheduledNowUseCase(
      sendDue: SendDueScheduledMessagesUseCase(
        session: FakeSessionUsable(), scheduled: { [scheduled] in scheduled },
        clock: clock, spread: { _ in }))

    #expect(try await sendNow("m") == .done)
    #expect(try await sendNow("m") == .gone)
  }
}
