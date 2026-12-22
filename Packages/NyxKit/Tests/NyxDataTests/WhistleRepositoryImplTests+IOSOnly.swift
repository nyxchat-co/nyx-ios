import Foundation
import GRDB
import NyxDomain
import NyxNavia
import NyxNetwork
import NyxProtocol
import NyxTestSupport
import Testing
import os

@testable import NyxData
@testable import NyxFoundation
@testable import NyxPersistence

/// The tests of `WhistleRepositoryImplTests` on iOS only.
extension WhistleRepositoryImplTests {
  // MARK: iOS only

  /// Where an open fails after its whistle DID was made, for the link's retirement.
  enum OpenFailure: String, CaseIterable, Sendable {
    case none, pendingRecord, conversation
  }

  @Test(
    """
    an open that takes its pending record back retires the whistle's link, and a whistle that \
    opened retires none
    """,
    arguments: OpenFailure.allCases)
  func retiresTheLinkOfAFailedOpen(_ failure: OpenFailure) async throws {
    switch failure {
    case .none: break
    case .pendingRecord:
      navia.stub { $0.storeSecureData = { _, _, _ in .error(.databaseError()) } }
    case .conversation:
      messageRepository.stub { $0.createConversation = { _ in throw TestFailure("disk full") } }
    }

    let result = await open()

    if failure == .none {
      #expect(result.successValue != nil)
      #expect(wire.retired.isEmpty)
    } else {
      #expect(result.appError != nil)
      #expect(try await storage.conversations.getConversationsByType("WHISTLE").isEmpty)
      #expect(secureStore.keys.allSatisfy { $0 == WhistleRepositoryImpl.pendingIndexKey })
      #expect(wire.sent.isEmpty)
      // A link exists only once the conversation is stored: a failure after it retires the link
      #expect(
        wire.retired == (failure == .conversation ? [WhistleRepositoryImplFixture.whistleDid] : []))
    }
  }

  @Test(
    """
    a close cancelled while it waits for the link answers with the cancellation as its cause, \
    leaves nothing behind, and logs nothing
    """)
  func cancellation() async throws {
    let row = try await givenActiveThread()
    wire.parkAwaitUp = true
    let repository = self.repository

    let closing = Task {
      await repository.closeWhistle(
        conversationId: WhistleRepositoryImplFixture.conversationId, reason: .sourceLeft)
    }
    try #require(
      await waitUntil { wire.calls.contains(.wake(WhistleRepositoryImplFixture.whistleDid)) })
    closing.cancel()
    let closed = await closing.value

    #expect(closed.appError?.kind == .messageError)
    #expect(closed.appError?.cause is CancellationError)
    #expect(navia.calls.isEmpty)
    #expect(wire.sent.isEmpty && wire.retired.isEmpty)
    try await expectUntouched(row)
    #expect(logs.entries.isEmpty)
  }

  @Test(
    "an accept cancelled before its rebind throws the cancellation and keeps the whistle pending")
  func acceptCancellation() async throws {
    let row = try await givenPending()
    whistleAttachments.stub { $0.storeFromAccept = { _, _ in throw CancellationError() } }

    await #expect(throws: CancellationError.self) {
      try await repository.handleWhistleAccept(
        messageJson: WhistleRepositoryImplFixture.acceptJson())
    }

    try await expectUntouched(row)
    #expect(secureStore.value(WhistleRepositoryImplFixture.nonce) != nil)
  }

  @Test("an accept whose attachments record fails leaves the whistle pending and stores nothing")
  func acceptFailureRollsBackWhole() async throws {
    // Given a record that fails after the rebind, the status and the auto reply were written
    let row = try await givenPending()
    whistleAttachments.stub { $0.storeFromAccept = { _, _ in throw TestFailure("disk full") } }

    // When the failure is thrown, so the inbound journal keeps the frame and sends no ACK
    await #expect(throws: TestFailure.self) {
      try await repository.handleWhistleAccept(
        messageJson: WhistleRepositoryImplFixture.acceptJson(
          autoReply: WhistleRepositoryImplFixture.autoReply))
    }

    // Then the replay applies it whole: no rebind without the status, no auto reply without
    // either, the record kept, the queue not flushed
    try await expectUntouched(row)
    #expect(try await storedMessages().isEmpty)
    #expect(secureStore.value(WhistleRepositoryImplFixture.nonce) != nil)
    #expect(flushedConversations().isEmpty)
  }

  @Test("an accept whose auto reply cannot be stored leaves the whistle pending")
  func acceptAutoReplyFailureRollsBackWhole() async throws {
    let row = try await givenPending()
    try await storage.failWrites(
      "auto_reply", on: "messages", event: "INSERT", message: "disk full")

    await #expect(throws: (any Error).self) {
      try await repository.handleWhistleAccept(
        messageJson: WhistleRepositoryImplFixture.acceptJson(
          autoReply: WhistleRepositoryImplFixture.autoReply))
    }

    try await expectUntouched(row)
    #expect(secureStore.value(WhistleRepositoryImplFixture.nonce) != nil)
    #expect(flushedConversations().isEmpty)
  }

  @Test("a queue that cannot be flushed does not undo the accept")
  func flushFailureKeepsAccept() async throws {
    try await givenPending()
    messageRepository.stub { $0.flushWhistleQueue = { _, _ in throw TestFailure("pack failed") } }

    let result = try await repository.handleWhistleAccept(
      messageJson: WhistleRepositoryImplFixture.acceptJson())

    // The rows stay SENDING or FAILED for the outbox; the whistle is active and the record gone
    #expect(result == .applied(isMuted: false, isHidden: false))
    #expect(try await conversation(WhistleRepositoryImplFixture.conversationId).status == .active)
    #expect(secureStore.value(WhistleRepositoryImplFixture.nonce) == nil)
  }

  @Test("an accept does not overwrite a source close that lands after the pending record is read")
  func acceptReadsStatusInsideTheTransaction() async throws {
    // Given a source close that lands between the accept's read of the pending record and its
    // transaction
    let row = try await givenPending()
    let conversations = storage.conversations
    let secureStore = self.secureStore
    navia.stub {
      $0.getSecureData = { _, key in
        if key == WhistleRepositoryImplFixture.nonce {
          try? await conversations.updateStatus(
            conversationId: WhistleRepositoryImplFixture.conversationId,
            status: ConversationStatus.closed.rawValue)
        }
        return .success(secureStore.value(key))
      }
    }

    // When
    _ = try await repository.handleWhistleAccept(
      messageJson: WhistleRepositoryImplFixture.acceptJson())

    // Then the whistle stays closed on the opener DID, nothing is flushed, and the thread is told
    var closed = row
    closed.status = ConversationStatus.closed.rawValue
    try await expectUntouched(closed)
    #expect(flushedConversations().isEmpty)
    let envelope = try JSONObject(parsing: try capturedPackedEnvelope())
    #expect(envelope.optString("type") == "https://didcomm.org/navia-whistle/1.0/close")
    #expect(envelope.optJSONArray("to")?.optString(0) == WhistleRepositoryImplFixture.threadDid)
  }

  @Test("a close that cannot store its note leaves the whistle active")
  func closeNoteFailureRollsBackWhole() async throws {
    let row = try await givenActiveThread()
    try await storage.failWrites("note", on: "messages", event: "INSERT", message: "disk full")

    await #expect(throws: (any Error).self) {
      try await repository.handleWhistleClose(
        messageJson: WhistleRepositoryImplFixture.closeJson(
          note: WhistleRepositoryImplFixture.closeNote))
    }

    try await expectUntouched(row)
    #expect(wire.retired.isEmpty)
  }

  @Test("a close from the opener DID does not overwrite a status that moved since it was read")
  func openerCloseIsCompareAndSet() async throws {
    // Given an active whistle that the source closes while the cached directory is being read
    try await givenActiveThread()
    let conversations = storage.conversations
    orgDirectory.stub {
      $0.observeDirectory = {
        AsyncStream { continuation in
          Task {
            try? await conversations.updateStatus(
              conversationId: WhistleRepositoryImplFixture.conversationId,
              status: ConversationStatus.closed.rawValue)
            continuation.yield(WhistleRepositoryImplFixture.cachedDirectoryValue())
            continuation.finish()
          }
        }
      }
    }

    // When
    let result = try await repository.handleWhistleClose(
      messageJson: WhistleRepositoryImplFixture.openerCloseJson(
        note: WhistleRepositoryImplFixture.closeNote))

    // Then the close that lost the race stores no note and asks for no second closing advertise
    #expect(result == .unchanged)
    #expect(try await storedMessages().isEmpty)
    #expect(wire.retired.isEmpty)
  }

  @Test("an open that cannot store its first message leaves no conversation behind")
  func openStoresConversationAndFirstMessageTogether() async throws {
    // Given a database that refuses the first message after the conversation row was written
    try await storage.failWrites(
      "first_message", on: "messages", event: "INSERT", message: "disk full")

    // When
    let result = await open()

    // Then neither is kept, the record is dropped, and nothing leaves
    #expect(result.appError?.kind == .databaseError)
    #expect(try await storage.conversations.getConversationsByType("WHISTLE").isEmpty)
    #expect(secureStore.keys.allSatisfy { $0 == WhistleRepositoryImpl.pendingIndexKey })
    #expect(wire.sent.isEmpty)
    #expect(wire.retired == [WhistleRepositoryImplFixture.whistleDid])
  }

  @Test("no log line names a DID, a nonce, an id, the organisation or the text")
  func logsNoValues() async throws {
    try await givenPending()
    for accept in [
      WhistleRepositoryImplFixture.acceptJson(nonce: "someone-elses-nonce"),
      WhistleRepositoryImplFixture.acceptJson(orgId: "org_someone_else"),
      WhistleRepositoryImplFixture.acceptJson(recipient: "did:peer:2.Ez6LSsomeoneelse"),
      WhistleRepositoryImplFixture.acceptJson(from: WhistleRepositoryImplFixture.otherDid),
      WhistleRepositoryImplFixture.acceptJson(threadDid: nil),
      WhistleRepositoryImplFixture.acceptJson(threadDid: "did:key:z6Mkabc"),
      WhistleRepositoryImplFixture.acceptJson(id: "has space"),
      "{not json",
    ] {
      _ = try await repository.handleWhistleAccept(messageJson: accept)
    }
    var swapped = WhistleRepositoryImplFixture.organization()
    swapped.did = "did:peer:2.Ez6LSswapped"
    answerOrganization(.success(swapped))
    _ = await open()
    answerOrganization(.success(WhistleRepositoryImplFixture.organization()))
    wire.answer = .failed(reason: "socket dropped")
    _ = await open()

    let lines = logs.messages
    #expect(!lines.isEmpty)
    for value in [
      "did:peer", WhistleRepositoryImplFixture.nonce, "someone-elses-nonce",
      WhistleRepositoryImplFixture.acceptId, WhistleRepositoryImplFixture.conversationId,
      WhistleRepositoryImplFixture.orgId, "org_someone_else",
      WhistleRepositoryImplFixture.firstMessage,
    ] {
      #expect(!lines.contains { $0.contains(value) }, "\(value)")
    }
  }

  @Test(
    """
    the whistle DID is routed through the mediator DID it is given, and every time stored comes \
    from the injected clock
    """)
  func mediatorDidAndClock() async throws {
    let openedAt = clock.currentTimeMillis
    let conversationId = try #require(await open().successValue)
    let nonce = try capturedNonce()

    #expect(
      navia.calls.first { if case .generateWhistleDID = $0 { true } else { false } }
        == .generateWhistleDID(
          serviceEndpoint: WhistleRepositoryImplFixture.mediatorOrigin,
          routingKeys: [WhistleRepositoryImplFixture.mediatorDid]))
    let record = try JSONObject(parsing: try #require(secureStore.value(nonce)))
    #expect(record.optLong("created_at") == openedAt)
    #expect(try capturedConversation().createdAt == openedAt)

    clock.advance(by: .seconds(5))
    _ = try await repository.handleWhistleAccept(
      messageJson: WhistleRepositoryImplFixture.acceptJson(
        nonce: nonce, autoReply: WhistleRepositoryImplFixture.autoReply))

    let stored = try await storedMessages()
    #expect(stored.map(\.timestamp) == [openedAt, openedAt + 5_000])
    #expect(try await conversation(conversationId).status == .active)
  }

  @Test("a pending record is swept once it is more than seven days old on the injected clock")
  func sweepsAtTheTTL() async throws {
    let ttl = WhistleRepositoryImpl.pendingWhistleTTLMillis
    givenPendingIndex(
      (WhistleRepositoryImplFixture.nonce, clock.currentTimeMillis - ttl),
      (WhistleRepositoryImplFixture.expiredNonce, clock.currentTimeMillis - ttl - 1))

    _ = try await repository.linkedWhistles().map(\.whistleDid)

    let index = try #require(secureStore.value(WhistleRepositoryImpl.pendingIndexKey))
    #expect(
      try WhistleRepositoryImplFixture.noncesIn(index) == [WhistleRepositoryImplFixture.nonce])
    #expect(ttl == 7 * 24 * 60 * 60 * 1_000)
  }
}
