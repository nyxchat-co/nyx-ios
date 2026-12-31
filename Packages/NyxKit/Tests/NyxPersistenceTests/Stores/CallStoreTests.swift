import Foundation
import NyxDomain
import Testing

@testable import NyxPersistence

/// The call log's visibility: the Calls tab never lists a call of a hidden conversation.
@Suite(.timeLimit(.minutes(1)))
struct CallStoreTests {
  private let storage: StoreDatabase

  init() async throws {
    storage = try StoreDatabase()
    for (id, hidden) in [("shown", false), ("hidden", true)] {
      try await storage.conversations.insertConversation(
        ConversationRecord(
          id: id, displayName: id, participants: "[]", timestamp: 1_000, type: "DIRECT",
          isHidden: hidden))
      try await storage.calls.file(
        CallLogEntry(
          callID: "call-\(id)", conversationID: id, direction: .incoming, media: [.audio],
          outcome: .missed, createdAt: 2_000, connectedAt: nil, endedAt: 2_000))
    }
  }

  @Test("should leave the calls of a hidden conversation out of the log and its named rows")
  func hiddenPeerIsFiltered() async throws {
    var log = storage.calls.observeLog().makeAsyncIterator()
    var rows = storage.calls.observeLogRows().makeAsyncIterator()

    #expect(await log.next()?.map(\.callID) == ["call-shown"])
    #expect(await rows.next()?.map(\.entry.callID) == ["call-shown"])
  }

  @Test(
    "should name and draw a contact as we do in the log and on the call, and mark a hidden chat's")
  func nicknamedPeer() async throws {
    for (id, hidden) in [("shown", false), ("hidden", true)] {
      try await storage.conversations.insertConversation(
        ConversationRecord(
          id: id, displayName: id,
          participants:
            #"[{"userId":"us","displayName":"Me","role":"OWNER","isCurrentUser":true,"joinedAt":1},{"userId":"peer-\#(id)","displayName":"Ana","role":"MEMBER","isCurrentUser":false,"joinedAt":1}]"#,
          timestamp: 1_000, type: "DIRECT", isHidden: hidden))
      try await storage.contacts.insertContact(
        ContactRecord(id: id, displayName: "Ana", did: "peer-\(id)", nickname: "Mum"))
      try await storage.conversations.setContactPicture(
        conversationId: id, jpeg: Data([0xFF, 0xD8, 0xFF, 1]), now: 7)
      // Writing the chat again took its calls with it
      try await storage.calls.file(
        CallLogEntry(
          callID: "call-\(id)", conversationID: id, direction: .incoming, media: [.audio],
          outcome: .missed, createdAt: 2_000, connectedAt: nil, endedAt: 2_000))
    }

    var rows = storage.calls.observeLogRows().makeAsyncIterator()
    let logged = await rows.next()
    #expect(logged?.map(\.displayName) == ["Mum"])
    let ours = AttachmentImageRef.contactAvatar(
      of: "shown", localRev: 7, hasAvatar: false, avatarRev: 0)
    #expect(logged?.map(\.picture) == [ours])
    let outgoing = try #require(try await storage.calls.callPeer(conversationID: "shown"))
    let incoming = try #require(try await storage.calls.peer(from: "peer-shown", to: "us"))
    #expect([outgoing, incoming].map(\.displayName) == ["Mum", "Mum"])
    #expect([outgoing, incoming].map(\.picture) == [ours, ours])
    #expect(!outgoing.isHidden && !incoming.isHidden)
    #expect(try await storage.calls.callPeer(conversationID: "hidden")?.isHidden == true)
    #expect(try await storage.calls.peer(from: "peer-hidden", to: "us")?.isHidden == true)
  }

  @Test(
    "should delete the calls of one contact only, or the calls asked for, or all that are visible")
  func deletesLocally() async throws {
    try await storage.calls.file(
      CallLogEntry(
        callID: "call-shown-2", conversationID: "shown", direction: .outgoing, media: [.video],
        outcome: .answered, createdAt: 3_000, connectedAt: 3_100, endedAt: 4_000))

    try await storage.calls.delete(callIDs: ["call-shown-2"])
    #expect(try await storage.calls.log(conversationID: "shown").map(\.callID) == ["call-shown"])

    try await storage.calls.deleteLog(conversationID: "shown")
    #expect(try await storage.calls.log(conversationID: "shown").isEmpty)
    #expect(try await storage.calls.log(conversationID: "hidden").map(\.callID) == ["call-hidden"])

    try await storage.calls.file(
      CallLogEntry(
        callID: "call-shown-3", conversationID: "shown", direction: .incoming, media: [.audio],
        outcome: .missed, createdAt: 5_000, connectedAt: nil, endedAt: 5_000))
    try await storage.calls.deleteVisible()
    #expect(try await storage.calls.log(conversationID: "shown").isEmpty)
    #expect(try await storage.calls.log(conversationID: "hidden").map(\.callID) == ["call-hidden"])
  }

  @Test("should keep a hidden conversation's own thread log")
  func hiddenThreadKeepsItsCalls() async throws {
    #expect(try await storage.calls.log(conversationID: "hidden").map(\.callID) == ["call-hidden"])
  }

  @Test(
    "should read a conversation as muted while the mute runs, and not once it ran out or when none",
    arguments: [
      (Int64.max, true), (Int64(Date().timeIntervalSince1970 * 1_000) + 3_600_000, true),
      (Int64(1_000), false), (Int64?.none, false),
    ] as [(Int64?, Bool)])
  func mutedConversation(mutedUntil: Int64?, muted: Bool) async throws {
    try await storage.conversations.insertConversation(
      ConversationRecord(
        id: "m", displayName: "m", participants: "[]", mutedUntil: mutedUntil, timestamp: 1_000,
        type: "DIRECT"))

    #expect(await storage.calls.isMuted(conversationID: "m") == muted)
  }
}
