import Foundation
import NyxDomain
import NyxFoundation
import NyxNavia
import NyxNetwork
import NyxPersistence
import NyxProtocol
import NyxTestSupport
import Testing
import os

@testable import NyxData
@testable import NyxPersistence

@Suite(.timeLimit(.minutes(1)))
struct IntroductionsTests {
  private static let root = "did:peer:2.EzAlice"
  private static let phoneDid = "did:peer:2.EzAlicePhone"
  private static let bobDid = "did:peer:2.EzBob"
  private static let bobsDevice = "did:peer:2.EzBobPhone"
  private static let carolDid = "did:peer:2.EzCarol"
  private static let chat = "group-1"

  private let clock = ManualClock(wallMillis: 1_800_000_000_000)

  /// The main device a linked one asks: every ask is noted with what runs on a late answer.
  private final class FakeMain: MainDeviceAsking {
    private struct State: Sendable {
      var asks: [String] = []
      var laters: [@Sendable (RootRequests.Reply) async -> Void] = []
      /// Answered in turn, the last one again and again.
      var replies: [RootRequests.Reply] = [.timedOut]
      /// Held back until the test completes it.
      var gate: AsyncOneShot<RootRequests.Reply>?
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    var asks: [String] { state.withLock { $0.asks } }

    func answers(_ replies: RootRequests.Reply...) { state.withLock { $0.replies = replies } }

    func holdBack() -> AsyncOneShot<RootRequests.Reply> {
      let gate = AsyncOneShot<RootRequests.Reply>()
      state.withLock { $0.gate = gate }
      return gate
    }

    func answerLate(_ reply: RootRequests.Reply) async {
      await state.withLock { $0.laters.last }?(reply)
    }

    func ask(_ op: String, args: JSONObject, timeout: Duration) async -> RootRequests.Reply {
      await askOnce(op, args: args, timeout: timeout, later: nil)
    }

    func askOnce(
      _ op: String, args: JSONObject, timeout: Duration,
      later: (@Sendable (RootRequests.Reply) async -> Void)?
    ) async -> RootRequests.Reply {
      let (gate, reply) = state.withLock { state in
        state.asks.append("\(op) \(args.serialized() ?? "")")
        if let later { state.laters.append(later) }
        let gate = state.gate
        state.gate = nil
        let reply = state.replies.count > 1 ? state.replies.removeFirst() : state.replies[0]
        return (gate, reply)
      }
      if let gate { return (try? await gate.value()) ?? .timedOut }
      return reply
    }
  }

  /// What the test changes under the introductions.
  private struct World: Sendable {
    var maximum = false
    var mailbox = false
    var heard: Set<String> = []
    var chat: String? = IntroductionsTests.chat
  }

  /// A linked device of `root`, and the gate of its first messages.
  private struct Rig {
    let device: RatchetPeer
    let main: FakeMain
    let introductions: Introductions
    let sealer: RatchetSealer
    let world: OSAllocatedUnfairLock<World>
    let ran: OSAllocatedUnfairLock<[String]>
    let reread: OSAllocatedUnfairLock<[String]>
    let sleeper: TestClock

    func isKnown(_ peer: String = IntroductionsTests.bobDid) async throws -> Bool {
      try await introductions.isKnown(ourDid: IntroductionsTests.phoneDid, peerDid: peer)
    }

    func waits(for peer: String) {
      introductions.introduce(ourDid: IntroductionsTests.phoneDid, peerDid: peer) { [ran] in
        ran.withLock { $0.append(peer) }
      }
    }

    func resume(_ peer: String) async throws {
      try await introductions.resume(ourDid: IntroductionsTests.phoneDid, peerDid: peer) {
        [ran] in ran.withLock { $0.append(peer) }
      }
    }

    var done: [String] { ran.withLock { $0 } }

    func seal(to bob: String) async throws -> RatchetOutbound {
      try await sealer.seal(
        RatchetOutbound(id: "m-1", type: RatchetPeer.chatType, body: "a"), from: device.did, to: bob
      )
    }
  }

  private func rig(linked: Bool = true) async throws -> Rig {
    let device = try RatchetPeer(did: Self.phoneDid, clock: clock, seed: 4)
    if linked {
      try await device.storage.deviceStore.putOwnDevice(
        OwnDeviceRecord(
          id: "main", name: "phone", platform: "android", main: true, linkOurDid: "l-ours",
          linkPeerDid: "l-peer"))
    }
    _ = try await device.storage.deviceStore.apply(
      DeviceListRecord(
        rootDid: Self.root, own: true, version: 5, tag: "tag5", blob: Data([9, 8, 7])),
      devices: [
        DeviceRecord(
          rootDid: Self.root, deviceDid: Self.phoneDid, ik: Data(count: 32), thisDevice: true)
      ], now: 1)
    _ = try await device.storage.deviceStore.apply(
      DeviceListRecord(
        rootDid: Self.bobDid, own: false, version: 1, tag: "bob1", blob: Data([1])),
      devices: [
        DeviceRecord(
          rootDid: Self.bobDid, deviceDid: Self.bobsDevice, ik: Data(count: 32),
          thisDevice: false)
      ], now: 1)
    let main = FakeMain()
    let world = OSAllocatedUnfairLock(initialState: World())
    let reread = OSAllocatedUnfairLock(initialState: [String]())
    let sleeper = TestClock()
    let introductions = Introductions(
      directory: device.storage.devices, requests: { main },
      atMaximum: { world.withLock { $0.maximum } },
      heard: { _, peer in world.withLock { $0.heard.contains(peer) } },
      chatOf: { _, _ in world.withLock { $0.chat } },
      changed: { id in reread.withLock { $0.append(id) } },
      offMain: { _ in world.withLock { $0.mailbox } }, sleeper: sleeper)
    let sealer = RatchetSealer(
      service: { device.service }, devices: { device.storage.devices },
      firstWriteHeld: { _ in false }, introductions: { introductions }, clock: clock)
    return Rig(
      device: device, main: main, introductions: introductions, sealer: sealer, world: world,
      ran: OSAllocatedUnfairLock(initialState: []), reread: reread, sleeper: sleeper)
  }

  @Test("a pair heard from, our own, one of no chat, the main device and Maximum need no asking")
  func nothingToAnnounce() async throws {
    let rig = try await rig()
    #expect(try await !rig.isKnown(), "a contact not heard from")

    rig.world.withLock { $0.heard = [Self.bobDid] }
    #expect(try await rig.isKnown())
    #expect(try await rig.isKnown(Self.bobsDevice), "a device of a contact heard from")
    #expect(try await rig.isKnown(Self.root), "our own root")
    rig.world.withLock { $0 = World(chat: nil) }
    #expect(try await rig.isKnown(), "no chat")
    rig.world.withLock { $0 = World(maximum: true) }
    #expect(try await rig.isKnown())
    #expect(await rig.introductions.ensure(Self.chat))

    let main = try await self.rig(linked: false)
    #expect(try await main.isKnown())
    #expect(await main.introductions.ensure(Self.chat))
    #expect(rig.main.asks.isEmpty && main.main.asks.isEmpty, "nothing is asked where none waits")
  }

  @Test("a chat that speaks from its mailbox asks nothing below Maximum, and what waits stays")
  func mailboxAsksNothing() async throws {
    let rig = try await rig()
    rig.world.withLock { $0.mailbox = true }

    #expect(await !rig.introductions.ensure(from: Self.phoneDid, Self.chat, wait: .seconds(1)))
    rig.waits(for: Self.bobDid)
    try await Task.sleep(for: .milliseconds(50))
    #expect(rig.main.asks.isEmpty)
    #expect(rig.done.isEmpty && rig.introductions.waitingCount == 0)

    rig.world.withLock { $0.maximum = true }
    #expect(await rig.introductions.ensure(from: Self.phoneDid, Self.chat, wait: .seconds(1)))
  }

  struct Members: Sendable, CustomTestStringConvertible {
    let testDescription: String
    var heard: Set<String> = []
    var mailbox = false
    var reply: RootRequests.Reply = .timedOut
    let asks: Int
    let reached: Bool
  }

  @Test(
    "a group is told of this device only where a member cannot know it, and one reached is enough",
    arguments: [
      Members(
        testDescription: "every member knows it", heard: [bobDid, carolDid], asks: 0,
        reached: true),
      Members(testDescription: "announced to all", reply: owed(), asks: 1, reached: true),
      Members(testDescription: "one still owed", reply: owed(carolDid), asks: 1, reached: true),
      Members(
        testDescription: "all still owed", reply: owed(bobDid, carolDid), asks: 1,
        reached: false),
      Members(
        testDescription: "no answer, one heard from", heard: [bobDid], asks: 1,
        reached: true),
      Members(testDescription: "no answer", asks: 1, reached: false),
      Members(testDescription: "on a mailbox", mailbox: true, asks: 0, reached: false),
    ])
  func membersOfAGroup(row: Members) async throws {
    let rig = try await rig()
    rig.world.withLock {
      $0.heard = row.heard
      $0.mailbox = row.mailbox
    }
    rig.main.answers(row.reply)

    let reached = await rig.introductions.tellMembers(
      [Self.bobDid, Self.carolDid], of: Self.chat, ourRoot: Self.root, wait: .seconds(1))

    #expect(reached == row.reached)
    #expect(rig.main.asks.count == row.asks)
  }

  struct Row: Sendable, CustomTestStringConvertible {
    let testDescription: String
    let reply: RootRequests.Reply
    let bob: Bool
    let carol: Bool
  }

  private static func owed(_ dids: String...) -> RootRequests.Reply {
    .done(JSONObject(["owed": .array(JSONArray(dids.map { .string($0) }))]))
  }

  static let rows: [Row] = [
    Row(testDescription: "done", reply: .done(JSONObject()), bob: true, carol: true),
    Row(testDescription: "one owed", reply: owed(bobDid), bob: false, carol: true),
    // The phone of that contact has the list, and its computer learns it from the phone
    Row(testDescription: "a device owed", reply: owed(bobsDevice), bob: true, carol: true),
    Row(
      testDescription: "a main device without the ask", reply: .failed("unsupported"), bob: true,
      carol: true),
    Row(testDescription: "main only", reply: .failed("main-only"), bob: false, carol: false),
    Row(testDescription: "stale", reply: .failed("stale"), bob: false, carol: false),
    Row(testDescription: "failed", reply: .failed("failed"), bob: false, carol: false),
    Row(testDescription: "no answer", reply: .timedOut, bob: false, carol: false),
    Row(testDescription: "no main device", reply: .noMainDevice, bob: false, carol: false),
  ]

  @Test(
    "an answer makes known every contact whose own DID it does not name as owed", arguments: rows)
  func answers(row: Row) async throws {
    let rig = try await rig()
    rig.main.answers(row.reply)

    #expect(await rig.introductions.ensure(Self.chat) == (row.bob && row.carol))

    #expect(rig.main.asks == ["announce {\"conv\":\"group-1\"}"])
    #expect(try await rig.isKnown() == row.bob)
    #expect(try await rig.isKnown(Self.carolDid) == row.carol)
    await rig.introductions.onLocked()
    #expect(try await !rig.isKnown(Self.carolDid), "the lock keeps nothing")
  }

  @Test("pairs of one chat share one ask, and each runs once the answer is there, however late")
  func oneAskLateAnswer() async throws {
    let rig = try await rig()
    let held = rig.main.holdBack()

    rig.waits(for: Self.bobDid)
    rig.waits(for: Self.carolDid)
    rig.waits(for: Self.bobDid)
    #expect(await waitUntil { rig.introductions.waitingCount == 2 && rig.main.asks.count == 1 })
    // The phone is closed: the wait runs out, and it answers hours later
    held.complete(.timedOut)
    #expect(await rig.sleeper.waitForSleepers(1))
    #expect(rig.done.isEmpty)
    await rig.main.answerLate(.done(JSONObject()))

    #expect(await waitUntil { rig.done.count == 2 })
    #expect(Set(rig.done) == [Self.bobDid, Self.carolDid])
    #expect(rig.reread.withLock { $0 } == [Self.chat], "what waits in the chat is read again")
    #expect(rig.main.asks.count == 1)
  }

  @Test("a contact still owed holds up no other, and is asked for again after a growing pause")
  func owedAskedAgain() async throws {
    let rig = try await rig()
    let held = rig.main.holdBack()
    rig.waits(for: Self.bobDid)
    rig.waits(for: Self.carolDid)
    #expect(await waitUntil { rig.introductions.waitingCount == 2 })
    rig.main.answers(Self.owed(Self.bobDid))
    held.complete(Self.owed(Self.bobDid))

    #expect(await waitUntil { rig.done == [Self.carolDid] })
    for (asks, pause) in [(2, 30), (3, 60), (4, 120)] {
      #expect(await rig.sleeper.waitForSleepers(1))
      rig.sleeper.advance(by: .seconds(pause) - .milliseconds(1))
      #expect(rig.sleeper.sleeperCount == 1, "no ask before \(pause) s")
      rig.sleeper.advance(by: .milliseconds(1))
      #expect(await waitUntil { rig.main.asks.count == asks })
    }
    rig.main.answers(.done(JSONObject()))
    #expect(await rig.sleeper.waitForSleepers(1))
    rig.sleeper.advance(by: Introductions.lastPause)

    #expect(await waitUntil { rig.done == [Self.carolDid, Self.bobDid] })
  }

  @Test("an ask that lay long is made again at once, and a young stale one after the pause")
  func staleAskedAgain() async throws {
    let rig = try await rig()
    rig.main.answers(.lapsed, .lapsed, .failed("stale"), .done(JSONObject()))

    rig.waits(for: Self.bobDid)

    #expect(await rig.sleeper.waitForSleepers(1))
    #expect(rig.main.asks.count == 3, "two at once, then the clocks differ")
    rig.sleeper.advance(by: Introductions.firstPause)
    #expect(await waitUntil { rig.done == [Self.bobDid] })
    #expect(rig.main.asks.count == 4)
  }

  @Test("a connect resumes a pair where something can be asked, and runs one that needs nothing")
  func resumed() async throws {
    let rig = try await rig()
    rig.world.withLock { $0.chat = nil }
    try await rig.resume(Self.bobDid)
    #expect(rig.done.isEmpty, "a pair of no chat, as of a member who left")
    try await rig.resume(Self.root)
    #expect(rig.done == [Self.root], "our own account's")
    rig.world.withLock { $0 = World(maximum: true) }
    try await rig.resume(Self.bobDid)
    #expect(rig.done == [Self.root, Self.bobDid], "at Maximum, once that level is known here")

    let main = try await self.rig(linked: false)
    try await main.resume(Self.bobDid)
    #expect(main.done.isEmpty, "the main device resumes none")
    #expect(rig.main.asks.isEmpty && main.main.asks.isEmpty)
  }

  @Test("a lock keeps nothing, an answer after it records nothing, and the next connect asks anew")
  func lockForgets() async throws {
    let rig = try await rig()
    let held = rig.main.holdBack()
    rig.waits(for: Self.bobDid)
    #expect(await waitUntil { rig.main.asks.count == 1 })

    await rig.introductions.onLocked()
    held.complete(.done(JSONObject()))
    await rig.main.answerLate(.done(JSONObject()))

    #expect(try await !rig.isKnown())
    #expect(rig.done.isEmpty && rig.reread.withLock { $0.isEmpty })
    #expect(rig.introductions.waitingCount == 0)
    rig.main.answers(.done(JSONObject()))
    try await rig.resume(Self.bobDid)
    #expect(await waitUntil { rig.done == [Self.bobDid] })
    #expect(rig.main.asks.count == 2)
  }

  @Test("a done that comes with no ask waiting counts, but for the contacts it names")
  func announcedAfterALock() async throws {
    let rig = try await rig()

    await rig.introductions.announced(
      Self.chat, result: JSONObject(["owed": .array(JSONArray([.string(Self.bobDid)]))]))
    #expect(try await !rig.isKnown())

    await rig.introductions.announced(Self.chat, result: JSONObject())
    #expect(try await rig.isKnown())
    #expect(rig.main.asks.isEmpty)
  }

  @Test(
    "no init leaves for a contact before the main device announced the chat, and one does after")
  func initWaitsForTheAnnouncement() async throws {
    let rig = try await rig()
    let held = rig.main.holdBack()

    for _ in 0..<2 {
      await #expect(throws: RatchetNoSessionError.self) { _ = try await rig.seal(to: Self.bobDid) }
    }
    #expect(await waitUntil { !rig.main.asks.isEmpty })
    #expect(rig.device.initSender.all.isEmpty)

    held.complete(.done(JSONObject()))

    #expect(await waitUntil { !rig.device.initSender.all.isEmpty })
    // The second seal may reach the chat after its answer and ask the contact itself: one `init` all
    // the same, which is `buildInit`'s rate limit and not seen by a recording sender
    #expect(Set(rig.device.initSender.all.map(\.peerDid)) == [Self.bobDid])
    #expect(rig.main.asks.count == 1, "one ask for the chat, whoever waits")
  }

  @Test("a spare starts the session with the list in band, and the main device is asked nothing")
  func spareAsksNothing() async throws {
    let rig = try await rig()
    let bob = try RatchetPeer(did: Self.bobDid, clock: clock, seed: 2)
    let bundle = try await bob.service.mintBundle(ourDid: bob.did)
    try await rig.device.storage.ratchet.putPeer(
      RatchetPeerRecord(
        ourDid: Self.phoneDid, peerDid: bob.did, peerIk: bundle.ik, lastInitTime: 0, initSentAt: 0))
    try await rig.device.storage.deviceStore.putSpareIn(
      SpareInRecord(
        peerDid: bob.did, ourDid: Self.phoneDid, otk: Base64Url.encode(bundle.otk),
        kem: Base64Url.encode(bundle.kem), caps: Int64(bundle.caps), receivedAt: 1))

    let outer = try await rig.seal(to: bob.did)

    #expect(RatchetWire.devices(ofOuterBody: outer.body) == Data([9, 8, 7]))
    #expect(rig.main.asks.isEmpty)
    #expect(rig.device.initSender.all.isEmpty)
  }

  @Test("a new member is asked by the main device, and not by a linked one it cannot know")
  func newMember() async throws {
    let linked = try await rig()
    try await linked.sealer.peersAdded(ourGroupDid: Self.root, memberDids: [Self.bobDid])
    #expect(linked.device.initSender.all.isEmpty)

    let main = try await rig(linked: false)
    try await main.sealer.peersAdded(ourGroupDid: Self.root, memberDids: [Self.bobDid])
    #expect(main.device.initSender.all.map(\.peerDid) == [Self.bobDid])
  }

  @Test("a pair is heard once a frame or an init of theirs opened, not by a session made to send")
  func heardFrom() async throws {
    let rig = try await rig()
    let store = rig.device.storage.ratchet
    func heard() async throws -> Bool {
      try await store.heardFrom(ourDid: Self.phoneDid, peerDid: Self.bobDid)
    }
    var peer = RatchetPeerRecord(
      ourDid: Self.phoneDid, peerDid: Self.bobDid, peerIk: nil, lastInitTime: 0, initSentAt: 5)
    try await store.putPeer(peer)
    var session = RatchetSessionRecord(
      sessionId: "s1", ourDid: Self.phoneDid, peerDid: Self.bobDid, session: Data([1]),
      createdAt: 1, lastRxAt: 0)
    try await store.putSession(session)
    #expect(try await !heard())
    session.lastRxAt = 7
    try await store.putSession(session)
    #expect(try await heard(), "a frame opened")
    session.lastRxAt = 0
    try await store.putSession(session)

    // Their init replaces the session with one that has opened nothing yet
    peer.lastInitTime = 9
    try await store.putPeer(peer)
    #expect(try await heard())
    #expect(try await !store.heardFrom(ourDid: Self.phoneDid, peerDid: Self.carolDid))
  }
}
