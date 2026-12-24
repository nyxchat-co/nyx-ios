import Foundation
import NyxFoundation
import NyxPersistence
import Testing

@testable import NyxPay

/// Which chats and DIDs the catch-up of the marks names.
@Suite(.timeLimit(.minutes(1)))
struct PayActiveChatsTests {
  static let since = Int64(500)

  let wallet: PayTestDatabase
  let conversations: ConversationStore
  let messages: MessageStore
  let members: GroupMemberStore
  let devices: DeviceStore

  init() throws {
    wallet = try PayTestDatabase()
    conversations = ConversationStore(database: wallet.database)
    messages = MessageStore(database: wallet.database)
    members = GroupMemberStore(database: wallet.database)
    devices = DeviceStore(database: wallet.database)
  }

  private func chat(
    _ id: String, at: Int64, type: String = "DIRECT", status: String = "ACTIVE",
    blocked: Bool = false
  ) async throws {
    let participants = [("own-", true), ("peer-", false)].map { prefix, mine in
      #"{"userId":"\#(prefix)\#(id)","displayName":"","role":"MEMBER","joinedAt":0,"isCurrentUser":\#(mine)}"#
    }
    try await conversations.insertConversation(
      ConversationRecord(
        id: id, displayName: nil, participants: "[\(participants.joined(separator: ","))]",
        timestamp: at, type: type, status: status, blocked: blocked))
  }

  private func wrote(_ chat: String, from: String, at: Int64, status: String = "SENT") async throws
  {
    try await messages.insertMessage(
      MessageRecord(
        id: chat, wireId: chat, conversationId: chat, senderId: from, content: "", timestamp: at,
        status: status, type: "TEXT"))
  }

  private func active() async throws -> [PayActiveChat] {
    try await PayActiveChats(
      conversations: conversations, messages: messages, members: members, devices: devices,
      nowMillis: { 1_000 }
    ).since(Self.since)
  }

  @Test(
    "live chats with traffic are named, a peer only once we wrote to it from the DID we have now"
  )
  func directChats() async throws {
    try await chat("wrote", at: 890)
    try await wrote("wrote", from: "own-wrote", at: 800)
    try await chat("answered", at: 800)
    try await wrote("answered", from: "peer-answered", at: 800, status: "READ")
    try await chat("moved", at: 700)
    try await wrote("moved", from: "own-before-the-move", at: 700)
    try await chat("failed", at: 600)
    try await wrote("failed", from: "own-failed", at: 600, status: "FAILED")
    try await chat("quiet", at: Self.since - 1)
    try await chat("blocked", at: 900, blocked: true)
    try await chat("asked", at: 900, status: "PENDING")
    try await chat(
      "expired", at: 900 - AppConstants.Invite.pendingRequestTTL.wholeMilliseconds,
      status: "PENDING")
    try await chat("whistle", at: 900, type: "WHISTLE")

    #expect(
      try await active() == [
        PayActiveChat(own: "own-asked", peers: []),
        PayActiveChat(own: "own-wrote", peers: ["peer-wrote"]),
        PayActiveChat(own: "own-answered", peers: []), PayActiveChat(own: "own-moved", peers: []),
        PayActiveChat(own: "own-failed", peers: []),
      ])
  }

  @Test("a group names the members who were there when we last wrote, and one we left names nobody")
  func groups() async throws {
    try await chat("group", at: 900, type: "GROUP")
    try await wrote("group", from: "own", at: 800)
    try await chat("left", at: 900, type: "GROUP", status: "CLOSED")
    for member in [
      GroupMemberRecord(
        groupId: "group", groupDid: "own", displayName: "", isSelf: true, addedAt: 0),
      GroupMemberRecord(groupId: "group", groupDid: "ana", displayName: "", addedAt: 0),
      GroupMemberRecord(
        groupId: "group", groupDid: "gone", displayName: "", addedAt: 0, leftAt: 500),
      GroupMemberRecord(groupId: "group", groupDid: "newcomer", displayName: "", addedAt: 850),
    ] {
      _ = try await members.insertMember(member)
    }

    #expect(try await active() == [PayActiveChat(own: "own", peers: ["ana"])])
  }

  @Test("a linked device names the DID of its own and no other")
  func linkedDevice() async throws {
    try await chat("chat", at: 900)
    try await wrote("chat", from: "own-chat", at: 800)
    try await chat("elsewhere", at: 800)
    try await devices.putOwnDevice(
      OwnDeviceRecord(
        id: "phone", name: "", platform: "", main: true, linkOurDid: "", linkPeerDid: ""))
    try await devices.putThisDevice(
      DeviceRecord(rootDid: "own-chat", deviceDid: "device-chat", ik: Data(), thisDevice: true))

    #expect(try await active() == [PayActiveChat(own: "device-chat", peers: [])])
  }
}
