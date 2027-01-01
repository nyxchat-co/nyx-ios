import Foundation
import NyxCallProtocol
import Testing
import os

@testable import NyxGroupCall

private final class RecordingMedia: GroupCallMedia, @unchecked Sendable {
  let events = AsyncStream<GroupCallMediaEvent> { _ in }
  struct Log {
    var sent: [(pid: String, payload: Data)] = []
    var keys: [String: [Int: Data]] = [:]
    var made: [Int] = []
    var activated: [Int] = []
    var dropped: [String] = []
    var ratchets = 0
    var ops: [String] = []
    var pending: Data?
    var proven: Set<String> = []
  }
  let log = OSAllocatedUnfairLock(initialState: Log())

  func prepare(callId: String, pid: String) async { log.withLock { $0.ops.append("prepare") } }
  func connect(grant: GroupCallJoinGrant) async throws { log.withLock { $0.ops.append("connect") } }
  func disconnect() async {}
  func setMicrophone(enabled: Bool) async {}
  func setCamera(enabled: Bool) async {}
  func flipCamera() async {}
  func send(_ payload: Data, to pid: String) async throws {
    log.withLock { $0.sent.append((pid, payload)) }
  }
  func makeOwnKey(at index: Int) async -> Data? {
    log.withLock {
      $0.made.append(index)
      $0.ops.append("make")
      let key = Data(repeating: UInt8(0x10 + $0.made.count), count: 32)
      $0.pending = key
      return key
    }
  }
  func ownKey(at index: Int) async -> Data? { Data(repeating: UInt8(index + 1), count: 32) }
  func pendingOwnKey() async -> Data? { log.withLock { $0.pending } }
  func ratchetOwnKey() async -> (index: Int, key: Data)? {
    log.withLock {
      $0.ratchets += 1
      return (0, Data(repeating: 0x7f, count: 32))
    }
  }
  func activateOwnKey(at index: Int) async {
    log.withLock {
      $0.activated.append(index)
      $0.ops.append("activate")
      $0.pending = nil
    }
  }
  func setKey(_ key: Data, of pid: String, at index: Int) async {
    log.withLock { $0.keys[pid, default: [:]][index] = key }
  }
  func dropKeys(of pid: String) async { log.withLock { $0.dropped.append(pid) } }
  func setProven(_ pids: Set<String>) async { log.withLock { $0.proven = pids } }
}

/// A channel whose "ciphertext" is the plaintext behind a prefix naming the pair, so the tests
/// see who a message was sealed for.
private struct PrefixChannel: GroupCallKeyChannel {
  /// What a session opened and the caller then refused, which the real channel rolls back.
  var refused = OSAllocatedUnfairLock(initialState: 0)
  /// Whether there is a session to seal in.
  var canSeal = true

  func seal(_ plaintext: Data, for seatDid: String) async -> Data? {
    canSeal ? Data("\(seatDid)|".utf8) + plaintext : nil
  }
  func open(
    _ ciphertext: Data, from seatDid: String, accept: @escaping @Sendable (Data) -> Bool
  ) async -> Data? {
    let prefix = Data("\(seatDid)|".utf8)
    guard ciphertext.starts(with: prefix) else { return nil }
    let plain = Data(ciphertext.dropFirst(prefix.count))
    guard accept(plain) else {
      refused.withLock { $0 += 1 }
      return nil
    }
    return plain
  }
}

@Suite struct GroupCallKeysTests {
  private static let sharedSecret = GroupCallSecret(bytes: Data(0..<32))!
  private var secret: GroupCallSecret { Self.sharedSecret }
  private let roster = ["did:a", "did:b"]
  private let ownPid = GroupCallPid.make(secret: Self.sharedSecret, groupDid: "did:me")

  /// A roster of members who sit under their roots, with `devices` as further seats.
  private static func seats(_ members: [String], devices: [String: String] = [:])
    -> GroupCallRoster
  {
    GroupCallRoster(
      seats: Dictionary(uniqueKeysWithValues: members.map { ($0, $0) }).merging(devices) { $1 })
  }

  private struct Harness {
    let keys: GroupCallKeys
    let media: RecordingMedia
    let pidA: String
    let pidB: String
    let published: OSAllocatedUnfairLock<[[String: GroupCallSeat]]>
    let channel: PrefixChannel
    var proven: [String: String] {
      published.withLock { $0.last }?.mapValues(\.member) ?? [:]
    }
    var provenSeats: [String: String] {
      published.withLock { $0.last }?.mapValues(\.did) ?? [:]
    }
  }

  private func harness(
    seats: GroupCallRoster? = nil, ourSeat: String = "did:me", canSeal: Bool = true,
    asked: @escaping @Sendable (String, String) async -> Void = { _, _ in },
    now: @escaping @Sendable () -> Int64 = { 0 }
  ) -> Harness {
    let media = RecordingMedia()
    let published = OSAllocatedUnfairLock(initialState: [[String: GroupCallSeat]]())
    let channel = PrefixChannel(canSeal: canSeal)
    let keys = GroupCallKeys(
      media: media, channel: channel, secret: secret, callId: "call",
      ownPid: ownPid, ourSeat: ourSeat, ourRoot: "did:me",
      roster: seats ?? Self.seats(roster),
      provenChanged: { proven in published.withLock { $0.append(proven) } }, asked: asked,
      now: now)
    return Harness(
      keys: keys, media: media, pidA: GroupCallPid.make(secret: secret, groupDid: "did:a"),
      pidB: GroupCallPid.make(secret: secret, groupDid: "did:b"), published: published,
      channel: channel)
  }

  /// What we sent to `pid`: nil for a cover, the message otherwise.
  private func message(_ sent: (pid: String, payload: Data), member: String) async
    -> GroupCallDataMessage?
  {
    guard
      let body = GroupCallPacket.open(
        sent.payload, key: secret.dcKey, sender: ownPid, recipient: sent.pid),
      !body.isEmpty,
      let plain = await PrefixChannel().open(body, from: member, accept: { _ in true })
    else { return nil }
    return GroupCallDataMessage.decode(plain)
  }

  /// A packet from `pid`, as the SFU delivers it to us.
  private func packet(
    _ message: GroupCallDataMessage, from pid: String, member: String, root: String? = nil
  ) async -> Data {
    let sealed = await PrefixChannel().seal(message.encoded(root: root), for: member)!
    return GroupCallPacket.seal(sealed, key: secret.dcKey, sender: pid, recipient: ownPid)!
  }

  private func prove(_ h: Harness, _ pid: String, member: String, index: Int = 0) async {
    let key = GroupCallDataMessage.key(
      call: "call", pid: pid, index: index, key: Data(repeating: 5, count: 32))
    await h.keys.received(await packet(key, from: pid, member: member), from: pid)
  }

  @Test func theFirstKeyIsMadeAtIndexZeroAndUsed() async {
    let h = harness()
    await h.keys.start()
    #expect(h.media.log.withLock { $0.made } == [0])
    #expect(h.media.log.withLock { $0.activated } == [0])
  }

  @Test func aPresentParticipantIsAskedThenSentOurKeySealedForItsMemberOnceProven() async throws {
    let h = harness()
    await h.keys.peerPresent(h.pidA)
    await prove(h, h.pidA, member: "did:a")
    let sent = h.media.log.withLock { $0.sent }
    try #require(sent.map(\.pid) == [h.pidA, h.pidA])
    #expect(await message(sent[0], member: "did:a") == .need(call: "call", pid: ownPid))
    #expect(
      await message(sent[1], member: "did:a")
        == .key(call: "call", pid: ownPid, index: 0, key: Data(repeating: 1, count: 32)))
  }

  @Test func everyPacketIsOneSizeWhateverItCarries() async throws {
    let h = harness()
    await h.keys.peerPresent(h.pidA)
    await h.keys.peerJoined(h.pidB)
    await prove(h, h.pidA, member: "did:a")
    let need = GroupCallDataMessage.need(call: "call", pid: h.pidB)
    await h.keys.received(await packet(need, from: h.pidB, member: "did:b"), from: h.pidB)
    await h.keys.peerLeft(h.pidA)
    let sent = h.media.log.withLock { $0.sent }
    #expect(sent.count >= 2)
    #expect(Set(sent.map(\.payload.count)) == [GroupCallPacket.size])
  }

  @Test func aParticipantThatIsNotOnTheRosterGetsOneCover() async throws {
    let h = harness()
    await h.keys.peerPresent(GroupCallPid.make(secret: secret, groupDid: "did:stranger"))
    let sent = h.media.log.withLock { $0.sent }
    #expect(sent.count == 1)
    #expect(await message(try #require(sent.first), member: "did:stranger") == nil)
  }

  @Test func aReceivedKeyIsInstalledOnlyWhenCallPidAndIndexMatch() async throws {
    let h = harness()
    await h.keys.peerPresent(h.pidA)
    let good = GroupCallDataMessage.key(
      call: "call", pid: h.pidA, index: 0, key: Data(repeating: 9, count: 32))
    let wrongCall = GroupCallDataMessage.key(
      call: "other", pid: h.pidA, index: 0, key: Data(repeating: 8, count: 32))
    let wrongPid = GroupCallDataMessage.key(
      call: "call", pid: "someone", index: 0, key: Data(repeating: 7, count: 32))
    let wrongIndex = GroupCallDataMessage.key(
      call: "call", pid: h.pidA, index: 3, key: Data(repeating: 6, count: 32))
    for message in [wrongCall, wrongPid, wrongIndex] {
      await h.keys.received(await packet(message, from: h.pidA, member: "did:a"), from: h.pidA)
    }
    #expect(h.media.log.withLock { $0.keys }.isEmpty)
    #expect(h.proven.isEmpty)
    await h.keys.received(await packet(good, from: h.pidA, member: "did:a"), from: h.pidA)
    #expect(h.media.log.withLock { $0.keys[h.pidA] } == [0: Data(repeating: 9, count: 32)])
  }

  @Test func aKeyFromAPidThatLeftIsDroppedAndDoesNotBringThePidBack() async throws {
    let h = harness()
    await h.keys.peerPresent(h.pidA)
    await prove(h, h.pidA, member: "did:a")
    await h.keys.peerLeft(h.pidA)
    h.media.log.withLock { $0.keys = [:] }

    await prove(h, h.pidA, member: "did:a")

    #expect(h.media.log.withLock { $0.keys }.isEmpty)
    #expect(h.proven.isEmpty)
    // The same pid in a new session is taken once it proves itself again
    await h.keys.peerJoined(h.pidA)
    await prove(h, h.pidA, member: "did:a")
    #expect(h.proven == [h.pidA: "did:a"])
  }

  @Test func aKeyThatArrivesBeforeThePidIsReportedProvesItOnceItIs() async throws {
    let h = harness()
    await prove(h, h.pidA, member: "did:a")
    #expect(h.proven.isEmpty)
    await h.keys.peerPresent(h.pidA)
    #expect(h.proven == [h.pidA: "did:a"])
  }

  @Test func theMediaHearsOnlyTheProvenPids() async throws {
    let h = harness()
    await h.keys.peerPresent(h.pidA)
    await h.keys.peerPresent(h.pidB)
    #expect(h.media.log.withLock { $0.proven }.isEmpty)
    await prove(h, h.pidA, member: "did:a")
    #expect(h.media.log.withLock { $0.proven } == [h.pidA])
    await h.keys.peerLeft(h.pidA)
    #expect(h.media.log.withLock { $0.proven }.isEmpty)
  }

  @Test func aPidWithAValidTagAndNoRatchetMessageIsNeverProven() async throws {
    let h = harness()
    await h.keys.peerPresent(h.pidA)
    await h.keys.peerJoined(h.pidB)
    // A packet of the secret's holder, whose body no session of the member opens
    let forged = GroupCallPacket.seal(
      Data("forged".utf8), key: secret.dcKey, sender: h.pidA, recipient: ownPid)!
    await h.keys.received(forged, from: h.pidA)
    // A message of A's session delivered under B's pid
    let key = GroupCallDataMessage.key(
      call: "call", pid: h.pidB, index: 0, key: Data(repeating: 6, count: 32))
    let sealed = await PrefixChannel().seal(key.encoded(), for: "did:a")!
    await h.keys.received(
      GroupCallPacket.seal(sealed, key: secret.dcKey, sender: h.pidB, recipient: ownPid)!,
      from: h.pidB)
    #expect(h.proven.isEmpty)
    #expect(h.media.log.withLock { $0.keys }.isEmpty)
  }

  @Test func aMessageThatOpensProvesItsPidAndAKeyThatDoesNotMatchDoesNot() async throws {
    let h = harness()
    await h.keys.peerPresent(h.pidA)
    await h.keys.peerPresent(h.pidB)
    await prove(h, h.pidA, member: "did:a")
    let wrongPid = GroupCallDataMessage.key(
      call: "call", pid: "someone", index: 0, key: Data(repeating: 6, count: 32))
    await h.keys.received(await packet(wrongPid, from: h.pidB, member: "did:b"), from: h.pidB)
    #expect(h.proven == [h.pidA: "did:a"])
  }

  @Test func aNeedProves() async throws {
    let h = harness()
    await h.keys.peerPresent(h.pidA)
    let need = GroupCallDataMessage.need(call: "call", pid: h.pidA)
    await h.keys.received(await packet(need, from: h.pidA, member: "did:a"), from: h.pidA)
    #expect(h.proven == [h.pidA: "did:a"])
  }

  @Test func aPacketReplayedUnderAnotherSendersNameOpensNothing() async throws {
    let h = harness()
    await h.keys.peerPresent(h.pidA)
    await h.keys.peerPresent(h.pidB)
    let key = GroupCallDataMessage.key(
      call: "call", pid: h.pidA, index: 0, key: Data(repeating: 6, count: 32))
    let fromA = await packet(key, from: h.pidA, member: "did:a")
    await h.keys.received(fromA, from: h.pidB)
    #expect(h.proven.isEmpty)
  }

  @Test func aMessageThatDoesNotOpenIsDropped() async throws {
    let h = harness()
    await h.keys.peerPresent(h.pidA)
    let message = GroupCallDataMessage.key(
      call: "call", pid: h.pidA, index: 1, key: Data(repeating: 9, count: 32))
    await h.keys.received(await packet(message, from: h.pidA, member: "did:b"), from: h.pidA)
    #expect(h.media.log.withLock { $0.keys }.isEmpty)
  }

  @Test func aLeaverIsDroppedFromTheKeyRingAndFromTheProvenSet() async {
    let h = harness()
    await h.keys.peerPresent(h.pidA)
    await prove(h, h.pidA, member: "did:a")
    #expect(h.proven == [h.pidA: "did:a"])
    await h.keys.peerLeft(h.pidA)
    #expect(h.media.log.withLock { $0.dropped } == [h.pidA])
    #expect(h.proven.isEmpty)
  }

  @Test func theKeysAreStartedBeforeTheRoomIsConnected() async throws {
    let h = harness()
    let grant = GroupCallJoinGrant(
      sfuURL: "wss://sfu.example", token: "t", ice: IceServersGrant(servers: [], ttlSeconds: 600),
      ttlSeconds: 600)
    try await h.keys.open(grant: grant)
    #expect(h.media.log.withLock { $0.ops } == ["prepare", "make", "activate", "connect"])
    await h.keys.peerPresent(h.pidA)
    #expect(h.media.log.withLock { $0.sent }.count == 1)
  }

  @Test func aMemberRemovedDuringTheCallGetsNoKeysAndNoRotatedKey() async throws {
    let clock = OSAllocatedUnfairLock(initialState: Int64(0))
    let h = harness(now: { clock.withLock { $0 } })
    await h.keys.peerPresent(h.pidA)
    await h.keys.peerPresent(h.pidB)
    await prove(h, h.pidA, member: "did:a")
    await prove(h, h.pidB, member: "did:b")
    let before = h.media.log.withLock { $0.sent.count }

    await h.keys.rosterChanged(Self.seats(["did:b"]))
    #expect(h.media.log.withLock { $0.dropped } == [h.pidA])
    #expect(h.proven == [h.pidB: "did:b"])
    clock.withLock { $0 = 3_000 }
    await h.keys.tick()

    // Still in the room, its pid gets the packet of nothing that a pid of nobody gets
    let sent = h.media.log.withLock { $0.sent }.dropFirst(before)
    #expect(sent.map(\.pid) == [h.pidB, h.pidA])
    if let cover = sent.last { #expect(await message(cover, member: "did:a") == nil) }
    #expect(h.media.log.withLock { $0.made } == [0])

    // its pid is refused from now on, as a sender and as a newcomer
    await prove(h, h.pidA, member: "did:a", index: 7)
    await h.keys.peerJoined(h.pidA)
    clock.withLock { $0 = 6_000 }
    await h.keys.tick()
    #expect(h.media.log.withLock { $0.keys[h.pidA] } == [0: Data(repeating: 5, count: 32)])
    #expect(h.proven == [h.pidB: "did:b"])
    // The cover a pid of nobody gets
    let after = h.media.log.withLock { $0.sent }.dropFirst(before)
    #expect(after.map(\.pid) == [h.pidB, h.pidA, h.pidA])
    if let cover = after.last { #expect(await message(cover, member: "did:a") == nil) }
  }

  @Test func aMembersOtherDeviceIsTakenUpAgainWhenTheMembersDidMoves() async {
    let h = harness(seats: Self.seats(["did:a"], devices: ["did:a2": "did:a"]))
    let device = GroupCallPid.make(secret: secret, groupDid: "did:a2")
    let key = GroupCallDataMessage.key(
      call: "call", pid: device, index: 0, key: Data(repeating: 5, count: 32))
    await h.keys.peerPresent(device)
    await h.keys.received(
      await packet(key, from: device, member: "did:a2", root: "did:a"), from: device)
    #expect(h.proven == [device: "did:a"])

    await h.keys.rosterChanged(Self.seats(["did:new"], devices: ["did:a2": "did:new"]))
    #expect(h.proven == [:])
    await h.keys.received(
      await packet(key, from: device, member: "did:a2", root: "did:new"), from: device)

    #expect(h.proven == [device: "did:new"])
  }

  @Test("a device whose seat a roster does not list is taken up by a later one that does")
  func aSeatListedAgainIsTakenUp() async {
    let h = harness(seats: Self.seats(["did:a"], devices: ["did:a2": "did:a"]))
    let device = GroupCallPid.make(secret: secret, groupDid: "did:a2")
    let key = GroupCallDataMessage.key(
      call: "call", pid: device, index: 0, key: Data(repeating: 5, count: 32))
    await h.keys.peerPresent(device)
    await h.keys.received(
      await packet(key, from: device, member: "did:a2", root: "did:a"), from: device)

    // The device rows have moved to the member's new DID and the member row has not
    await h.keys.rosterChanged(Self.seats(["did:a"]))
    #expect(h.proven == [:])
    let before = h.media.log.withLock { $0.sent.count }
    await h.keys.rosterChanged(Self.seats(["did:new"], devices: ["did:a2": "did:new"]))

    // Asked again, and proven only by what it says now
    #expect(h.media.log.withLock { $0.sent }.dropFirst(before).map(\.pid) == [device])
    #expect(h.proven == [:])
    await h.keys.received(
      await packet(key, from: device, member: "did:a2", root: "did:new"), from: device)
    #expect(h.proven == [device: "did:new"])
  }

  @Test func aMemberAddedDuringTheCallMapsAndAPidThatWasInTheRoomBeforeIsClaimed() async throws {
    let h = harness()
    let pidNew = GroupCallPid.make(secret: secret, groupDid: "did:new")
    await h.keys.peerPresent(pidNew)

    await h.keys.rosterChanged(Self.seats(["did:a", "did:b", "did:new"]))
    let sent = try #require(h.media.log.withLock { $0.sent }.last)
    #expect(sent.pid == pidNew)
    #expect(await message(sent, member: "did:new") != nil)

    await prove(h, pidNew, member: "did:new")
    #expect(h.proven == [pidNew: "did:new"])
  }

  @Test func aNeedDuringAPendingSwitchIsAnsweredWithThePendingKey() async throws {
    let clock = OSAllocatedUnfairLock(initialState: Int64(0))
    let h = harness(now: { clock.withLock { $0 } })
    await h.keys.peerPresent(h.pidA)
    await h.keys.peerPresent(h.pidB)
    await prove(h, h.pidB, member: "did:b")
    await h.keys.peerLeft(h.pidB)
    clock.withLock { $0 = 3_000 }
    await h.keys.tick()
    let pending = try #require(await h.media.pendingOwnKey())
    let before = h.media.log.withLock { $0.sent.count }

    let need = GroupCallDataMessage.need(call: "call", pid: h.pidA)
    await h.keys.received(await packet(need, from: h.pidA, member: "did:a"), from: h.pidA)

    let answer = try #require(h.media.log.withLock { $0.sent }.dropFirst(before).last)
    #expect(
      await message(answer, member: "did:a")
        == .key(call: "call", pid: ownPid, index: 0, key: pending))
  }

  @Test func aRotationGivesEveryoneInTheRoomOnePacketAndOnlyTheProvenOnesTheKey() async throws {
    let clock = OSAllocatedUnfairLock(initialState: Int64(0))
    let h = harness(now: { clock.withLock { $0 } })
    let pidC = GroupCallPid.make(secret: secret, groupDid: "did:c")
    await h.keys.rosterChanged(Self.seats(["did:a", "did:b", "did:c"]))
    await h.keys.peerPresent(h.pidA)
    await h.keys.peerPresent(pidC)
    await prove(h, h.pidA, member: "did:a")
    await prove(h, pidC, member: "did:c")
    await h.keys.peerLeft(pidC)
    clock.withLock { $0 = 2_000 }
    await h.keys.peerPresent(h.pidB)
    let before = h.media.log.withLock { $0.sent.count }

    clock.withLock { $0 = 3_000 }
    await h.keys.tick()

    let sent = Array(h.media.log.withLock { $0.sent }.dropFirst(before))
    #expect(sent.map(\.pid).sorted() == [h.pidA, h.pidB].sorted())
    let a = try #require(sent.first { $0.pid == h.pidA })
    let b = try #require(sent.first { $0.pid == h.pidB })
    #expect(await message(a, member: "did:a") != nil)
    #expect(await message(b, member: "did:b") == nil)
    #expect(Set(sent.map(\.payload.count)) == [GroupCallPacket.size])
  }

  @Test func theNinthPidOfOneMemberGetsACoverNotASealedMessage() async throws {
    let h = harness()
    var pids: [String] = []
    for _ in 0..<8 { pids.append(GroupCallPid.make(secret: secret, groupDid: "did:a")) }
    for pid in pids { await h.keys.peerPresent(pid) }
    await h.keys.peerJoined(GroupCallPid.make(secret: secret, groupDid: "did:a"))

    let sent = h.media.log.withLock { $0.sent }
    var sealed = 0
    for item in sent where await message(item, member: "did:a") != nil { sealed += 1 }
    #expect(sent.count == 9)
    #expect(sealed == 8)
  }

  @Test func anUnprovenJoinerCausesNoRatchetStepAndTwoProofsInOneWindowShareOne() async throws {
    let clock = OSAllocatedUnfairLock(initialState: Int64(0))
    let h = harness(now: { clock.withLock { $0 } })
    await h.keys.peerJoined(h.pidA)
    await h.keys.peerJoined(h.pidB)
    for now in stride(from: Int64(500), through: 4_000, by: 500) {
      clock.withLock { $0 = now }
      await h.keys.tick()
    }
    #expect(h.media.log.withLock { $0.ratchets } == 0)

    clock.withLock { $0 = 10_000 }
    await prove(h, h.pidA, member: "did:a")
    clock.withLock { $0 = 10_300 }
    await prove(h, h.pidB, member: "did:b")
    clock.withLock { $0 = 10_500 }
    await h.keys.tick()
    #expect(h.media.log.withLock { $0.ratchets } == 1)
  }

  @Test func aReconnectDropsWhoIsGoneAdmitsWhoIsNewAndSendsOurKeyAndANeedToTheProven() async throws
  {
    let clock = OSAllocatedUnfairLock(initialState: Int64(0))
    let h = harness(now: { clock.withLock { $0 } })
    await h.keys.peerPresent(h.pidA)
    await h.keys.peerPresent(h.pidB)
    await prove(h, h.pidA, member: "did:a")
    await prove(h, h.pidB, member: "did:b")
    let before = h.media.log.withLock { $0.sent.count }

    await h.keys.reconnected(present: [h.pidB])

    #expect(h.media.log.withLock { $0.dropped } == [h.pidA])
    let sent = Array(h.media.log.withLock { $0.sent }.dropFirst(before))
    #expect(sent.allSatisfy { $0.pid == h.pidB })
    var kinds: [String] = []
    for item in sent {
      switch await message(item, member: "did:b") {
      case .key?: kinds.append("key")
      case .need?: kinds.append("need")
      case nil: kinds.append("cover")
      }
    }
    #expect(kinds.sorted() == ["key", "need"])
    #expect(Set(sent.map(\.payload.count)) == [GroupCallPacket.size])
    clock.withLock { $0 = 3_000 }
    await h.keys.tick()
    #expect(h.media.log.withLock { $0.made } == [0])
  }

  @Test func aReconnectGivesAPidNoMemberTagsTwoCoversLikeEveryoneElse() async throws {
    let h = harness()
    let stranger = GroupCallPid.make(secret: secret, groupDid: "did:stranger")
    await h.keys.peerPresent(h.pidA)
    await h.keys.peerPresent(stranger)
    await prove(h, h.pidA, member: "did:a")
    let before = h.media.log.withLock { $0.sent.count }

    await h.keys.reconnected(present: [h.pidA, stranger])

    let sent = Array(h.media.log.withLock { $0.sent }.dropFirst(before))
    #expect(sent.filter { $0.pid == h.pidA }.count == 2)
    #expect(sent.filter { $0.pid == stranger }.count == 2)
  }

  @Test func aFailingKeyIsAskedForOncePerFiveSeconds() async throws {
    let clock = OSAllocatedUnfairLock(initialState: Int64(0))
    let h = harness(now: { clock.withLock { $0 } })
    await h.keys.peerPresent(h.pidA)
    await prove(h, h.pidA, member: "did:a")
    let before = h.media.log.withLock { $0.sent.count }

    await h.keys.keyFailed(h.pidA)
    await h.keys.keyFailed(h.pidA)
    clock.withLock { $0 = 5_000 }
    await h.keys.keyFailed(h.pidA)

    let sent = Array(h.media.log.withLock { $0.sent }.dropFirst(before))
    #expect(sent.count == 2)
    #expect(await message(sent[0], member: "did:a") == .need(call: "call", pid: ownPid))
  }

  private func sent(_ h: Harness) -> [(pid: String, payload: Data)] {
    h.media.log.withLock { $0.sent }
  }

  struct Claim: Sendable, CustomTestStringConvertible {
    let testDescription: String
    var call = "call"
    var pid: String?
    var root: String?
    var isTaken = false
  }

  static let claims: [Claim] = [
    Claim(testDescription: "the root its member's list gives", root: "did:a", isTaken: true),
    Claim(testDescription: "no root"),
    Claim(testDescription: "another member's root", root: "did:b"),
    Claim(testDescription: "another call", call: "other", root: "did:a"),
    Claim(testDescription: "another pseudonym", pid: "someone", root: "did:a"),
  ]

  @Test(
    "a device's seat is taken only for a message of this call and pid that names its root",
    arguments: claims)
  func deviceSeat(row: Claim) async throws {
    let h = harness(seats: Self.seats(roster, devices: ["did:a2": "did:a"]))
    let pid = GroupCallPid.make(secret: secret, groupDid: "did:a2")
    await h.keys.peerPresent(pid)

    let key = GroupCallDataMessage.key(
      call: row.call, pid: row.pid ?? pid, index: 0, key: Data(repeating: 5, count: 32))
    await h.keys.received(
      await packet(key, from: pid, member: "did:a2", root: row.root), from: pid)

    #expect(h.proven == (row.isTaken ? [pid: "did:a"] : [:]))
    #expect(h.provenSeats == (row.isTaken ? [pid: "did:a2"] : [:]))
    #expect(h.media.log.withLock { $0.keys.isEmpty } != row.isTaken)
    // Refused where the session is stored, so it leaves nothing there either
    #expect(h.channel.refused.withLock { $0 } == (row.isTaken ? 0 : 1))
  }

  struct Asking: Sendable, CustomTestStringConvertible {
    let testDescription: String
    var ourSeat = "did:me2"
    var peer = "did:a"
    var canSeal = true
    let isTold: Bool
  }

  static let asking: [Asking] = [
    Asking(testDescription: "a linked device asks a main device", isTold: true),
    Asking(testDescription: "the main device", ourSeat: "did:me", isTold: false),
    Asking(testDescription: "a linked seat of a member", peer: "did:a2", isTold: false),
    Asking(testDescription: "no session", canSeal: false, isTold: false),
  ]

  @Test("only a need a linked device sealed for a member's main seat is told", arguments: asking)
  func asksAreTold(row: Asking) async {
    let asked = OSAllocatedUnfairLock(initialState: [String]())
    let h = harness(
      seats: Self.seats(roster, devices: ["did:a2": "did:a"]), ourSeat: row.ourSeat,
      canSeal: row.canSeal,
      asked: { _, member in asked.withLock { $0.append(member) } })

    await h.keys.peerPresent(GroupCallPid.make(secret: secret, groupDid: row.peer))

    #expect(asked.withLock { $0 } == (row.isTold ? ["did:a"] : []))
  }

  @Test(
    "a sender under its device DID names its root, one under its root does not",
    arguments: [("did:me", false), ("did:me2", true)])
  func rootNamed(ourSeat: String, names: Bool) async throws {
    let h = harness(ourSeat: ourSeat)
    await h.keys.peerPresent(h.pidA)
    let item = try #require(sent(h).first)
    let body = try #require(
      GroupCallPacket.open(item.payload, key: secret.dcKey, sender: ownPid, recipient: item.pid))
    let plain = try #require(
      await PrefixChannel().open(body, from: "did:a", accept: { _ in true }))

    #expect(String(decoding: plain, as: UTF8.self).contains(#""root":"did:me""#) == names)
  }

  @Test("a seat of our own account gets a cover as it appears and one after the batch, and no more")
  func ownSeatGetsCovers() async throws {
    let clock = OSAllocatedUnfairLock(initialState: Int64(0))
    var seats = Self.seats(roster)
    seats.siblings = ["did:me2"]
    let h = harness(seats: seats, now: { clock.withLock { $0 } })
    let own = GroupCallPid.make(secret: secret, groupDid: "did:me2")
    await h.keys.peerJoined(own)
    #expect(sent(h).map(\.pid) == [own])
    clock.withLock { $0 = GroupCallKeyPlan.joinBatchMs }
    await h.keys.tick()
    #expect(sent(h).map(\.pid) == [own, own])

    // Whatever it says, it is nobody to us
    await prove(h, own, member: "did:me2")
    clock.withLock { $0 = 20_000 }
    await h.keys.tick()
    #expect(sent(h).count == 2)
    #expect(h.proven.isEmpty)
    #expect(h.media.log.withLock { $0.ratchets } == 0)

    // Its leave turns our key, as that of anyone we sent packets to
    let made = h.media.log.withLock { $0.made.count }
    await h.keys.peerLeft(own)
    clock.withLock { $0 = 30_000 }
    await h.keys.tick()
    #expect(h.media.log.withLock { $0.made.count } == made + 1)
  }

  struct Change: Sendable, CustomTestStringConvertible {
    let testDescription: String
    var roster = ["did:a", "did:b"]
    var devices = ["did:a2": "did:a"]
    var rekeyed: Set<String> = []
    let stillProven: [String]
  }

  static let changes: [Change] = [
    Change(testDescription: "nothing changed", stillProven: ["did:a", "did:a2"]),
    Change(testDescription: "the device left the list", devices: [:], stillProven: ["did:a"]),
    Change(
      testDescription: "another list names the device", devices: ["did:a2": "did:b"],
      stillProven: ["did:a"]),
    Change(
      testDescription: "a new identity key of the device", rekeyed: ["did:a2"],
      stillProven: ["did:a"]),
    Change(testDescription: "a new identity key of the root", rekeyed: ["did:a"], stillProven: []),
  ]

  @Test(
    "a seat that left, moved or was rekeyed is dropped as a leaver and the key turns",
    arguments: changes)
  func seatsChange(row: Change) async {
    let clock = OSAllocatedUnfairLock(initialState: Int64(0))
    let h = harness(
      seats: Self.seats(roster, devices: ["did:a2": "did:a"]), now: { clock.withLock { $0 } })
    let device = GroupCallPid.make(secret: secret, groupDid: "did:a2")
    await h.keys.peerPresent(h.pidA)
    await h.keys.peerPresent(device)
    await prove(h, h.pidA, member: "did:a")
    let key = GroupCallDataMessage.key(
      call: "call", pid: device, index: 0, key: Data(repeating: 5, count: 32))
    await h.keys.received(
      await packet(key, from: device, member: "did:a2", root: "did:a"), from: device)
    let made = h.media.log.withLock { $0.made.count }

    await h.keys.rosterChanged(
      Self.seats(row.roster, devices: row.devices), rekeyed: row.rekeyed)
    clock.withLock { $0 = 30_000 }
    await h.keys.tick()

    #expect(h.provenSeats.values.sorted() == row.stillProven)
    let turned = row.stillProven.count < 2
    #expect((h.media.log.withLock { $0.made.count } > made) == turned)
  }
}
