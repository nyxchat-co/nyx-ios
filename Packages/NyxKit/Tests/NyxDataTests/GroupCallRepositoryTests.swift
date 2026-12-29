import Foundation
import NyxCallProtocol
import NyxDomain
import NyxFoundation
import Testing
import os

@testable import NyxData

/// What a group's `gcall-start` and `gcall-end` do on this device: one row per call id, a chat's
/// own mute, and an end that closes a call of that group only.
@Suite(.timeLimit(.minutes(1)))
struct GroupCallRepositoryTests {
  private static let now: Int64 = 1_700_000_000_000

  private let store = MemoryGroupCallStore()
  private let repository: GroupCallRepositoryImpl
  private let isInWithOthers = OSAllocatedUnfairLock(initialState: false)
  /// What each look at the room finds, and how often it was looked at.
  private let counts = OSAllocatedUnfairLock(initialState: [Int?]())
  private let looks = OSAllocatedUnfairLock(initialState: 0)
  private let waits = OSAllocatedUnfairLock(initialState: [Int64]())
  private let isIn = OSAllocatedUnfairLock(initialState: false)

  init() {
    repository = GroupCallRepositoryImpl(
      store: store, isIn: { [isIn] _ in isIn.withLock { $0 } },
      isInWithOthers: { [isInWithOthers] _ in isInWithOthers.withLock { $0 } },
      rootOf: { $0 == "did:1.phone" ? "did:1" : $0 },
      countIn: { [counts, looks] _ in
        looks.withLock { $0 += 1 }
        return counts.withLock { $0.isEmpty ? nil : $0.removeFirst() }
      },
      sleep: { [waits] ms in
        waits.withLock { $0.append(ms) }
        try? await Task.sleep(for: .milliseconds(100))
      },
      clock: ManualClock(wallMillis: Self.now))
  }

  private func start(_ id: String = "6f1c2b3a-0d4e-4f5a-8b6c-7d8e9f0a1b2c") -> GroupCallStartBody {
    GroupCallStartBody(groupId: "g1", callId: id, secret: .random(), video: false)
  }

  private func group(muted: Bool = false, hidden: Bool = false, members: Int = 3) -> Conversation {
    Conversation(
      id: "g1", name: "Family",
      participants: (0..<members).map {
        Participant(
          userId: "did:\($0)", displayName: "P\($0)", avatarUrl: nil, role: .member, joinedAt: 0,
          isCurrentUser: $0 == 0)
      }, lastMessage: nil, unreadCount: 0, isPinned: false, mutedUntil: muted ? Int64.max : nil,
      createdAt: 0, updatedAt: 0, type: .group, status: .active, avatarUrl: nil,
      isHidden: hidden)
  }

  @Test("a start is recorded once, and a replay of it changes nothing")
  func recordsOnce() async throws {
    let first = try await repository.applyStart(
      start(), from: "did:1", conversation: group(), receivedAt: Self.now)
    let again = try await repository.applyStart(
      start(), from: "did:1", conversation: group(), receivedAt: Self.now)

    #expect(first != nil)
    #expect(again == nil)
    #expect(await store.rows.count == 1)
  }

  @Test("a start our own device sent is recorded as our call: no notice and no ring")
  func ownStartNeverRings() async throws {
    let recorded = try await repository.applyStart(
      start(), from: "did:0", conversation: group(), receivedAt: Self.now)

    #expect(recorded != nil)
    #expect(recorded?.notice == nil)
    #expect(await store.rows.first?.own == true)
  }

  @Test("a muted chat records the call and posts nothing")
  func mutedStaysSilent() async throws {
    let recorded = try await repository.applyStart(
      start(), from: "did:1", conversation: group(muted: true), receivedAt: Self.now)

    #expect(recorded != nil)
    #expect(recorded?.notice == nil)
  }

  @Test(
    "a start that may ring leaves its notice to the ring, and one in a larger group posts it",
    arguments: [(8, nil, .chat), (9, .chat, nil)]
      as [(Int, NotificationKind?, NotificationKind?)])
  func noticeOfAStart(members: Int, posted: NotificationKind?, left: NotificationKind?) async throws
  {
    var incoming = repository.incoming.read().makeAsyncIterator()

    let recorded = try await repository.applyStart(
      start(), from: "did:1", conversation: group(members: members), receivedAt: Self.now)

    #expect(recorded == RecordedGroupCall(notice: posted))
    #expect(await incoming.next()?.notice == left)
  }

  @Test("a hidden chat posts the plain chat kind, as a chat message does, and does not ring")
  func hiddenPostsTheChatKind() async throws {
    var incoming = repository.incoming.read().makeAsyncIterator()

    let recorded = try await repository.applyStart(
      start(), from: "did:1", conversation: group(hidden: true), receivedAt: Self.now)

    #expect(recorded?.notice == .chat)
    #expect(await incoming.next()?.silenced == true)
  }

  @Test("a start older than its room is a replay of a finished call and is dropped")
  func oldStartIsDropped() async throws {
    let recorded = try await repository.applyStart(
      start(), from: "did:1", conversation: group(),
      receivedAt: Self.now - GroupCallLimits.roomLifetimeMs - 1)

    #expect(recorded == nil)
    #expect(await store.rows.isEmpty)
  }

  @Test("an end closes the call of its own group, once")
  func endClosesTheCall() async throws {
    let body = start()
    _ = try await repository.applyStart(
      body, from: "did:1", conversation: group(), receivedAt: Self.now)

    let elsewhere = try await repository.applyEnd(
      GroupCallEndBody(groupId: "g2", callId: body.callId), from: "did:1", at: Self.now)
    let ended = try await repository.applyEnd(
      GroupCallEndBody(groupId: "g1", callId: body.callId), from: "did:1", at: Self.now)
    let twice = try await repository.applyEnd(
      GroupCallEndBody(groupId: "g1", callId: body.callId), from: "did:1", at: Self.now)

    #expect(!elsewhere)
    #expect(ended)
    #expect(!twice)
    #expect(await store.rows.first?.secret == nil)
  }

  struct End: Sendable, CustomTestStringConvertible {
    let testDescription: String
    var from = "did:2"
    var finds: [Int?] = []
    var joined = false
    let looks: Int
    let closes: Bool
  }

  static let ends: [End] = [
    End(testDescription: "end from the starter", from: "did:1", looks: 0, closes: true),
    End(
      testDescription: "end from the starter, another device", from: "did:1.phone", looks: 0,
      closes: true),
    End(testDescription: "end from another member, 0", finds: [0], looks: 1, closes: true),
    End(testDescription: "end from another member, timeout", finds: [nil], looks: 1, closes: true),
    End(
      testDescription: "end from another member, 1, then 0", finds: [1, 0], looks: 2,
      closes: true),
    End(
      testDescription: "end from another member, 1, then 1", finds: [1, 1], looks: 2,
      closes: false),
    End(
      testDescription: "end from another member, in the call alone", joined: true, looks: 0,
      closes: true),
  ]

  @Test(
    "an end counts at once from the starter, and from another member by the room", arguments: ends)
  func whoEnds(row: End) async throws {
    let body = start()
    _ = try await repository.applyStart(
      body, from: "did:1", conversation: group(), receivedAt: Self.now)
    counts.withLock { $0 = row.finds }
    isIn.withLock { $0 = row.joined }
    let end = GroupCallEndBody(groupId: "g1", callId: body.callId)

    let atOnce = try await repository.applyEnd(end, from: row.from, at: Self.now)
    // A second end while the first is checked asks nothing more
    if row.finds.count == 2 {
      _ = try await repository.applyEnd(end, from: row.from, at: Self.now)
    }
    for _ in 0..<400 where await store.rows.first?.isLive == row.closes {
      try await Task.sleep(for: .milliseconds(5))
    }
    try await Task.sleep(for: .milliseconds(150))

    #expect(atOnce == (row.looks == 0))
    #expect(await store.rows.first?.isLive == !row.closes)
    #expect(looks.withLock { $0 } == row.looks)
    #expect(waits.withLock { $0 } == (row.looks == 2 ? [11_000] : []))
  }

  @Test("an end of a call this device is in with others closes nothing")
  func endWhileWithOthers() async throws {
    let body = start()
    _ = try await repository.applyStart(
      body, from: "did:1", conversation: group(), receivedAt: Self.now)
    isInWithOthers.withLock { $0 = true }

    #expect(
      try await !repository.applyEnd(
        GroupCallEndBody(groupId: "g1", callId: body.callId), from: "did:1", at: Self.now))
    #expect(await store.rows.first?.isLive == true)
  }

  @Test("the ring stream carries the member count and whether the chat is silent")
  func ringStream() async throws {
    var incoming = repository.incoming.read().makeAsyncIterator()

    _ = try await repository.applyStart(
      start(), from: "did:1", conversation: group(muted: true, members: 5), receivedAt: Self.now)

    let event = await incoming.next()
    #expect(event?.memberCount == 5)
    #expect(event?.silenced == true)
  }
}

private actor MemoryGroupCallStore: GroupCallStore {
  private(set) var rows: [GroupCall] = []

  func insertIfAbsent(_ call: GroupCall) async throws -> Bool {
    if rows.contains(where: { $0.callId == call.callId }) { return false }
    rows.append(call)
    return true
  }

  func call(callId: String) async throws -> GroupCall? { rows.first { $0.callId == callId } }

  func live(groupId: String) async throws -> [GroupCall] {
    rows.filter { $0.groupId == groupId && $0.isLive }.sorted { $0.callId < $1.callId }
  }

  nonisolated func observeCalls(groupId: String) -> AsyncStream<[GroupCall]> {
    AsyncStream { $0.finish() }
  }

  func end(callId: String, at: Int64) async throws -> Bool {
    guard let index = rows.firstIndex(where: { $0.callId == callId && $0.endedAt == nil }) else {
      return false
    }
    let call = rows[index]
    rows[index] = GroupCall(
      callId: call.callId, groupId: call.groupId, starterDid: call.starterDid, secret: nil,
      video: call.video, startedAt: call.startedAt, endedAt: at, own: call.own)
    return true
  }

  func expire(startedBefore before: Int64, at: Int64) async throws {}
}
