import Foundation
import NyxDomain
import NyxPersistence
import NyxTestSupport
import Testing

@testable import NyxAttachments

extension TransferManagerTests {
  /// An item ready to upload in the whistle thread `whistle-1`, its message `org-message`.
  private func whistleSend() async throws {
    try await db.conversations.insertConversation(testConversation("whistle-1", type: .whistle))
    try await db.messages.insertMessage(
      testMessage("org-message", status: .sending, conversationId: "whistle-1"))
    try await encrypted(messageId: "org-message")
  }

  @Test("should tell the whistle lane of a send's own chat alone, as a send by hand")
  func handSendKicksItsChat() async throws {
    // Given
    try await whistleSend()

    // When
    try await manager().enqueueSend(messageId: "org-message")

    // Then
    #expect(whistleTransfers.kicked == ["whistle-1:sentByHand"])
  }

  @Test(
    "should hand over as queued what nothing in that chat asked for just now",
    arguments: ["several", "noDial", "otherEvent"])
  func sendNotByHandIsQueued(cause: String) async throws {
    // Given
    try await whistleSend()
    let manager = manager()

    // When
    switch cause {
    case "several":
      try await SendsInTurn.$active.withValue(true) {
        try await manager.enqueueSend(messageId: "org-message")
      }
    case "noDial":
      try await NoMailboxDial.$active.withValue(true) {
        try await manager.enqueueSend(messageId: "org-message")
      }
    default:
      try await MailboxReach.$current.withValue(MailboxReach(mailbox: nil)) {
        try await manager.enqueueSend(messageId: "org-message")
      }
    }

    // Then
    #expect(whistleTransfers.kicked == ["whistle-1:queued"])
  }

  @Test("should take up nothing of the whistle lane for a send of the main account or for a PIN")
  func mainWorkKicksNoWhistleChat() async throws {
    // Given
    try await message()
    try await encrypted()
    let manager = manager()

    // When
    try await manager.enqueueSend(messageId: Self.messageID)
    try await manager.rescheduleAfterPin()

    // Then - the lane reads its own queue when it resumes
    #expect(whistleTransfers.kicked.isEmpty)
    #expect(whistleTransfers.resumes == 1)
  }

  @Test("should tell the whistle lane of a send in a chat that waits for its own DID as queued")
  func waitingChatIsQueued() async throws {
    // Given - a linked device at Maximum, with no DID of its own in the chat
    try await db.insertChatWithParticipants()
    try await db.linkDevice()
    try await message()
    try await encrypted()
    let manager = manager(store: db.transferStore(atMaximum: { true }))

    // When
    try await manager.enqueueSend(messageId: Self.messageID)

    // Then - no job of the main account, and nothing of the chat goes at once
    #expect(whistleTransfers.kicked == ["\(testConversationID):queued"])
    #expect(scheduler.scheduled == [])
  }

  @Test("should reschedule at once when the level is lowered from Maximum")
  func loweredLevelReschedules() async throws {
    // Given - work that no job was made for
    try await message()
    try await encrypted()
    let (levels, level) = AsyncStream<Bool>.makeStream()
    let manager = manager(levels: levels)

    // When
    level.yield(true)
    level.yield(false)

    // Then - with no new connection and no return to the foreground
    #expect(await waitUntil { scheduler.scheduled.count == 1 })
    #expect(autoDownloads.retried == 1)
    withExtendedLifetime(manager) {}
  }

  @Test("should hand a cancelled message's chat back to the whistle lane, as queued")
  func cancelHandsTheChatBack() async throws {
    // Given - the pass that was stopped may have left other messages of the chat behind it
    try await whistleSend()

    // When
    let cancelled = try await manager().cancel(messageId: "org-message")

    // Then
    #expect(cancelled)
    #expect(whistleTransfers.kicked == ["whistle-1:queued"])
  }
}
