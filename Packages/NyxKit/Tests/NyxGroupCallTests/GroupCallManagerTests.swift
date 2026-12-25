import Foundation
import NyxCallProtocol
import NyxDomain
import Testing
import os

@testable import NyxGroupCall

/// What the manager does around the room: the start is announced once we are in it, and a hang-up
/// before that announces nothing.
@Suite(.timeLimit(.minutes(1)))
struct GroupCallManagerTests {
  private static let mailbox = "did:me"
  private static let grantBody = """
    {"sfu":"wss://sfu.example","token":"jwt","ice_transport_policy":"relay","ttl_s":600,\
    "ice_servers":[{"urls":["turns:turn.example:443?transport=tcp"],"username":"1:ab",\
    "credential":"c"}]}
    """

  private let log = OSAllocatedUnfairLock(initialState: [String]())
  private let isTor = OSAllocatedUnfairLock(initialState: false)
  private let connectEntered = AsyncStream.makeStream(of: Void.self)
  private let connectRelease = AsyncStream.makeStream(of: Void.self)
  private let roster = AsyncStream.makeStream(of: Set<String>.self)
  private let rows = AsyncStream.makeStream(of: [GroupCall].self)
  private static let now: Int64 = 1_800_000_000_000
  private let ended = OSAllocatedUnfairLock(initialState: [UUID]())
  private let flushRelease = AsyncStream.makeStream(of: Void.self)

  private func manager(
    blockConnect: Bool, linked: Bool = false, joinable: GroupCall? = nil, blockFlush: Bool = false,
    ringing: UUID? = nil
  ) -> (GroupCallManager, StubMedia) {
    let log = log
    let isTor = isTor
    let media = StubMedia(
      log: log, entered: connectEntered.continuation,
      release: blockConnect ? connectRelease.stream : nil)
    let gate = scriptedGate(
      control: ScriptedControl([.acked]), isMailbox: { _ in true },
      clearnet: ScriptedRoute(
        reply: .success(GroupCallJoinReply(status: 200, body: Data(Self.grantBody.utf8))),
        hits: OSAllocatedUnfairLock(initialState: 0)),
      onion: ScriptedRoute(
        reply: .success(GroupCallJoinReply(status: 404, body: Data())),
        hits: OSAllocatedUnfairLock(initialState: 0)))
    let members = roster.stream
    let manager = GroupCallManager(
      gate: gate, store: StubStore(log: log, rows: rows.stream, joinable: joinable),
      outbox: StubOutbox(log: log, release: blockFlush ? flushRelease.stream : nil),
      context: { _ in
        GroupCallContext(
          ourDid: Self.mailbox,
          members: [
            Self.mailbox: GroupCallMemberInfo(name: "Me"),
            "did:a": GroupCallMemberInfo(name: "Ana"),
          ])
      },
      members: { _ in members }, makeMedia: { media }, makeChannel: { _ in IdentityChannel() },
      system: StubSystem(log: log, ended: ended), isLinked: { linked },
      leavesTor: { isTor.withLock { $0 } },
      holdSession: { held in log.withLock { $0.append("hold \(held)") } },
      takeRing: { $0 == "c" ? ringing : nil },
      nowMs: { Self.now })
    return (manager, media)
  }

  @Test("the start is announced after the room is connected, once")
  func announcedAfterConnect() async {
    let (manager, _) = manager(blockConnect: false)

    let entry = await manager.start(groupId: "g", video: false, warned: false)

    #expect(entry.callId != nil)
    let events = log.withLock { $0 }
    let connect = events.firstIndex(of: "connect")
    let insert = events.firstIndex(of: "insert")
    let owe = events.firstIndex(of: "oweStart")
    #expect(connect != nil && insert != nil && owe != nil)
    #expect(connect! < insert! && insert! < owe!)
    #expect(events.filter { $0 == "oweStart" }.count == 1)
    await manager.hangUp()
  }

  @Test("a linked device starts and joins nothing, and names no room")
  func refusedOnALinkedDevice() async {
    let (manager, _) = manager(blockConnect: false, linked: true)

    #expect(
      await manager.start(groupId: "g", video: false, warned: true) == .failed(.mainDeviceOnly))
    #expect(await manager.join(callId: "c", warned: true) == .failed(.mainDeviceOnly))

    #expect(log.withLock { $0 }.isEmpty)
    #expect(await !manager.isInCall)
  }

  @Test("a hang-up while joining announces neither a start nor an end")
  func hangUpBeforeConnect() async {
    let (manager, _) = manager(blockConnect: true)
    let starting = Task { await manager.start(groupId: "g", video: false, warned: false) }
    for await _ in connectEntered.stream { break }

    await manager.hangUp()
    connectRelease.continuation.yield()
    _ = await starting.value

    let events = log.withLock { $0 }
    #expect(!events.contains("insert"))
    #expect(!events.contains("oweStart"))
    #expect(!events.contains("oweEnd"))
  }

  @Test(
    "a call started at the same time with a lower id is joined instead of ours, only then",
    arguments: [
      ("00000000-0000-4000-8000-000000000000", now, true),
      ("00000000-0000-4000-8000-000000000000", now - 1, false),
      ("ffffffff-ffff-4fff-bfff-ffffffffffff", now, false),
    ])
  func yieldsToTheLowerCall(other: String, storedAt: Int64, yields: Bool) async throws {
    let (manager, _) = manager(blockConnect: false)
    let ours = try #require(await manager.start(groupId: "g", video: false, warned: false).callId)
    func row(_ id: String, at: Int64, ended: Bool = false) -> GroupCall {
      GroupCall(
        callId: id, groupId: "g", starterDid: "did:a",
        secret: GroupCallSecret(bytes: Data(repeating: 1, count: 32)), video: false,
        startedAt: at, endedAt: ended ? at : nil, own: id == ours)
    }

    rows.continuation.yield([row(other, at: storedAt)])
    if !yields { rows.continuation.yield([row(ours, at: Self.now, ended: true)]) }
    for _ in 0..<400 where await manager.isInCall { try? await Task.sleep(for: .milliseconds(5)) }
    for _ in 0..<400 where yields && !log.withLock({ $0.contains("lookup \(other)") }) {
      try? await Task.sleep(for: .milliseconds(5))
    }

    #expect(log.withLock { $0.contains("lookup \(other)") } == yields)
  }

  @Test(
    "a call goes on once the route is Tor only with its IP warning accepted",
    arguments: [true, false])
  func routeChanged(warned: Bool) async {
    let (manager, _) = manager(blockConnect: false)
    _ = await manager.start(groupId: "g", video: false, warned: warned)
    #expect(await manager.isInCall)

    isTor.withLock { $0 = true }
    await manager.routeChanged()

    #expect(await manager.isInCall == warned)
    await manager.hangUp()
  }

  @Test("an accepted IP warning is for the call it was shown for, not for the lower one")
  func warningStaysWithItsCall() async {
    let (manager, _) = manager(blockConnect: false)
    _ = await manager.start(groupId: "g", video: false, warned: true)
    #expect(await manager.isInCall)
    isTor.withLock { $0 = true }
    let lower = "00000000-0000-4000-8000-000000000000"

    rows.continuation.yield([
      GroupCall(
        callId: lower, groupId: "g", starterDid: "did:a",
        secret: GroupCallSecret(bytes: Data(repeating: 1, count: 32)), video: false,
        startedAt: Self.now, endedAt: nil, own: false)
    ])
    for _ in 0..<400 where await manager.isInCall { try? await Task.sleep(for: .milliseconds(5)) }
    #expect(await !manager.isInCall)
    try? await Task.sleep(for: .milliseconds(50))

    #expect(!log.withLock { $0.contains("lookup \(lower)") })
  }

  private static let videoCall = GroupCall(
    callId: "c", groupId: "g", starterDid: "did:a",
    secret: GroupCallSecret(bytes: Data(repeating: 1, count: 32)), video: true, startedAt: now,
    endedAt: nil, own: false)

  @Test(
    "a join that answers a ring goes on under its system call with the camera off",
    arguments: [true, false])
  func joinOfARing(rang: Bool) async {
    let (manager, _) = manager(blockConnect: false, joinable: Self.videoCall)
    let uuid = UUID()

    let entry = await manager.join(
      callId: "c", warned: false, ring: rang ? GroupCallRingAnswer(system: uuid) : nil)

    #expect(entry == .started(callId: "c"))
    #expect(log.withLock { $0.contains("reportStarted") } == !rang)
    #expect(await manager.controls?.camera == !rang)
    if rang { await manager.systemEnded(uuid) } else { await manager.hangUp() }
    #expect(await !manager.isInCall)
    #expect(ended.withLock { $0.count } == 1)
    #expect(ended.withLock { $0 == [uuid] } == rang)
  }

  @Test("a join from the chat takes over the system call that rings, with the camera of its call")
  func joinFromTheChatWhileItRings() async {
    let uuid = UUID()
    let (manager, _) = manager(blockConnect: false, joinable: Self.videoCall, ringing: uuid)

    _ = await manager.join(callId: "c", warned: false)

    #expect(log.withLock { !$0.contains("reportStarted") })
    #expect(await manager.controls?.camera == true)
    await manager.hangUp()
    #expect(ended.withLock { $0 } == [uuid])
  }

  @Test("a call keeps the session open from its join until its end is stored and sent")
  func holdsTheSession() async throws {
    let (manager, _) = manager(blockConnect: false, joinable: Self.videoCall)

    _ = await manager.join(callId: "c", warned: false)
    #expect(log.withLock { $0.contains("hold true") && !$0.contains("hold false") })
    await manager.hangUp()

    let events = log.withLock { $0 }
    #expect(events.last == "hold false")
    #expect(events.contains("oweEnd"))
  }

  @Test("a call joined while the end of the one before is still being sent is not touched by it")
  func nextCallDuringTheEnd() async {
    let (manager, _) = manager(
      blockConnect: false, joinable: Self.videoCall, blockFlush: true)
    let uuid = UUID()
    _ = await manager.join(callId: "c", warned: false)
    let ending = Task { await manager.hangUp() }
    for _ in 0..<400 where !log.withLock({ $0.contains("oweEnd") }) {
      try? await Task.sleep(for: .milliseconds(5))
    }

    _ = await manager.join(callId: "c", warned: false, ring: GroupCallRingAnswer(system: uuid))
    flushRelease.continuation.finish()
    await ending.value
    #expect(await manager.isInCall)
    await manager.systemEnded(uuid)

    #expect(await !manager.isInCall)
    #expect(ended.withLock { $0.last } == uuid)
  }

  @Test(
    "an answered ring ended or muted on the system before its join took it stays so",
    arguments: [true, false])
  func actedOnBeforeTheJoin(ends: Bool) async {
    let (manager, _) = manager(blockConnect: false, joinable: Self.videoCall)
    let uuid = UUID()
    if ends { await manager.systemEnded(uuid) } else { await manager.systemMuted(uuid, true) }

    let entry = await manager.join(
      callId: "c", warned: false, ring: GroupCallRingAnswer(system: uuid))

    #expect(entry == (ends ? .replaced : .started(callId: "c")))
    #expect(await manager.controls?.muted == (ends ? nil : true))
    #expect(ended.withLock { $0.isEmpty })
    await manager.hangUp()
  }

  @Test("our own removal from the group ends the call and announces nothing")
  func removedFromTheGroup() async {
    let (manager, _) = manager(blockConnect: false)
    _ = await manager.start(groupId: "g", video: false, warned: false)
    roster.continuation.yield([Self.mailbox, "did:a"])

    roster.continuation.yield(["did:a"])
    for _ in 0..<400 where await manager.isInCall { try? await Task.sleep(for: .milliseconds(5)) }

    #expect(await !manager.isInCall)
    #expect(!log.withLock { $0 }.contains("oweEnd"))
    #expect(log.withLock { $0 }.contains("reportEnded"))
  }
}

extension GroupCallManager {
  /// The controls of the call in progress.
  fileprivate var controls: GroupCallControls? {
    get async { isInCall ? await observe().first { _ in true }?.controls : nil }
  }
}

extension GroupCallEntry {
  fileprivate var callId: String? {
    if case .started(let id) = self { id } else { nil }
  }
}

final class StubMedia: GroupCallMedia, @unchecked Sendable {
  let events = AsyncStream<GroupCallMediaEvent> { _ in }
  private let log: OSAllocatedUnfairLock<[String]>
  private let entered: AsyncStream<Void>.Continuation
  private let release: AsyncStream<Void>?

  init(
    log: OSAllocatedUnfairLock<[String]>, entered: AsyncStream<Void>.Continuation,
    release: AsyncStream<Void>?
  ) {
    self.log = log
    self.entered = entered
    self.release = release
  }

  func prepare(callId: String, pid: String) async {}
  func connect(grant: GroupCallJoinGrant) async throws {
    entered.yield()
    if let release { for await _ in release { break } }
    log.withLock { $0.append("connect") }
  }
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

private struct IdentityChannel: GroupCallKeyChannel {
  func seal(_ plaintext: Data, for memberDid: String) async -> Data? { plaintext }
  func open(_ ciphertext: Data, from memberDid: String) async -> Data? { ciphertext }
}

private struct StubStore: GroupCallStore {
  let log: OSAllocatedUnfairLock<[String]>
  /// The rows of the first call's watch; every later one sees none.
  let rows: OSAllocatedUnfairLock<AsyncStream<[GroupCall]>?>
  let joinable: GroupCall?

  init(
    log: OSAllocatedUnfairLock<[String]>, rows: AsyncStream<[GroupCall]>, joinable: GroupCall?
  ) {
    self.log = log
    self.joinable = joinable
    self.rows = OSAllocatedUnfairLock(initialState: rows)
  }

  func insertIfAbsent(_ call: GroupCall) async throws -> Bool {
    log.withLock { $0.append("insert") }
    return true
  }
  func call(callId: String) async throws -> GroupCall? {
    log.withLock { $0.append("lookup \(callId)") }
    return joinable
  }
  func live(groupId: String) async throws -> [GroupCall] { [] }
  func observeCalls(groupId: String) -> AsyncStream<[GroupCall]> {
    rows.withLock { rows in
      defer { rows = nil }
      return rows ?? AsyncStream { _ in }
    }
  }
  func end(callId: String, at: Int64) async throws -> Bool {
    log.withLock { $0.append("end") }
    return true
  }
  func expire(startedBefore before: Int64, at: Int64) async throws {}
}

private struct StubOutbox: GroupCallOutbox {
  let log: OSAllocatedUnfairLock<[String]>
  var release: AsyncStream<Void>?
  func oweGroupCallStart(_ start: GroupCallStartBody) async throws {
    log.withLock { $0.append("oweStart") }
  }
  func oweGroupCallEnd(groupId: String, callId: String) async throws {
    log.withLock { $0.append("oweEnd") }
  }
  func flushGroupCalls() async {
    if let release { for await _ in release {} }
  }
}

private struct StubSystem: GroupCallSystem {
  let log: OSAllocatedUnfairLock<[String]>
  let ended: OSAllocatedUnfairLock<[UUID]>
  func reportStarted(uuid: UUID, hasVideo: Bool) async {
    log.withLock { $0.append("reportStarted") }
  }
  func reportConnected(uuid: UUID) async {}
  func reportEnded(uuid: UUID, failed: Bool) async {
    log.withLock { $0.append("reportEnded") }
    ended.withLock { $0.append(uuid) }
  }
}
