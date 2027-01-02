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

/// The tests of `WhistleRepositoryImplTests` on accept.
extension WhistleRepositoryImplTests {
  // MARK: Accept

  @Test("should rebind the organisation to its thread DID and activate the conversation")
  func rebindsAndActivates() async throws {
    // Given a pending whistle waiting for its accept
    try await givenPending()

    // When
    _ = try await repository.handleWhistleAccept(
      messageJson: WhistleRepositoryImplFixture.acceptJson())

    // Then the organisation participant moves off the shared opener DID
    let rebound = try await conversation(WhistleRepositoryImplFixture.conversationId)
    #expect(
      rebound.participants.filter { !$0.isCurrentUser }.map(\.userId) == [
        WhistleRepositoryImplFixture.threadDid
      ])
    #expect(
      rebound.participants.filter(\.isCurrentUser).map(\.userId) == [
        WhistleRepositoryImplFixture.whistleDid
      ])

    #expect(rebound.status == .active)
  }

  @Test(
    "should keep what the accept says the organisation takes as the thread's record, before the rebind"
  )
  func storesAcceptRecordBeforeRebind() async throws {
    // Given a record that notes the row as it stood when the record was kept
    try await givenPending()
    let conversations = storage.conversations
    let rowAtRecord = OSAllocatedUnfairLock<ConversationRecord?>(initialState: nil)
    whistleAttachments.stub {
      $0.storeFromAccept = { conversationId, _ in
        let row = try await conversations.getConversationById(conversationId)
        rowAtRecord.withLock { $0 = row }
      }
    }

    // When an accept with the members of docs/protocols/attachments.md
    _ = try await repository.handleWhistleAccept(
      messageJson: WhistleRepositoryImplFixture.acceptJson(attachments: true))

    // Then the accept's body, for the conversation it activates, ahead of the rebind
    let bodies = acceptRecords()
    #expect(bodies.map(\.conversationId) == [WhistleRepositoryImplFixture.conversationId])
    #expect(rowAtRecord.withLock { $0 } == WhistleRepositoryImplFixture.pendingEntity())
    #expect(try await conversation(WhistleRepositoryImplFixture.conversationId).status == .active)
    let body = try #require(bodies.first?.body)
    #expect(body.optJSONArray("features").map { Array($0) } == [.string("attachments/1")])
    #expect(body.optJSONObject("attachments")?.optLong("max_bytes") == 104_857_600)
  }

  @Test(
    """
    should keep a record for an accept that says nothing of attachments, and none for an accept \
    it drops or ignores
    """)
  func keepsRecordOnlyForAppliedAccept() async throws {
    // Given
    try await givenPending()

    // When an accept from a gateway before attachments
    _ = try await repository.handleWhistleAccept(
      messageJson: WhistleRepositoryImplFixture.acceptJson())

    // Then a record all the same: the thread's repository reads it as taking nothing
    #expect(acceptRecords().map(\.conversationId) == [WhistleRepositoryImplFixture.conversationId])

    // When an accept for another organisation, and a redelivery once active
    _ = try await repository.handleWhistleAccept(
      messageJson: WhistleRepositoryImplFixture.acceptJson(orgId: "org_other", attachments: true))
    try await givenPending(status: .active)
    _ = try await repository.handleWhistleAccept(
      messageJson: WhistleRepositoryImplFixture.acceptJson(attachments: true))

    // Then nothing more
    #expect(acceptRecords().count == 1)
  }

  @Test("should store a non-empty auto reply under the accept message id")
  func storesAutoReply() async throws {
    // Given
    try await givenPending()

    // When
    _ = try await repository.handleWhistleAccept(
      messageJson: WhistleRepositoryImplFixture.acceptJson(
        autoReply: WhistleRepositoryImplFixture.autoReply))

    // Then
    let stored = try await storedMessages()
    #expect(stored.count == 1)
    #expect(stored.first?.wireId == WhistleRepositoryImplFixture.acceptId)
    #expect(stored.first?.wireSenderId == WhistleRepositoryImplFixture.threadDid)
    #expect(stored.first?.content == WhistleRepositoryImplFixture.autoReply)
    #expect(stored.first?.senderId == WhistleRepositoryImplFixture.threadDid)
    #expect(stored.first?.status == MessageStatus.delivered.rawValue)
  }

  @Test("should stamp the auto reply with the time the mediator took the accept")
  func stampsAutoReplyWithMediatorTime() async throws {
    // Given an accept the mediator took an hour ago
    try await givenPending()
    let sentAt = WhistleRepositoryImplFixture.now - 60 * 60 * 1_000

    // When
    _ = try await repository.handleWhistleAccept(
      messageJson: Self.withReceivedAt(
        WhistleRepositoryImplFixture.acceptJson(autoReply: WhistleRepositoryImplFixture.autoReply),
        sentAt))

    // Then
    #expect(try await storedMessages().map(\.timestamp) == [sentAt])
  }

  @Test("should hold the auto reply's time to now when the mediator's time is ahead")
  func holdsAutoReplyTimeToNow() async throws {
    try await givenPending()

    _ = try await repository.handleWhistleAccept(
      messageJson: Self.withReceivedAt(
        WhistleRepositoryImplFixture.acceptJson(autoReply: WhistleRepositoryImplFixture.autoReply),
        WhistleRepositoryImplFixture.now + 60_000))

    #expect(try await storedMessages().map(\.timestamp) == [WhistleRepositoryImplFixture.now])
  }

  /// `json` with the mediator's `received_at` written into it, as the inbound pipeline writes it.
  static func withReceivedAt(_ json: String, _ receivedAt: Int64) throws -> String {
    var document = try JSONObject(parsing: json)
    document.put("received_at", receivedAt)
    return try #require(document.serialized())
  }

  /// `json` with the inbound pipeline's `channel` mark written into it.
  static func withChannel(_ json: String, _ channel: String) throws -> String {
    var document = try JSONObject(parsing: json)
    document.put(InboundChannel.fieldChannel, channel)
    return try #require(document.serialized())
  }

  @Test("should store no message when the accept carries no auto reply")
  func storesNoMessageWithoutAutoReply() async throws {
    // Given
    try await givenPending()

    // When
    _ = try await repository.handleWhistleAccept(
      messageJson: WhistleRepositoryImplFixture.acceptJson(autoReply: nil))

    // Then
    #expect(try await storedMessages().isEmpty)
    #expect(try await conversation(WhistleRepositoryImplFixture.conversationId).status == .active)
  }

  @Test("should burn the pending record once the whistle is active")
  func burnsPendingRecord() async throws {
    // Given
    try await givenPending()

    // When
    _ = try await repository.handleWhistleAccept(
      messageJson: WhistleRepositoryImplFixture.acceptJson())

    // Then a second accept for the same nonce has nothing left to match
    #expect(
      navia.calls.contains(
        .removeSecureData(category: "pending_whistles", key: WhistleRepositoryImplFixture.nonce)))
    #expect(secureStore.value(WhistleRepositoryImplFixture.nonce) == nil)
  }

  @Test("should start the Olm session to the thread DID from the keys the accept carries")
  func acceptStartsTheSession() async throws {
    // Given a pending whistle waiting for its accept
    try await givenPending()

    // When
    _ = try await repository.handleWhistleAccept(
      messageJson: WhistleRepositoryImplFixture.acceptJson())

    // Then the session is started from the whistle DID to the thread DID with the accept's keys
    let started = navia.calls.compactMap { call -> [String]? in
      guard case .startRatchetSession(let ourDid, let peerDid, let bundle) = call else {
        return nil
      }
      return [ourDid, peerDid, bundle.encoded().compactText]
    }
    #expect(
      started == [
        [
          WhistleRepositoryImplFixture.whistleDid, WhistleRepositoryImplFixture.threadDid,
          testInviterBundle.encoded().compactText,
        ]
      ])
  }

  @Test("a busy database under the thread's session is thrown as itself, and nothing is written")
  func acceptMeetsABusyDatabase() async throws {
    try await givenPending()
    let row = try await conversation(WhistleRepositoryImplFixture.conversationId)
    navia.stub {
      $0.startRatchetSession = { _, _, _ in
        .error(.generalError(message: "no", cause: DatabaseBusyError()))
      }
    }

    await #expect(throws: DatabaseBusyError.self) {
      _ = try await repository.handleWhistleAccept(
        messageJson: WhistleRepositoryImplFixture.acceptJson())
    }
    #expect(try await conversation(WhistleRepositoryImplFixture.conversationId) == row)
  }

  @Test("should drop an accept without the thread's keys and leave the whistle pending")
  func dropsAcceptWithoutKeys() async throws {
    // Given a pending whistle waiting for its accept
    try await givenPending()
    let row = try await conversation(WhistleRepositoryImplFixture.conversationId)

    // When the accept carries no rk
    _ = try await repository.handleWhistleAccept(
      messageJson: WhistleRepositoryImplFixture.acceptJson(withBundle: false))

    // Then nothing is bound and no session starts
    #expect(try await conversation(WhistleRepositoryImplFixture.conversationId) == row)
    #expect(row.status == .pending)
    #expect(!navia.calls.contains { if case .startRatchetSession = $0 { true } else { false } })
  }

  @Test("should drop an accept whose bundle the engine refuses and write nothing")
  func dropsAcceptWithARefusedBundle() async throws {
    // Given a pending whistle and an engine that refuses the accept's bundle
    try await givenPending()
    let row = try await conversation(WhistleRepositoryImplFixture.conversationId)
    navia.stub {
      $0.startRatchetSession = { _, _, _ in
        .error(.validationError(message: "The ratchet bundle was refused"))
      }
    }

    // When
    let result = try await repository.handleWhistleAccept(
      messageJson: WhistleRepositoryImplFixture.acceptJson(
        autoReply: WhistleRepositoryImplFixture.autoReply))

    // Then the whistle is still pending, with its participant and no auto reply
    #expect(result == .unchanged)
    #expect(try await conversation(WhistleRepositoryImplFixture.conversationId) == row)
    #expect(row.status == .pending)
    #expect(try await storedMessages().isEmpty)
    #expect(logs.messages(at: .warning).contains("Whistle accept dropped: bundle refused"))
  }

  @Test("should drop an accept whose nonce matches nothing")
  func dropsUnknownNonce() async throws {
    // Given no pending record under that nonce, and the whistle's row
    let row = WhistleRepositoryImplFixture.pendingEntity()
    try await storage.conversations.insertConversation(row)

    // When
    _ = try await repository.handleWhistleAccept(
      messageJson: WhistleRepositoryImplFixture.acceptJson(nonce: "someone-elses-nonce"))

    // Then
    #expect(
      try await storage.conversations.getConversationById(
        WhistleRepositoryImplFixture.conversationId) == row)
  }

  @Test("should drop an accept naming a different organisation")
  func dropsOtherOrganisation() async throws {
    // Given a pending whistle to org_demo_news
    let row = try await givenPending()

    // When an accept claims the same nonce belongs to another organisation
    _ = try await repository.handleWhistleAccept(
      messageJson: WhistleRepositoryImplFixture.acceptJson(orgId: "org_someone_else"))

    // Then
    try await expectUntouched(row)
  }

  @Test("should drop an accept addressed to a DID that is not the pending whistle DID")
  func dropsOtherRecipient() async throws {
    // Given
    let row = try await givenPending()

    // When somebody who learned the nonce tries to redirect the thread
    _ = try await repository.handleWhistleAccept(
      messageJson: WhistleRepositoryImplFixture.acceptJson(recipient: "did:peer:2.Ez6LSsomeoneelse")
    )

    // Then
    try await expectUntouched(row)
  }

  @Test("should ignore an accept for a whistle that is already active")
  func ignoresAcceptForActive() async throws {
    // Given a redelivered accept for a whistle that has already been rebound
    let row = try await givenPending(status: .active)

    // When
    _ = try await repository.handleWhistleAccept(
      messageJson: WhistleRepositoryImplFixture.acceptJson())

    // Then no second rebind onto whatever DID arrived last
    try await expectUntouched(row)
    #expect(try await storedMessages().isEmpty)
  }

  @Test("should ignore an accept whose auto reply has already been stored")
  func ignoresStoredAutoReply() async throws {
    // Given a redelivery of an accept whose message id is already on file
    try await givenPending()
    try await storage.messages.insertMessage(
      MessageMapper.toEntity(
        message(
          WhistleRepositoryImplFixture.acceptId, in: WhistleRepositoryImplFixture.conversationId,
          from: WhistleRepositoryImplFixture.threadDid)))

    // When
    _ = try await repository.handleWhistleAccept(
      messageJson: WhistleRepositoryImplFixture.acceptJson(
        autoReply: WhistleRepositoryImplFixture.autoReply))

    // Then
    #expect(try await storedMessages().map(\.content) == ["zdravo"])
  }

  @Test("should drop an accept whose id falls outside section 2")
  func dropsAcceptOutOfRangeId() async throws {
    // Given a pending whistle, and accepts that reach the handler past the dispatch gate with ids
    // the gateway never sends (`docs/protocols/whistles.md`, "Transport: one socket over Tor per
    // whistle")
    let row = try await givenPending()

    // When
    for id in WhistleRepositoryImplFixture.outOfRangeIds {
      _ = try await repository.handleWhistleAccept(
        messageJson: WhistleRepositoryImplFixture.acceptJson(
          autoReply: WhistleRepositoryImplFixture.autoReply, id: id))
    }

    // Then each counts as an accept with no id: nothing is rebound, activated or stored
    try await expectUntouched(row)
    #expect(try await storedMessages().isEmpty)
  }

  @Test("should store the auto reply under an id of 128 printable ASCII characters")
  func storesAutoReplyUnderLongestId() async throws {
    // Given the longest id section 2 allows
    try await givenPending()
    let longest = String(repeating: "~", count: 128)

    // When
    _ = try await repository.handleWhistleAccept(
      messageJson: WhistleRepositoryImplFixture.acceptJson(
        autoReply: WhistleRepositoryImplFixture.autoReply, id: longest))

    // Then
    #expect(try await conversation(WhistleRepositoryImplFixture.conversationId).status == .active)
    #expect(try await storedMessages().map(\.wireId) == [longest])
  }

  @Test("should drop an accept that is not readable JSON")
  func dropsUnreadableAccept() async throws {
    // Given
    let row = try await givenPending()

    // When
    _ = try await repository.handleWhistleAccept(messageJson: "{not json")

    // Then
    try await expectUntouched(row)
  }

  @Test("should report an accept that activated the whistle")
  func reportsAppliedAccept() async throws {
    // Given
    try await givenPending()

    // Then the inbound handler notifies the whistle kind for it
    #expect(
      try await repository.handleWhistleAccept(
        messageJson: WhistleRepositoryImplFixture.acceptJson(
          autoReply: WhistleRepositoryImplFixture.autoReply))
        == .applied(isMuted: false, isHidden: false))
  }

  @Test("should report that the whistle an accept activated is muted")
  func reportsMutedAccept() async throws {
    // Given the source muted the whistle while it was pending
    try await givenPending(isMuted: true)

    // When
    let result = try await repository.handleWhistleAccept(
      messageJson: WhistleRepositoryImplFixture.acceptJson(
        autoReply: WhistleRepositoryImplFixture.autoReply))

    // Then activated all the same, and the inbound handler keeps it silent
    #expect(result == .applied(isMuted: true, isHidden: false))
    #expect(try await conversation(WhistleRepositoryImplFixture.conversationId).status == .active)
  }

  @Test("should report an accept it dropped as without effect")
  func reportsDroppedAccept() async throws {
    // Given no pending record under that nonce

    // Then
    #expect(
      try await repository.handleWhistleAccept(
        messageJson: WhistleRepositoryImplFixture.acceptJson(nonce: "someone-elses-nonce"))
        == .unchanged)
    #expect(try await repository.handleWhistleAccept(messageJson: "{not json") == .unchanged)
  }

  @Test("should report a redelivered accept as without effect")
  func reportsRedeliveredAccept() async throws {
    // Given
    try await givenPending(status: .active)

    // Then
    #expect(
      try await repository.handleWhistleAccept(
        messageJson: WhistleRepositoryImplFixture.acceptJson(
          autoReply: WhistleRepositoryImplFixture.autoReply)) == .unchanged)
  }
}
