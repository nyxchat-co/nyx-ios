import Foundation
import GRDB
import NyxCallProtocol
import NyxDomain
import Testing

@testable import NyxPersistence

/// `group_calls`: one row per call id, the live ones in the order the banner follows, and a secret
/// that goes when its call ends.
@Suite(.timeLimit(.minutes(1)))
struct GroupCallStoreTests {
  private let storage: StoreDatabase
  private let secret = GroupCallSecret.random()

  init() async throws {
    storage = try StoreDatabase()
    try await storage.conversations.insertConversation(
      ConversationRecord(
        id: "g1", displayName: "g1", participants: "[]", timestamp: 1_000, type: "GROUP"))
  }

  private func call(_ id: String, at startedAt: Int64 = 2_000) -> GroupCall {
    GroupCall(
      callId: id, groupId: "g1", starterDid: "did:a", secret: secret, video: false,
      startedAt: startedAt, endedAt: nil, own: false)
  }

  @Test("should keep the first row of a call id, and say so")
  func insertsOnce() async throws {
    #expect(try await storage.groupCalls.insertIfAbsent(call("b")))
    #expect(try await !storage.groupCalls.insertIfAbsent(call("b", at: 9_000)))

    #expect(try await storage.groupCalls.call(callId: "b")?.startedAt == 2_000)
    #expect(try await storage.groupCalls.call(callId: "b")?.secret == secret)
  }

  @Test("should list the live calls of a group by call id, and drop the secret when one ends")
  func liveOrderAndEnd() async throws {
    _ = try await storage.groupCalls.insertIfAbsent(call("b"))
    _ = try await storage.groupCalls.insertIfAbsent(call("a"))

    #expect(try await storage.groupCalls.live(groupId: "g1").map(\.callId) == ["a", "b"])
    #expect(try await storage.groupCalls.end(callId: "a", at: 5_000))
    #expect(try await !storage.groupCalls.end(callId: "a", at: 6_000))

    let ended = try await storage.groupCalls.call(callId: "a")
    #expect(ended?.endedAt == 5_000)
    #expect(ended?.secret == nil)
    #expect(try await storage.groupCalls.live(groupId: "g1").map(\.callId) == ["b"])
  }

  @Test("should end the calls older than their room and keep the newer ones")
  func expiresOldCalls() async throws {
    _ = try await storage.groupCalls.insertIfAbsent(call("old", at: 1_000))
    _ = try await storage.groupCalls.insertIfAbsent(call("new", at: 9_000))

    try await storage.groupCalls.expire(startedBefore: 5_000, at: 10_000)

    #expect(try await storage.groupCalls.live(groupId: "g1").map(\.callId) == ["new"])
    #expect(try await storage.groupCalls.call(callId: "old")?.secret == nil)
  }

  @Test("should keep when this device last joined a call, whatever is announced of it after")
  func keepsTheLastJoin() async throws {
    _ = try await storage.groupCalls.insertIfAbsent(call("a"))
    #expect(try await storage.groupCalls.call(callId: "a")?.joinedAt == nil)

    try await storage.groupCalls.markJoined(callId: "a", at: 3_000)
    try await storage.groupCalls.markJoined(callId: "a", at: 7_000)
    _ = try await storage.groupCalls.insertIfAbsent(call("a"))
    _ = try await storage.groupCalls.end(callId: "a", at: 9_000)

    #expect(try await storage.groupCalls.call(callId: "a")?.joinedAt == 7_000)
    let observed = try #require(
      await storage.groupCalls.observeCalls(groupId: "g1").first { _ in true })
    #expect(observed.map(\.joinedAt) == [7_000])
  }

  @Test("should go with its group")
  func cascadesWithTheGroup() async throws {
    _ = try await storage.groupCalls.insertIfAbsent(call("a"))

    try await storage.database.write { db in
      try db.execute(sql: "DELETE FROM conversations WHERE id = 'g1'")
    }

    #expect(try await storage.groupCalls.call(callId: "a") == nil)
  }
}
