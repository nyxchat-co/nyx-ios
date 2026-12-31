import Foundation
import GRDB
import NyxDomain
import NyxFoundation
import NyxPersistence
import NyxProtocol
import NyxTestSupport
import Testing

@testable import NyxData

/// What waits for a linked device that has no DID in a chat yet: it is kept, bounded, and leaves on
/// that chat's own mailboxes once there is a DID to send it to.
@Suite(.timeLimit(.minutes(1)))
struct LinkedBacklogTests {
  private static let theirsDid = "did:mb:theirs1"

  private struct Routes: SyncRoutes {
    var pairs: [String: (our: String, peer: String)] = [:]
    var maximum = true

    func perConversation() async -> Bool { maximum }

    func isIsolated(_ ourDid: String) async -> Bool { maximum && ourDid.hasPrefix("did:mb:") }

    func isolatedDid(ofConversation conversationId: String) async throws -> String? {
      pairs[conversationId]?.our
    }

    func pair(of device: OwnDeviceRecord, conversationId: String) async throws -> (
      our: String, peer: String
    )? { pairs[conversationId] }

    func conversation(from: String, to: String) async throws -> String? { nil }

    func conversation(ofPeer peerDid: String) async -> String? { nil }
  }

  private static let paired = Routes(pairs: [
    "c1": ("did:mb:ours1", theirsDid), "c2": ("did:mb:ours2", "did:mb:theirs2"),
  ])

  private let db: TestDatabase
  private let wire = ScriptedControlWire()
  private let store: SyncStore
  private let clock = ManualClock(wallMillis: 10_000)

  init() async throws {
    db = try TestDatabase()
    store = SyncStore(database: db.database)
    try await db.deviceStore.putOwnDevice(
      OwnDeviceRecord(
        id: "d1", name: "Laptop", platform: "ios", main: false, linkOurDid: "link-ours",
        linkPeerDid: "link-theirs"))
    for id in ["c1", "c2"] {
      try await db.insert(
        conversationRecord(
          id: id,
          participants: [
            participant("did:peer:2.EzMe", "Me", isCurrentUser: true),
            participant("did:peer:2.Ez\(id)", "Ana", isCurrentUser: false),
          ]))
    }
  }

  private func outbox(_ routes: Routes) -> SyncOutbox {
    SyncOutbox(
      store: store, devices: db.deviceStore, conversations: db.conversations,
      contacts: db.contacts, wire: wire, routes: routes, clock: clock)
  }

  private func relay(
    _ outbox: SyncOutbox, _ id: String, in conversation: String = "c1",
    type: DIDCommType = .basicMessage, body: String = "hi"
  ) async throws {
    let device = try #require(try await db.deviceStore.ownDevices().first)
    try await outbox.relay(
      conversationId: conversation, from: "did:peer:2.Ez\(conversation)", receivedAt: 2,
      inner: SyncInner.inner(id: id, type: type.rawValue, body: body, createdTime: 1), to: [device])
  }

  private func queuedIds(_ conversation: String = "c1") async throws -> [String] {
    try await store.pending(deviceId: "d1").filter { $0.conversationId == conversation }
      .compactMap {
        try JSONObject(parsing: $0.body).optJSONObject("inner")?.optString("id")
      }
  }

  @Test("the kept copies leave at their chat's link-up once it has a pair, and at no other time")
  func leaveAtTheChatsLinkUp() async throws {
    try await relay(outbox(Routes()), "m1")
    try await relay(outbox(Routes()), "m2", in: "c2")
    let filed = outbox(Self.paired)

    await filed.flush()
    await filed.flush(mailbox: "did:mb:ours9", authenticatedAt: 10_000)
    #expect(wire.sent.isEmpty, "no connect and no other chat's link sends them")

    await filed.flush(mailbox: "did:mb:ours1", authenticatedAt: 10_000)
    #expect(wire.sent.map(\.from) == ["did:mb:ours1"])
    #expect(wire.sent.map(\.to) == [Self.theirsDid])
    #expect(try await queuedIds() == [])
    #expect(try await queuedIds("c2") == ["m2"])

    clock.advance(by: .seconds(1))
    try await relay(outbox(Routes()), "m3")
    await filed.flush(mailbox: "did:mb:ours1", authenticatedAt: 10_000)
    #expect(try await queuedIds() == ["m3"], "what was queued after the link-up waits")
  }

  @Test("a session with our device on a chat's mailbox sends that chat's copies, a peer's does not")
  func aSessionWithOurDeviceSends() async throws {
    try await db.deviceStore.putThisDevice(
      DeviceRecord(
        rootDid: "did:mb:ours1", deviceDid: Self.theirsDid, ik: Data(repeating: 1, count: 32),
        ownerDeviceId: "d1"))
    try await relay(outbox(Routes()), "m1")
    let filed = outbox(Self.paired)

    await filed.sessionReady(ourDid: "did:mb:ours1", peerDid: "did:peer:2.Ezc1")
    #expect(wire.sent.isEmpty)

    await filed.sessionReady(ourDid: "did:mb:ours1", peerDid: Self.theirsDid)
    #expect(wire.sent.map(\.from) == ["did:mb:ours1"])
    #expect(try await queuedIds() == [])
  }

  struct Cap: Sendable, CustomTestStringConvertible {
    let testDescription: String
    var maximum = true
    let count: Int
    var bodyBytes = 0
    let kept: Int
  }

  static let caps = [
    Cap(testDescription: "1,001 copies", count: 1_001, kept: 1_000),
    Cap(testDescription: "past 2 MiB", count: 70, bodyBytes: 32_000, kept: 65),
    Cap(testDescription: "below Maximum", maximum: false, count: 1_001, kept: 1_001),
  ]

  @Test("at Maximum a chat keeps its newest copies, and no other chat loses one", arguments: caps)
  func capped(row: Cap) async throws {
    let outbox = outbox(Routes(maximum: row.maximum))
    try await relay(outbox, "other", in: "c2")
    let body = String(repeating: "a", count: row.bodyBytes)

    for index in 1...row.count {
      try await relay(outbox, "m\(index)", body: body)
    }

    let ids = try await queuedIds()
    #expect(ids.count == row.kept)
    #expect(ids.first == "m\(row.count - row.kept + 1)")
    #expect(ids.last == "m\(row.count)")
    #expect(try await queuedIds("c2") == ["other"])
  }

  @Test("a delete asked for is not counted among the copies, and never goes for the cap")
  func deletesAreNotCopies() async throws {
    let outbox = outbox(Routes())
    try await relay(outbox, "gone", type: .messageDelete, body: #"{"ids":["x"]}"#)

    for index in 1...1_001 {
      try await relay(outbox, "m\(index)")
    }

    let ids = try await queuedIds()
    #expect(ids.count == 1_001)
    #expect(ids.first == "gone")
  }

  enum Gone: CaseIterable {
    case deletedForMe, deletedForEveryone, lookedAt
  }

  @Test("a message that is gone here already is not queued", arguments: Gone.allCases)
  func goneIsNotQueued(_ gone: Gone) async throws {
    var record = MessageRecord(
      id: "row-1", wireId: "m1", conversationId: "c1", senderId: "did:peer:2.Ezc1",
      content: "hi", timestamp: 1, status: "DELIVERED", type: "TEXT")
    record.viewOnce = gone == .lookedAt
    try await db.messages.insertMessage(record)
    switch gone {
    case .deletedForMe:
      _ = try await db.messages.deleteMessageById("row-1")
      try await db.messages.insertTombstone(
        MessageTombstoneRecord(
          senderDid: "did:peer:2.Ezc1", messageId: "m1", conversationId: "c1", createdAt: 1,
          purgeAt: 1_000_000))
    case .deletedForEveryone:
      _ = try await db.messages.markErased(messageId: "row-1", deletedAt: 2)
    case .lookedAt:
      _ = try await db.messages.markViewed(messageId: "row-1", viewedAt: 2)
    }
    let outbox = outbox(Routes())

    try await relay(outbox, "m1")
    try await relay(outbox, "e1", type: .messageEdit, body: #"{"id":"m1","at":3,"text":"x"}"#)
    try await relay(outbox, "d1", type: .messageDelete, body: #"{"ids":["m1"]}"#)

    #expect(try await queuedIds() == ["d1"], "only the delete still has to be told")
  }

  @Test("messages moved to another row of their chat take their queued copies along")
  func copiesMoveWithTheirMessages() async throws {
    try await db.messages.insertMessage(
      MessageRecord(
        id: "row-1", wireId: "m1", conversationId: "c1", senderId: "did:peer:2.Ezc1",
        content: "hi", timestamp: 1, status: "DELIVERED", type: "TEXT"))
    try await relay(outbox(Routes()), "m1")

    _ = try await db.messages.moveMessagesToConversation(
      fromConversationId: "c1", toConversationId: "c2")

    #expect(try await queuedIds("c2") == ["m1"])
    let body = try #require(try await store.pending(deviceId: "d1").first?.body)
    #expect(try JSONObject(parsing: body).optString("conv") == "c2")
    _ = try await db.messages.deleteMessageById("row-1")
    #expect(try await store.pending(deviceId: "d1").isEmpty)
  }

  @Test("below Maximum the relayed copy leaves on the link pair")
  func onTheLinkPairBelowMaximum() async throws {
    let outbox = outbox(Routes(maximum: false))

    try await relay(outbox, "m1")
    await outbox.flush()

    #expect(wire.sent.map(\.from) == ["link-ours"])
    #expect(try await queuedIds() == [])
  }
}
