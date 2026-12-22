import Foundation
import NyxDomain
import NyxFoundation
import NyxPersistence
import NyxProtocol
import NyxTestSupport
import Testing
import os

@testable import NyxData

/// A phone whose only DIDs are mailboxes has no main socket to speak of: every invite, probe,
/// message and group copy still leaves, on the mailbox's own link, and the main socket carries
/// nothing.
@Suite(.timeLimit(.minutes(1)))
struct MailboxOnlyPhoneTests {
  static let ourMailbox = "did:peer:2.EzOurMailbox"
  static let peer = "did:peer:2.EzPeer"
  static let secondPeer = "did:peer:2.EzSecondPeer"
  static let directId = "direct-1"
  static let groupId = "group-1"

  // MARK: - The invite flow on the mailbox control

  @Test(
    "a code is made from a mailbox with the main socket down, and nothing goes on the main socket")
  func inviteCodeNeedsNoMainSocket() async throws {
    let invites = try InviteHarness()
    invites.socket.connected = false
    let mint = MintedMailboxes()
    let flows = MailboxFlows(
      receiveDids: mint, anonymity: AlwaysOn(), wire: invites.messages.whistleWire)

    let generated = await invites.repository(mailboxes: flows).generateInviteLink(
      contactName: "Sara")

    #expect(generated.value != nil, "Expected success but was \(generated)")
    #expect(mint.minted == [Self.ourMailbox])
    #expect(invites.messages.sentMessages.isEmpty)
  }

  // MARK: - Messages with the main socket down

  @Test("a direct message from a mailbox is sent with the main socket down")
  func directMessageSendsWithTheMainSocketDown() async throws {
    let harness = try MessageHarness(connected: false)
    harness.whistleWire.carry(Self.ourMailbox, up: true)
    try await harness.db.insert(
      conversationRecord(
        id: Self.directId, name: "Bob",
        participants: [
          participant(Self.ourMailbox, "Alice", isCurrentUser: true),
          participant(Self.peer, "Bob", isCurrentUser: false),
        ]))

    let sent = try await harness.repository.sendMessage(
      message("message-1", in: Self.directId, from: Self.ourMailbox))

    #expect(sent.status == .sent)
    #expect(harness.whistleChatSends.map(\.to) == [Self.peer])
    #expect(harness.sentMessages.isEmpty)
  }

  @Test("a group made from a mailbox DID sends every copy with the main socket down")
  func groupMessageSendsWithTheMainSocketDown() async throws {
    let harness = try MessageHarness(connected: false)
    harness.whistleWire.carry(Self.ourMailbox, up: true)
    try await harness.db.insert(
      conversationRecord(
        id: Self.groupId, type: .group, name: "Projekat",
        participants: [participant(Self.ourMailbox, "Alice", isCurrentUser: true)]))
    harness.groups.stub {
      $0.getOurGroupDid = { _ in Self.ourMailbox }
      $0.getOtherMemberDids = { _ in [Self.peer, Self.secondPeer] }
    }

    let sent = try await harness.repository.sendMessage(
      message("message-2", in: Self.groupId, from: Self.ourMailbox))

    #expect(sent.status == .sent)
    #expect(harness.whistleChatSends.map(\.to) == [Self.peer, Self.secondPeer])
    #expect(harness.sentMessages.isEmpty)
  }
}

struct AlwaysOn: MaximumAnonymityRepository {
  var isOn: Bool { true }
  func observe() -> AsyncStream<Bool> { AsyncStream { $0.yield(true) } }
}

final class MintedMailboxes: ReceiveDidFactory {
  private let dids = OSAllocatedUnfairLock(initialState: [String]())
  var minted: [String] { dids.withLock { $0 } }

  func mint(serviceEndpoint: String, routingKeys: [String]) async -> AppResult<String> {
    dids.withLock { $0.append(MailboxOnlyPhoneTests.ourMailbox) }
    return .success(MailboxOnlyPhoneTests.ourMailbox)
  }
}
