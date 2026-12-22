import NyxDomain
import NyxFoundation
import NyxPersistence
import NyxProtocol
import NyxTestSupport
import Testing
import os

@testable import NyxData

/// A chat whose peer has linked devices (navia's `docs/protocol.md`, 2.7): a copy of each message
/// goes to the peer's root and to each of its devices, a device is a recipient like a group member
/// is, and one ACK settles the message.
@Suite(.timeLimit(.minutes(1)))
struct MessageRepositoryImplDeviceFanOutTests {
  static let directId = "direct-conversation-1"
  static let groupId = "group-uuid-1"
  static let ourDid = "did:key:zOurPairwise000000000"
  static let bobDid = "did:key:zBobPairwise000000000"
  static let bobPhoneDid = "did:key:zBobPhone00000000000"
  static let ourGroupDid = "did:key:zOurGroupDid000000000"
  static let carolGroupDid = "did:key:zCarolGroupDid0000000"
  static let carolPhoneDid = "did:key:zCarolPhone0000000000"
  static let messageId = "message-uuid-1"

  let harness: MessageHarness

  init() async throws {
    harness = try MessageHarness()
    try await harness.db.insert(
      conversationRecord(
        id: Self.directId, name: "Bob",
        participants: [
          participant(Self.ourDid, "Alice", isCurrentUser: true),
          participant(Self.bobDid, "Bob", isCurrentUser: false),
        ]),
      conversationRecord(
        id: Self.groupId, type: .group, name: "Projekat",
        participants: [
          participant(Self.ourGroupDid, "Alice", isCurrentUser: true),
          participant(Self.carolGroupDid, "Carol", isCurrentUser: false),
        ]))
    harness.groups.stub {
      $0.getOurGroupDid = { _ in Self.ourGroupDid }
      $0.getOtherMemberDids = { _ in [Self.carolGroupDid] }
    }
  }

  private var repository: MessageRepositoryImpl { harness.repository }

  private func directMessage() -> Message {
    message(Self.messageId, in: Self.directId, from: Self.ourDid)
  }

  /// Bob's copy packs to "packed-bob" and his phone's to "packed-phone".
  private func givenCopiesNamedByRecipient() {
    harness.navia.answer { pack in
      pack.to == Self.bobDid ? "packed-bob" : "packed-phone"
    }
  }

  @Test("a direct message goes to the peer and to each of its devices, a row apiece")
  func oneCopyPerPeerDevice() async throws {
    try await harness.db.listDevices(Self.bobDid, [Self.bobPhoneDid])

    let result = try await repository.sendMessage(directMessage())

    #expect(result.status == .sent)
    #expect(harness.navia.chatPacks.map(\.to) == [Self.bobDid, Self.bobPhoneDid])
    #expect(
      harness.navia.chatPacks.allSatisfy { $0.from == Self.ourDid && $0.id == Self.messageId })
    #expect(
      try await harness.db.recipientStatuses(Self.messageId) == [
        Self.bobDid: MessageRecipientStatus.sent.rawValue,
        Self.bobPhoneDid: MessageRecipientStatus.sent.rawValue,
      ])
  }

  @Test("a peer with no linked device is sent the one copy and gets no recipient row")
  func peerWithoutDevicesIsUnchanged() async throws {
    let result = try await repository.sendMessage(directMessage())

    #expect(result.status == .sent)
    #expect(harness.navia.chatPacks.map(\.to) == [Self.bobDid])
    #expect(try await harness.db.recipientStatuses(Self.messageId).isEmpty)
  }

  @Test("one ACK settles the message, and the device that missed it is owed the copy")
  func oneAckSettlesAndTheDeviceIsOwed() async throws {
    try await harness.db.listDevices(Self.bobDid, [Self.bobPhoneDid])
    givenCopiesNamedByRecipient()
    harness.socket.stub {
      $0.sendRouted = { routed in
        if routed.frame == "packed-phone" { throw TestFailure("socket closed") }
      }
    }

    let result = try await repository.sendMessage(directMessage())

    #expect(result.status == .sent)
    #expect(
      try await harness.db.recipientStatuses(Self.messageId) == [
        Self.bobDid: MessageRecipientStatus.sent.rawValue,
        Self.bobPhoneDid: MessageRecipientStatus.failed.rawValue,
      ])
    #expect(try await repository.getFailedMessages().map(\.id) == [Self.messageId])
  }

  @Test("the replay of a SENT direct message goes to the failed device only")
  func replayGoesToTheFailedDevice() async throws {
    try await harness.db.listDevices(Self.bobDid, [Self.bobPhoneDid])
    givenCopiesNamedByRecipient()
    let phoneRefuses = OSAllocatedUnfairLock(initialState: true)
    harness.socket.stub {
      $0.sendRouted = { routed in
        if routed.frame == "packed-phone", phoneRefuses.withLock({ $0 }) {
          throw TestFailure("socket closed")
        }
      }
    }
    _ = try await repository.sendMessage(directMessage())
    phoneRefuses.withLock { $0 = false }
    let before = harness.navia.chatPacks.count

    let everyoneReached = try await repository.resendToFailedRecipients(messageId: Self.messageId)

    #expect(everyoneReached == true)
    #expect(harness.navia.chatPacks.dropFirst(before).map(\.to) == [Self.bobPhoneDid])
    #expect(try await harness.db.status(of: Self.messageId) == MessageStatus.sent.rawValue)
    #expect(
      try await harness.db.recipientStatuses(Self.messageId)[Self.bobPhoneDid]
        == MessageRecipientStatus.sent.rawValue)
  }

  @Test("a device with no session waits for one, and the peer's own copy still settles the message")
  func deviceWithoutSessionWaits() async throws {
    try await harness.db.listDevices(Self.bobDid, [Self.bobPhoneDid])
    harness.navia.setAwaitingSession(from: Self.ourDid, to: Self.bobPhoneDid)

    let result = try await repository.sendMessage(directMessage())

    #expect(result.status == .sent)
    #expect(harness.sentMessages.count == 1)
    #expect(
      try await harness.db.recipientStatuses(Self.messageId)[Self.bobPhoneDid]
        == MessageRecipientStatus.awaitingSession.rawValue)
  }

  @Test("a group member's devices get the copy too, each from our group DID")
  func groupMemberDevicesGetACopy() async throws {
    try await harness.db.listDevices(Self.carolGroupDid, [Self.carolPhoneDid])

    let result = try await repository.sendMessage(
      message(Self.messageId, in: Self.groupId, from: Self.ourGroupDid))

    #expect(result.status == .sent)
    #expect(harness.navia.chatPacks.map(\.to) == [Self.carolGroupDid, Self.carolPhoneDid])
    #expect(harness.navia.chatPacks.allSatisfy { $0.from == Self.ourGroupDid })
  }
}
