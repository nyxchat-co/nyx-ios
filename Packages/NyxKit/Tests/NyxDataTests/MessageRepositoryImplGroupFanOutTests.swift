import NyxDomain
import NyxFoundation
import NyxPersistence
import NyxProtocol
import NyxTestSupport
import Testing

@testable import NyxData

/// Group fan-out in `MessageRepositoryImpl`: ported from nyx-android's
/// `MessageRepositoryImplGroupFanOutTest`.
///
/// DIDComm has no group key, so one group message is N pairwise encryptions. The behaviour worth
/// pinning is what happens when only some of them land: the message is still on its way to
/// somebody, so marking it FAILED would push the user into resending it to members who already
/// have it. Where the Android test stubs a receipt's compare-and-set, the receipt here lands in the
/// database from inside a socket write.
@Suite(.timeLimit(.minutes(1)))
struct MessageRepositoryImplGroupFanOutTests {
  static let groupId = "group-uuid-1"
  static let directId = "direct-conversation-1"
  static let ourGroupDid = "did:key:zOurGroupDid000000000"
  static let bobGroupDid = "did:key:zBobGroupDid000000000"
  static let carolGroupDid = "did:key:zCarolGroupDid0000000"
  static let davidGroupDid = "did:key:zDavidGroupDid0000000"
  static let ourPairwiseDid = "did:key:zOurPairwise000000000"
  static let bobPairwiseDid = "did:key:zBobPairwise000000000"
  static let messageId = "message-uuid-1"
  static let content = "zdravo svima"
  static let basicMessageType = "https://example.org/protocols/basic/1.0/message"

  let harness: MessageHarness

  init() async throws {
    harness = try MessageHarness()
    try await harness.db.insert(
      conversationRecord(
        id: Self.groupId, type: .group, name: "Projekat",
        participants: [
          participant(Self.ourGroupDid, "Alice", isCurrentUser: true),
          participant(Self.bobGroupDid, "Bobo", isCurrentUser: false),
        ]),
      conversationRecord(
        id: Self.directId, name: "Bob",
        participants: [
          participant(Self.ourPairwiseDid, "Alice", isCurrentUser: true),
          participant(Self.bobPairwiseDid, "Bob", isCurrentUser: false),
        ]))
    harness.groups.stub { $0.getOurGroupDid = { _ in Self.ourGroupDid } }
  }

  private var repository: MessageRepositoryImpl { harness.repository }

  @Test("should pack and send one copy per other member")
  func oneCopyPerOtherMember() async throws {
    // Given a group of four, us plus three others
    givenMembers(Self.bobGroupDid, Self.carolGroupDid, Self.davidGroupDid)

    // When
    let result = try await repository.sendMessage(groupMessage())

    // Then
    #expect(result.status == .sent)
    #expect(harness.navia.chatPacks.allSatisfy { $0.from == Self.ourGroupDid })
    #expect(
      harness.navia.chatPacks.map(\.to) == [
        Self.bobGroupDid, Self.carolGroupDid, Self.davidGroupDid,
      ])
    #expect(harness.sentMessages == ["packed", "packed", "packed"])
    #expect(try await harness.db.status(of: Self.messageId) == MessageStatus.sent.rawValue)
  }

  @Test("should wait for a re-authenticating socket before packing the first copy")
  func waitForAReauthenticatingSocket() async throws {
    // Given a group whose socket is between the drop and the ACK of its new AUTH
    givenMembers(Self.bobGroupDid, Self.carolGroupDid)
    let socketBack = TestGate()
    harness.socket.stub {
      $0.awaitConnected = { _ in
        try await socketBack.wait()
        return true
      }
    }

    // When the user sends
    let sending = Task { [repository] in try await repository.sendMessage(groupMessage()) }
    try #require(await waitUntil { harness.connectionWaits.count == 1 })

    // Then no copy is packed while the socket comes back
    #expect(harness.navia.packs.isEmpty)

    // When the socket authenticates
    socketBack.open()

    // Then every copy goes out on this same attempt, after one wait for the whole fan-out
    #expect(try await sending.value.status == .sent)
    #expect(harness.connectionWaits == [AppConstants.WebSocket.sendWaitForAuth.wholeMilliseconds])
    #expect(harness.sentMessages == ["packed", "packed"])
  }

  @Test(
    "should hold a group message SENDING for the connection when the socket does not come back in time"
  )
  func heldWhenTheSocketStaysDown() async throws {
    // Given a socket that is still down when the bounded wait runs out
    givenMembers(Self.bobGroupDid, Self.carolGroupDid)
    harness.socket.connected = false
    harness.socket.stub { $0.awaitConnected = { _ in false } }

    // When
    let result = try await repository.sendMessage(groupMessage())

    // Then the message stays SENDING with nothing packed, and the outbox gets it on the connection
    #expect(result.status == .sending)
    #expect(try await harness.db.status(of: Self.messageId) == MessageStatus.sending.rawValue)
    #expect(harness.navia.packs.isEmpty)
    #expect(harness.sentMessages.isEmpty)
    #expect(try await repository.heldOfflineMessages().map(\.id) == [Self.messageId])
  }

  @Test("should send every copy under the same message id")
  func everyCopyUnderTheSameId() async throws {
    // Given
    givenMembers(Self.bobGroupDid, Self.carolGroupDid)

    // When
    _ = try await repository.sendMessage(groupMessage())

    // Then every recipient files the message under the id we used locally
    #expect(harness.navia.chatPacks.count == 2)
    for pack in harness.navia.chatPacks {
      #expect(pack.id == Self.messageId)
      #expect(pack.body == Self.content)
      #expect(pack.type == Self.basicMessageType)
    }
  }

  @Test("should mark message SENT when only some recipients succeed")
  func sentWhenOnlySomeSucceed() async throws {
    // Given the send to Bob throws and the send to Carol succeeds
    givenMembers(Self.bobGroupDid, Self.carolGroupDid)
    givenCopiesNamedByRecipient()
    harness.socket.stub {
      $0.sendRouted = { routed in
        let frame = routed.frame
        if frame == "packed-bob" { throw TestFailure("socket closed") }
      }
    }

    // When
    let result = try await repository.sendMessage(groupMessage())

    // Then
    #expect(result.status == .sent)
    #expect(harness.sentMessages.contains("packed-carol"))
    #expect(try await harness.db.status(of: Self.messageId) == MessageStatus.sent.rawValue)
  }

  @Test(
    "should keep a group message SENT when one copy is refused as too large and another leaves")
  func sentWhenOneCopyIsTooLarge() async throws {
    // Given Bob's copy is over the frame budget, which the socket refuses with the socket kept
    givenMembers(Self.bobGroupDid, Self.carolGroupDid)
    givenCopiesNamedByRecipient()
    harness.socket.stub {
      $0.sendRouted = { routed in
        let frame = routed.frame
        if frame == "packed-bob" {
          throw FrameTooLargeError(frameBytes: 786_433, limitBytes: 786_432)
        }
      }
    }

    // When
    let result = try await repository.sendMessage(groupMessage())

    // Then Carol's copy still goes, and the message counts as SENT as for any partial fan-out
    #expect(result.status == .sent)
    #expect(harness.sentMessages.contains("packed-carol"))
    #expect(try await harness.db.status(of: Self.messageId) == MessageStatus.sent.rawValue)
  }

  @Test("should mark a direct message FAILED when the socket refuses its frame as too large")
  func directFailedWhenTheFrameIsTooLarge() async throws {
    // Given a frame over the budget
    harness.socket.stub {
      $0.sendRouted = { _ in throw FrameTooLargeError(frameBytes: 786_433, limitBytes: 786_432) }
    }

    // When
    let result = try await repository.sendMessage(directMessage())

    // Then FAILED with retry, as any failed send
    #expect(result.status == .failed)
    #expect(try await harness.db.status(of: Self.messageId) == MessageStatus.failed.rawValue)
  }

  @Test("should keep fanning out when packing fails for one recipient")
  func keepFanningOutWhenOnePackFails() async throws {
    // Given Bob's DID cannot be resolved by Navia
    givenMembers(Self.bobGroupDid, Self.carolGroupDid)
    harness.navia.answer { pack in
      if pack.to == Self.bobGroupDid { throw TestFailure("unknown did") }
      return "packed-carol"
    }

    // When
    let result = try await repository.sendMessage(groupMessage())

    // Then Carol still gets it
    #expect(result.status == .sent)
    #expect(harness.sentMessages == ["packed-carol"])
  }

  @Test("should mark message FAILED when every recipient fails")
  func failedWhenEveryRecipientFails() async throws {
    // Given
    givenMembers(Self.bobGroupDid, Self.carolGroupDid)
    harness.socket.stub { $0.sendRouted = { _ in throw TestFailure("socket closed") } }

    // When
    let result = try await repository.sendMessage(groupMessage())

    // Then
    #expect(result.status == .failed)
    #expect(try await harness.db.status(of: Self.messageId) == MessageStatus.failed.rawValue)
  }

  // MARK: - A receipt that overtakes the settle

  @Test("should return DELIVERED when a receipt settled the row during fan-out")
  func deliveredWhenAReceiptSettledTheRow() async throws {
    // Given Bob's receipt moves the row SENDING -> DELIVERED while we are still packing for Carol
    givenMembers(Self.bobGroupDid, Self.carolGroupDid)
    try await harness.db.logWrites()
    givenReceiptLandsAtTheFirstWrite()

    // When
    let result = try await repository.sendMessage(groupMessage())

    // Then the settle finds the row past SENDING and hands back what the database holds: the
    // receipt's move is the one status write
    #expect(result.status == .delivered)
    #expect(
      try await harness.db.writes().filter { $0.hasPrefix("status ") } == [
        "status \(Self.messageId) SENDING>DELIVERED"
      ])
  }

  @Test("should keep a receipt's DELIVERED when every later recipient fails")
  func keepAReceiptsDeliveredWhenTheRestFails() async throws {
    // Given the first member confirmed, and then every send of this attempt failed
    givenMembers(Self.bobGroupDid, Self.carolGroupDid)
    try await harness.db.logWrites()
    givenReceiptLandsAtTheFirstWrite(thenEveryWriteFails: true)

    // When
    let result = try await repository.sendMessage(groupMessage())

    // Then the receipt proves a member holds the message, so the late FAILED moves nothing
    #expect(result.status == .delivered)
    #expect(
      try await harness.db.writes().filter { $0.hasPrefix("status ") } == [
        "status \(Self.messageId) SENDING>DELIVERED"
      ])
  }

  @Test("should mark message FAILED when the group has no other members")
  func failedWithNoOtherMembers() async throws {
    // Given a group whose invites nobody has accepted yet
    givenMembers()

    // When
    let result = try await repository.sendMessage(groupMessage())

    // Then
    #expect(result.status == .failed)
    #expect(harness.navia.packs.isEmpty)
  }

  @Test("should mark message FAILED when we hold no group DID for the conversation")
  func failedWithoutAGroupDid() async throws {
    // Given
    harness.groups.stub { $0.getOurGroupDid = { _ in nil } }

    // When
    let result = try await repository.sendMessage(groupMessage())

    // Then
    #expect(result.status == .failed)
    #expect(harness.navia.packs.isEmpty)
  }

  @Test("should send a direct message to the single peer without consulting the group repository")
  func directMessageWithoutTheGroupRepository() async throws {
    // When
    let result = try await repository.sendMessage(directMessage())

    // Then one recipient, no group lookup
    #expect(result.status == .sent)
    let pack = try #require(harness.navia.chatPacks.first)
    #expect(harness.navia.chatPacks.count == 1)
    #expect(pack.from == Self.ourPairwiseDid && pack.to == Self.bobPairwiseDid)
    #expect(pack.body == Self.content)
    #expect(pack.id == Self.messageId)
    #expect(harness.sentMessages == ["packed"])
    #expect(harness.groups.calls.isEmpty)
  }

  @Test("should carry a JSON-looking direct message as opaque body text under our own id")
  func jsonLookingTextAsOpaqueBody() async throws {
    // Given a user who types something that parses as a DIDComm envelope. Handing this to
    // packRouted raw would let them choose their own message's type and id.
    let hostile =
      #"{"id":"attacker-id","type":"https://didcomm.org/navia/1.0/group-invite","body":"x"}"#

    // When
    _ = try await repository.sendMessage(directMessage(content: hostile))

    // Then it round-trips as plain body text, under our local id and the chat message type
    let pack = try #require(harness.navia.chatPacks.first)
    #expect(pack.id == Self.messageId)
    #expect(pack.type == Self.basicMessageType)
    #expect(pack.body == hostile)
  }

  @Test("should send a direct message without U+0000")
  func directMessageWithoutNul() async throws {
    // Given text carrying U+0000, which the organisation gateway drops a basic message for
    // (`docs/protocols/whistles.md`, "Messages, receipts and the ratchet")

    // When
    _ = try await repository.sendMessage(directMessage(content: "zdravo\u{0000} svima\u{0000}"))

    // Then the body leaves without it, under our own id
    let pack = try #require(harness.navia.chatPacks.first)
    #expect(pack.body == Self.content)
    #expect(pack.id == Self.messageId)
  }

  @Test("should send every group copy without U+0000")
  func everyGroupCopyWithoutNul() async throws {
    // Given
    givenMembers(Self.bobGroupDid, Self.carolGroupDid)

    // When
    _ = try await repository.sendMessage(groupMessage(content: "\u{0000}zdravo svima"))

    // Then
    #expect(harness.navia.chatPacks.count == 2)
    #expect(harness.navia.chatPacks.allSatisfy { $0.body == Self.content })
  }

  // MARK: - Stored row as typed

  @Test("should store the group row exactly as typed while every copy leaves without U+0000")
  func storeTheGroupRowAsTyped() async throws {
    // Given text carrying U+0000 around and between the words, plus an emoji and a newline
    givenMembers(Self.bobGroupDid, Self.carolGroupDid)
    try await harness.db.logWrites()
    let typed = "\u{0000}zdravo\u{0000} svima 🙂\n"

    // When
    _ = try await repository.sendMessage(groupMessage(content: typed))

    // Then the one row written keeps the caller's text exactly; U+0000 is removed only on the wire
    // (`docs/protocols/whistles.md`, "Messages, receipts and the ratchet")
    #expect(
      try await harness.db.writes().filter { $0.hasPrefix("insert message") } == [
        "insert message \(Self.messageId)"
      ])
    #expect(try await harness.db.messages.getMessageById(Self.messageId)?.content == typed)

    #expect(harness.navia.chatPacks.count == 2)
    for pack in harness.navia.chatPacks {
      #expect(pack.body == WireLimits.withoutNul(typed))
      #expect(pack.body == "zdravo svima 🙂\n")
    }
  }

  @Test("should store the direct row exactly as typed while the copy leaves without U+0000")
  func storeTheDirectRowAsTyped() async throws {
    // Given
    try await harness.db.logWrites()
    let typed = "\u{0000}zdravo\u{0000} svima 🙂\n"

    // When
    _ = try await repository.sendMessage(directMessage(content: typed))

    // Then
    #expect(
      try await harness.db.writes().filter { $0.hasPrefix("insert message") } == [
        "insert message \(Self.messageId)"
      ])
    #expect(try await harness.db.messages.getMessageById(Self.messageId)?.content == typed)

    let pack = try #require(harness.navia.chatPacks.first)
    #expect(harness.navia.chatPacks.count == 1)
    #expect(pack.body == WireLimits.withoutNul(typed))
    #expect(pack.body == "zdravo svima 🙂\n")
  }

  @Test("should send a direct message free of U+0000 exactly as written")
  func directMessageFreeOfNulAsWritten() async throws {
    // Given text with every kind of character the gateway stores fine
    let text = "Line one\nline two\ttabbed \u{0001} 🙂 é"

    // When
    _ = try await repository.sendMessage(directMessage(content: text))

    // Then
    #expect(try #require(harness.navia.chatPacks.first).body == text)
  }

  @Test("should still report a direct message SENT when the local backup write fails")
  func sentWhenTheBackupFails() async throws {
    // Given Navia storage is broken but the socket is fine
    harness.navia.answerInsert { _ in throw TestFailure("store closed") }

    // When
    let result = try await repository.sendMessage(directMessage())

    // Then a backup problem is not a delivery problem
    #expect(result.status == .sent)
    #expect(harness.navia.inserts.count == 1)
    #expect(harness.sentMessages == ["packed"])
  }

  // MARK: - Helpers

  private func givenMembers(_ memberDids: String...) {
    harness.groups.stub { $0.getOtherMemberDids = { _ in memberDids } }
  }

  /// Bob's copy packs to "packed-bob" and Carol's to "packed-carol".
  private func givenCopiesNamedByRecipient() {
    harness.navia.answer { pack in
      pack.to == Self.bobGroupDid ? "packed-bob" : "packed-carol"
    }
  }

  /// Applies Bob's receipt for the message from inside the first socket write, the way the ordered
  /// inbound pipeline would while this send is still running; with `thenEveryWriteFails`, every
  /// write then fails, the first one included.
  private func givenReceiptLandsAtTheFirstWrite(thenEveryWriteFails: Bool = false) {
    let repository = repository
    harness.socket.stub {
      $0.sendRouted = { _ in
        if harness.sentMessages.count == 1 {
          _ = try await repository.markDelivered(messageId: Self.messageId)
        }
        if thenEveryWriteFails { throw TestFailure("socket closed") }
      }
    }
  }

  private func groupMessage(content: String = content) -> Message {
    message(Self.messageId, in: Self.groupId, from: Self.ourGroupDid, content: content)
  }

  private func directMessage(content: String = content) -> Message {
    message(Self.messageId, in: Self.directId, from: Self.ourPairwiseDid, content: content)
  }
}
