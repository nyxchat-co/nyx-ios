import Foundation
import NyxDomain
import NyxFoundation
import NyxNetwork
import NyxPersistence
import NyxProtocol
import NyxTestSupport
import Testing
import os

@testable import NyxAttachments
@testable import NyxData

/// The tests of `MessageRepositoryImplAttachmentTests` on resend; group replays; delete; fixtures.
extension MessageRepositoryImplAttachmentTests {
  // MARK: - resend

  @Test("should send the descriptor at once on a resend whose items are uploaded")
  func resendsUploadedAtOnce() async throws {
    // Given
    session()
    try await uploadedMessage(Self.directID, status: .failed)
    transfers.resendStep = .dispatch

    // When
    let resent = try await repository.resendMessage(messageId: Self.messageID)

    // Then - claimed, then the descriptor, not the caption as a text
    #expect(resent?.status == .sent)
    #expect(packed.map(\.type) == [Self.attachmentType])
  }

  @Test(
    "should send the descriptor once when the transfer layer dispatches while a resend is sending it"
  )
  func sendsOnceWhileResendSends() async throws {
    // Given - a resend of an uploaded message, held mid-pack
    session()
    try await uploadedMessage(Self.directID, status: .failed)
    transfers.resendStep = .dispatch
    let packing = TestGate()
    let gate = TestGate()
    navia.answer { pack in
      packing.open()
      try await gate.wait()
      return "forward:\(pack.to)"
    }
    let repository = repository
    let resend = Task { try await repository.resendMessage(messageId: Self.messageID) }
    try await packing.wait()

    // When - a transfer pass finds the row SENDING with every item uploaded while the resend
    // still holds it (the gate keeps the resend mid-pack until the pass has answered)
    let dispatched = try await repository.dispatchUploaded(Self.messageID)

    // Then - the pass sends nothing and leaves the row to the resend
    #expect(dispatched?.status == .sending)
    gate.open()

    // And - one descriptor on the wire, from the resend
    #expect(try await resend.value?.status == .sent)
    #expect(packed.count == 1)
    #expect(packed.map(\.type) == [Self.attachmentType])
  }

  @Test(
    "should hand a resend with an item still to upload to the transfer layer, sending nothing now")
  func handsResendToTransfers() async throws {
    // Given
    try await uploadedMessage(Self.directID, status: .failed)
    transfers.resendStep = .transfer

    // When
    let resent = try await repository.resendMessage(messageId: Self.messageID)

    // Then
    #expect(resent?.status == .sending)
    #expect(packed.isEmpty)
    #expect(transfers.calls.contains(.resend(Self.messageID)))
  }

  @Test(
    "should hand on a resend that goes by itself as one that takes its turn, the user's Retry not",
    arguments: [false, true])
  func resendByItselfTakesTurns(byUser: Bool) async throws {
    // Given
    try await uploadedMessage(Self.directID, status: .failed)
    transfers.resendStep = .transfer

    // When
    _ = try await repository.resendMessage(messageId: Self.messageID, byUser: byUser)

    // Then
    #expect(transfers.inTurn == [!byUser])
  }

  @Test("should put a resend whose blob passed its replay window after the check back to FAILED")
  func putsExpiredResendBack() async throws {
    // Given - the window runs out between the check and the claim
    try await uploadedMessage(Self.directID, status: .failed)
    transfers.resendStep = .expired

    // When
    let resent = try await repository.resendMessage(messageId: Self.messageID)

    // Then - the same message, FAILED, and nothing sent
    #expect(resent?.id == Self.messageID)
    #expect(resent?.status == .failed)
    #expect(packed.isEmpty)
    #expect(!transfers.calls.contains(.resendAsNew(Self.messageID)))
  }

  @Test(
    "should send a message again as a new one when its blob lapsed while it waited for the other side"
  )
  func sendsLapsedWaitingMessageAsNew() async throws {
    try await uploadedMessage(Self.directID, status: .sending)
    transfers.resendStep = .expired

    _ = try await repository.resend(Self.messageID, claimFrom: MessageRepositoryImpl.flushFrom)

    #expect(transfers.calls.contains(.resendAsNew(Self.messageID)))
  }

  /// A `FAILED` message whose item was uploaded 30 days before `now`, as the app leaves it: no
  /// source, this device's copy on disk.
  func expiredMessage(_ conversationId: String = directID, now: Int64) async throws {
    try await db.store(Self.message(conversationId, .failed, "The second page"))
    var item = Self.uploadedItem()
    item.uploadedAt = now - 30 * Self.day
    try await attachments.insertAttachments([item])
    try ciphertextFile(attachmentsDir, "a.nyxb", 10)
  }

  /// The ids of the messages of `conversationId`, as its first page shows them.
  func messageIds(_ conversationId: String) async throws -> [String] {
    let messages = try await NyxTestSupport.first(
      db.messages.getMessagesForConversation(conversationId))
    return (messages ?? []).map(\.id)
  }

  @Test("should send a resend past its replay window as a new message in the old one's place")
  func resendsPastWindowAsNew() async throws {
    // Given - uploaded 30 days ago; its source went at encryption, and this device kept its copy
    let now = 1 + 30 * Self.day
    try await expiredMessage(now: now)
    let scheduler = FakeTransferScheduler()
    let repository = realTransfers(now: now, scheduler: scheduler)

    // When
    let resent = try #require(try await repository.resendMessage(messageId: Self.messageID))

    // Then - a new message, with a new id and new items, handed to a new preparation and upload
    #expect(resent.id != Self.messageID)
    #expect(resent.status == .sending)
    #expect(resent.content == "The second page")
    #expect(resent.timestamp == now)
    let items = try await attachments.getAttachmentsForMessage(resent.id)
    #expect(items.count == 1)
    let item = try #require(items.first)
    #expect(item.id != Self.itemID)
    #expect(item.transferState == TransferState.preparing.rawValue)
    #expect(item.sourceUri == "a.nyxb", "encrypted again from this device's copy")
    #expect(item.digest == nil)
    #expect(item.blobId == nil)
    #expect(scheduler.scheduled.count == 1)
    // ...the conversation moved to it, as for any new message
    #expect(try await db.conversations.getConversationById(Self.directID)?.timestamp == now)
    // ...the old one gone, and nothing on the wire
    #expect(try await status() == nil)
    #expect(try await messageIds(Self.directID) == [resent.id])
    #expect(packed.isEmpty)
  }

  @Test("should make one new message however often a message past its window is resent")
  func makesOneNewMessage() async throws {
    // Given
    let now = 1 + 30 * Self.day
    try await expiredMessage(now: now)
    let scheduler = FakeTransferScheduler()
    let repository = realTransfers(now: now, scheduler: scheduler)

    // When - Retry, then Retry again on the same bubble
    let first = try await repository.resendMessage(messageId: Self.messageID)
    let second = try await repository.resendMessage(messageId: Self.messageID)

    // Then - one new message, one upload, and nothing for the second tap
    let made = try #require(first)
    #expect(second == nil)
    #expect(try await messageIds(Self.directID) == [made.id])
    #expect(scheduler.scheduled.count == 1)
    #expect(packed.isEmpty)
  }

  @Test(
    "should leave a failed attachment message in a group we left as it is on a resend, uploading nothing"
  )
  func leavesResendInLeftGroup() async throws {
    // Given - the group was left after the message failed
    try await uploadedMessage(Self.groupID, status: .failed)
    try await db.conversations.updateStatus(
      conversationId: Self.groupID, status: ConversationStatus.closed.rawValue)
    transfers.resendStep = .transfer

    // When - Retry on its tile
    let resent = try await repository.resendMessage(messageId: Self.messageID)

    // Then - the same message, still FAILED, and the transfer layer never asked to upload
    #expect(resent?.id == Self.messageID)
    #expect(resent?.status == .failed)
    #expect(try await status() == MessageStatus.failed.rawValue)
    #expect(!transfers.calls.contains(.resend(Self.messageID)))
    #expect(!transfers.calls.contains(.resendAsNew(Self.messageID)))
    #expect(packed.isEmpty)
  }

  @Test("should make no new message for a resend past its replay window in a group we left")
  func makesNoNewMessageInLeftGroup() async throws {
    // Given - uploaded 30 days ago into a group we have since left
    let now = 1 + 30 * Self.day
    try await expiredMessage(Self.groupID, now: now)
    try await db.conversations.updateStatus(
      conversationId: Self.groupID, status: ConversationStatus.closed.rawValue)
    let listedAt = try await db.conversations.getConversationById(Self.groupID)?.timestamp
    let scheduler = FakeTransferScheduler()
    let repository = realTransfers(now: now, scheduler: scheduler)

    // When
    let resent = try await repository.resendMessage(messageId: Self.messageID)

    // Then - the old message stays, FAILED, alone in the conversation, and nothing is prepared
    #expect(resent?.id == Self.messageID)
    #expect(resent?.status == .failed)
    #expect(try await messageIds(Self.groupID) == [Self.messageID])
    #expect(scheduler.scheduled.isEmpty)
    #expect(try await db.conversations.getConversationById(Self.groupID)?.timestamp == listedAt)
    #expect(packed.isEmpty)
  }

  // MARK: - group replays

  @Test("should replay a group message to every member under its id, each with the descriptor")
  func replaysGroupMessage() async throws {
    // Given - a group of three other members
    session(.push)
    groups.stub { $0.getOtherMemberDids = { _ in [Self.carolDID, Self.daveDID, Self.erinDID] } }
    try await uploadedMessage(Self.groupID, status: .failed)
    transfers.resendStep = .dispatch

    // When - the outbox replays it within its window
    let resent = try await repository.resendMessage(messageId: Self.messageID)

    // Then - every member, under the one id, through the group fan-out
    #expect(resent?.status == .sent)
    let byRecipient = byRecipient
    #expect(Set(byRecipient.keys) == [Self.carolDID, Self.daveDID, Self.erinDID])
    #expect(Set(packed.map(\.id)) == [Self.messageID])
    for member in [Self.carolDID, Self.daveDID, Self.erinDID] {
      #expect(byRecipient[member]?.optString("type") == Self.attachmentType, "\(member)")
      #expect(
        byRecipient[member]?.optJSONObject("body")?.optJSONArray("items")?.optJSONObject(0)?
          .optString("blob") == testBlobID, "\(member)")
    }
    #expect(
      sentMessages == [
        "forward:\(Self.carolDID)", "forward:\(Self.daveDID)", "forward:\(Self.erinDID)",
      ])
    #expect(navia.inserts.isEmpty)
  }

  @Test("should resend a text as a text")
  func resendsTextAsText() async throws {
    // Given - no attachment rows
    session()
    var text = Self.message(Self.directID, .failed, "zdravo")
    text.type = .text
    try await db.store(text)

    // When
    _ = try await repository.resendMessage(messageId: Self.messageID)

    // Then
    #expect(packed.map(\.type) == [DIDCommType.basicMessage.rawValue])
    #expect(!transfers.calls.contains(.resend(Self.messageID)))
  }

  // MARK: - delete

  @Test("should delete the conversation's attachment files once its rows are gone")
  func deletesConversationFiles() async throws {
    // Given
    try await uploadedMessage(Self.directID)
    let file = try ciphertextFile(attachmentsDir, "a.nyxb", 100)
    let other = try ciphertextFile(attachmentsDir, "other.nyxb", 100)

    // When
    try await repository.deleteConversation(Self.directID)

    // Then - its files only, and no blob deleted on the mediator
    #expect(!Self.exists(file))
    #expect(Self.exists(other))
    #expect(try await attachments.getAttachment(Self.itemID) == nil)
    #expect(!transfers.calls.contains(.cancel(Self.messageID)))
    #expect(navia.packs.isEmpty)
  }

  @Test(
    "should let go of the picked sources of the conversation's items not yet encrypted once its rows are gone"
  )
  func releasesPickedSources() async throws {
    // Given - a camera recording and a picked photo still preparing, an item encrypted, and an
    // item of another conversation still preparing
    try await db.store(Self.message(Self.directID, .sending, ""))
    var elsewhere = Self.message(Self.whistleID, .sending, "")
    elsewhere.id = "message-2"
    elsewhere.wireId = "message-2"
    try await db.store(elsewhere)
    try await attachments.insertAttachments([
      testItem(
        "recording", Self.messageID, .preparing, index: 0, sourceUri: Self.cameraVideoURI),
      testItem("photo", Self.messageID, .preparing, index: 1, sourceUri: "content://x/1"),
      testItem(
        "encrypted", Self.messageID, .encrypted, index: 2, localFile: "a.nyxb",
        blobKey: Self.key, digest: Self.digest),
      testItem("elsewhere", "message-2", .preparing, sourceUri: "content://x/2"),
    ])

    // When
    try await repository.deleteConversation(Self.directID)

    // Then - this conversation's sources only
    #expect(Set(sources.released) == [Self.cameraVideoURI, "content://x/1"])
    #expect(try await attachments.getAttachment("recording") == nil)
  }

  /// A message Bob sent, its one item downloaded into `localFile`.
  func receivedMessage(localFile: String) async throws {
    var received = Self.message(Self.directID, .delivered, "From Bob")
    received.senderId = Self.bobDID
    try await db.store(received)
    var item = Self.uploadedItem()
    item.transferState = TransferState.available.rawValue
    item.localFile = localFile
    item.uploadedAt = nil
    try await attachments.insertAttachments([item])
  }

  @Test("should delete only this device's copies of a received message, never its blob")
  func deletesReceivedCopiesOnly() async throws {
    // Given - a downloaded file, and a file of another message
    session(.blob)
    try await receivedMessage(localFile: "received.nyxb")
    let file = try ciphertextFile(attachmentsDir, "received.nyxb", 100)
    let partial = try ciphertextFile(attachmentsDir, "received.nyxb.part", 100)
    let other = try ciphertextFile(attachmentsDir, "other.nyxb", 100)

    // When
    try await repository.deleteMessage(messageId: Self.messageID)

    // Then - its files and item rows go, the row stays without its content
    #expect(!Self.exists(file))
    #expect(!Self.exists(partial))
    #expect(Self.exists(other))
    #expect(try await attachments.getAttachmentsForMessage(Self.messageID).isEmpty)
    #expect(try await db.messages.getMessageById(Self.messageID)?.content == "")
    // ...and nothing reaches the mediator: the blob is the sender's, and other members may still
    // fetch it
    #expect(!transfers.calls.contains(.cancel(Self.messageID)))
    #expect(navia.packs.isEmpty)
    #expect(sentMessages.isEmpty)
  }

  @Test("should delete only this device's copies of a message whose descriptor left")
  func deletesCopiesOfDeliveredMessage() async throws {
    // Given
    try await uploadedMessage(Self.directID, status: .delivered)
    let file = try ciphertextFile(attachmentsDir, "a.nyxb", 100)

    // When
    try await repository.deleteMessage(messageId: Self.messageID)

    // Then
    #expect(!Self.exists(file))
    #expect(try await attachments.getAttachmentsForMessage(Self.messageID).isEmpty)
    #expect(!transfers.calls.contains(.cancel(Self.messageID)))
    #expect(navia.packs.isEmpty)
  }

  @Test("should cancel a message whose descriptor never left when it is deleted")
  func cancelsUnsentMessageOnDelete() async throws {
    // Given
    try await uploadedMessage(Self.directID, status: .failed)
    transfers.cancelAnswer = true

    // When
    try await repository.deleteMessage(messageId: Self.messageID)

    // Then - the cancel deletes its blobs, then its rows and files
    #expect(transfers.calls.contains(.cancel(Self.messageID)))
  }

  // MARK: - fixtures

  static func exists(_ file: URL) -> Bool {
    FileManager.default.fileExists(atPath: file.path(percentEncoded: false))
  }

  static func message(_ conversationId: String, _ status: MessageStatus, _ caption: String)
    -> Message
  {
    Message(
      id: messageID, conversationId: conversationId,
      senderId: conversationId == groupID ? ourGroupDID : ourDID, content: caption,
      timestamp: 1_000, status: status, type: .file)
  }

  static func pairwise(_ id: String, _ type: ConversationType) -> ConversationRecord {
    conversationRecord(
      id: id, type: type, name: "Bob",
      participants: [
        participant(ourDID, "Alice", isCurrentUser: true),
        participant(bobDID, "Bob", isCurrentUser: false),
      ])
  }

  static func group() -> ConversationRecord {
    conversationRecord(
      id: groupID, type: .group, name: "Projekat",
      participants: [participant(ourGroupDID, "Alice", isCurrentUser: true)])
  }
}
