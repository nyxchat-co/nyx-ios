import Foundation
import NyxCallProtocol
import NyxDomain
import NyxGroupCall
import NyxNetwork
import NyxProtocol
import Testing
import os

@testable import NyxAppCore

/// The strip of a chat over the real service, manager and gate, through a call that this device
/// starts and leaves first.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct GroupCallStripRunTests {
  private nonisolated static let ourDid = "did:peer:2.EzMailbox"

  struct Row: Sendable, CustomTestStringConvertible {
    let testDescription: String
    /// What the peeks of the room count after we left, nil for no answer; the last one stays.
    let counts: [Int?]
    let staysShown: Bool
  }

  nonisolated static let rows = [
    // The mediator keeps a count for a while, so the first one still has Ana
    Row(testDescription: "she leaves too", counts: [1, 0], staysShown: false),
    Row(testDescription: "she is still there", counts: [1], staysShown: true),
    Row(testDescription: "no peek is answered", counts: [nil], staysShown: true),
  ]

  @Test("a call left with a member in it keeps its strip until its room is empty", arguments: rows)
  func stripAfterWeLeaveFirst(row: Row) async throws {
    let store = RowStore()
    let rooms = OSAllocatedUnfairLock(initialState: [RoomStub]())
    let route = RoomRoute(counts: row.counts)
    let service = GroupCallsService(
      manager: try Self.manager(store: store, rooms: rooms, route: route), store: { store },
      offered: { true }, nowMs: Self.nowMs)
    let shown = OSAllocatedUnfairLock<String?>(initialState: nil)
    let strip = Task {
      for await next in service.observeJoinable(groupId: "g") {
        shown.withLock { $0 = next?.callId }
      }
    }
    defer { strip.cancel() }

    let entry = await service.start(groupId: "g", video: false, warned: true)
    let call = try #require(try await store.live(groupId: "g").first)
    let callId = call.callId
    #expect(entry == .started(callId: callId))
    let room = try #require(rooms.withLock { $0.first })
    for event in Self.anaJoins(call, room: room) {
      room.sink.yield(event)
    }
    await Self.wait(seconds: 5) { await service.manager.isWithOthers(callId: callId) }
    await service.hangUp()
    #expect(await service.manager.leftAt(callId: callId) != nil)

    await Self.wait(seconds: 12) { route.peeks.withLock { $0 } == 1 }
    #expect(shown.withLock { $0 } == callId)
    await Self.wait(seconds: 12) { route.peeks.withLock { $0 } == 2 }
    #expect(route.peeks.withLock { $0 } == 2)
    // Enough for the answer to reach the strip, and too short for the next peek
    try await Task.sleep(for: .milliseconds(500))

    #expect(shown.withLock { $0 } == (row.staysShown ? callId : nil))
    // A tap on the call button goes back to it, or starts a new one
    #expect(await service.openCall(groupId: "g") == (row.staysShown ? callId : nil))
    if row.staysShown {
      #expect(
        await service.join(callId: callId, warned: true, from: .strip) == .started(callId: callId))
      await service.hangUp()
    }
  }

  private nonisolated static let nowMs: @Sendable () -> Int64 = {
    Int64(Date().timeIntervalSince1970 * 1_000)
  }

  private static func wait(seconds: Int, until isTrue: () async -> Bool) async {
    for _ in 0..<(seconds * 50) where await !isTrue() {
      try? await Task.sleep(for: .milliseconds(20))
    }
  }

  /// Ana comes to the room and proves herself to us.
  private static func anaJoins(_ call: GroupCall, room: RoomStub) -> [GroupCallMediaEvent] {
    guard let secret = call.secret else { return [] }
    let ana = GroupCallPid.make(secret: secret, groupDid: "did:a")
    let key = GroupCallDataMessage.key(
      call: call.callId, pid: ana, index: 0, key: Data(repeating: 5, count: 32))
    let proof = GroupCallPacket.seal(
      key.encoded(), key: secret.dcKey, sender: ana, recipient: room.ownPid.withLock { $0 })
    return [
      .peers([GroupCallPeerSnapshot(pid: ana, muted: false, camera: false, speaking: false)]),
      .peerJoined(ana), .data(from: ana, payload: proof ?? Data()),
    ]
  }

  private static func manager(
    store: RowStore, rooms: OSAllocatedUnfairLock<[RoomStub]>, route: RoomRoute
  ) throws -> GroupCallManager {
    GroupCallManager(
      gate: GroupCallGate(
        client: try ContainerHarness().container.mediatorControlClient,
        mailboxControl: AckingControl(), isMailbox: { _ in true }, clearnet: route, onion: route),
      store: store, outbox: NoOutbox(),
      context: { _ in
        GroupCallContext(
          ourDid: ourDid,
          members: [
            ourDid: GroupCallMemberInfo(name: "Me"), "did:a": GroupCallMemberInfo(name: "Ana"),
          ])
      },
      members: { _ in AsyncStream { _ in } },
      makeMedia: {
        let room = RoomStub()
        rooms.withLock { $0.append(room) }
        return room
      },
      makeChannel: { _ in OpenChannel() }, system: NoSystem(), seats: RootSeats(),
      isOnMailbox: { _ in false }, firstWriteHeld: { _ in false }, keepPairsHeld: {},
      releasePairs: {}, isLinked: { false }, introduce: { _ in },
      leavesTor: { true }, isLocked: { false }, nowMs: nowMs)
  }
}

/// A mediator that grants every join and counts the room as `counts` says.
private struct RoomRoute: GroupCallJoinRoute {
  let counts: [Int?]
  let peeks = OSAllocatedUnfairLock(initialState: 0)

  func post(_ body: Data, path: String, host: Int, isolation: String) async throws
    -> GroupCallJoinReply
  {
    guard path.hasSuffix("peek") else {
      return GroupCallJoinReply(
        status: 200,
        body: Data(
          """
          {"sfu":"wss://sfu.example","token":"jwt","ice_transport_policy":"relay","ttl_s":600,\
          "ice_servers":[{"urls":["turns:turn.example:443?transport=tcp"],"username":"1:ab",\
          "credential":"c"}]}
          """.utf8))
    }
    let before = peeks.withLock {
      $0 += 1
      return $0 - 1
    }
    guard let count = counts[min(before, counts.count - 1)] else {
      throw GroupCallJoinRouteError.badResponse
    }
    return GroupCallJoinReply(status: 200, body: Data(#"{"n":\#(count)}"#.utf8))
  }
  func release(_ isolation: String) {}
}

private struct AckingControl: WhistleControl {
  func request(
    whistleDid: String, type: String, requires: Set<MediatorFeature>, members: JSONObject,
    id: String?, timeout: Duration
  ) async throws -> ControlReply { ControlReply(result: .acked, connectionId: 1) }
  func authentications() -> AsyncStream<String> { AsyncStream { $0.finish() } }
}

private struct OpenChannel: GroupCallKeyChannel {
  func seal(_ plaintext: Data, for seatDid: String) async -> Data? { plaintext }
  func open(
    _ ciphertext: Data, from seatDid: String, accept: @escaping @Sendable (Data) -> Bool
  ) async -> Data? {
    accept(ciphertext) ? ciphertext : nil
  }
}

private final class RowStore: GroupCallStore {
  private let rows = OSAllocatedUnfairLock(initialState: [GroupCall]())
  private let watchers = OSAllocatedUnfairLock(
    initialState: [AsyncStream<[GroupCall]>.Continuation]())

  func insertIfAbsent(_ call: GroupCall) async throws -> Bool {
    let all = rows.withLock {
      $0.append(call)
      return $0
    }
    for watcher in watchers.withLock({ $0 }) { watcher.yield(all) }
    return true
  }
  func call(callId: String) async -> GroupCall? {
    rows.withLock { $0.first { $0.callId == callId } }
  }
  func live(groupId: String) async throws -> [GroupCall] { rows.withLock { $0 } }
  func observeCalls(groupId: String) -> AsyncStream<[GroupCall]> {
    let (stream, watcher) = AsyncStream.makeStream(of: [GroupCall].self)
    watcher.yield(rows.withLock { $0 })
    watchers.withLock { $0.append(watcher) }
    return stream
  }
  func markJoined(callId: String, at: Int64) async throws {}
  func end(callId: String, at: Int64) async throws -> Bool { false }
  func expire(startedBefore before: Int64, at: Int64) async throws {}
}

private final class RoomStub: GroupCallMedia {
  let events: AsyncStream<GroupCallMediaEvent>
  let sink: AsyncStream<GroupCallMediaEvent>.Continuation
  let ownPid = OSAllocatedUnfairLock(initialState: "")

  init() { (events, sink) = AsyncStream.makeStream(of: GroupCallMediaEvent.self) }

  func prepare(callId: String, pid: String) async { ownPid.withLock { $0 = pid } }
  func connect(grant: GroupCallJoinGrant) async throws {}
  func disconnect() async {}
  func setMicrophone(enabled: Bool) async {}
  func setCamera(enabled: Bool) async {}
  func flipCamera() async {}
  func send(_ payload: Data, to pid: String) async throws {}
  func makeOwnKey(at index: Int) async -> Data? { Data(repeating: 1, count: 32) }
  func ownKey(at index: Int) async -> Data? { Data(repeating: 1, count: 32) }
  func pendingOwnKey() async -> Data? { nil }
  func ratchetOwnKey() async -> (index: Int, key: Data)? { nil }
  func activateOwnKey(at index: Int) async {}
  func setKey(_ key: Data, of pid: String, at index: Int) async {}
  func dropKeys(of pid: String) async {}
  func setProven(_ pids: Set<String>) async {}
}
