import Foundation
import NyxDomain
import NyxFoundation
import NyxLogicTestSupport
import NyxNavia
import NyxPersistence
import NyxProtocol
import Testing
import os

@testable import NyxData

/// `RatchetSessionsImpl` over the real service: what a session's arrival serves, in what order,
/// and what a connect's sweep picks up (navia's `docs/protocol.md`). nyx-android's
/// `RatchetSessionsImpl`.
@Suite(.timeLimit(.minutes(1)))
struct RatchetSessionsImplTests {
  static let now: Int64 = 1_800_000_000_000
  let clock = ManualClock(wallMillis: now)

  /// A hello sender that records what it was asked and answers `taken`.
  final class StubHelloSender: RatchetHelloSending {
    private let state = OSAllocatedUnfairLock(initialState: (asks: [String](), taken: true))

    var asks: [String] { state.withLock { $0.asks } }
    func take(_ taken: Bool) { state.withLock { $0.taken = taken } }

    func sendHello(ourDid: String, peerDid: String) async throws -> Bool {
      state.withLock {
        $0.asks.append("\(ourDid)>\(peerDid)")
        return $0.taken
      }
    }
  }

  private func peers() throws -> (alice: RatchetPeer, bob: RatchetPeer) {
    (
      try RatchetPeer(did: "did:peer:2.EzAlice", clock: clock, seed: 1),
      try RatchetPeer(did: "did:peer:2.EzBob", clock: clock, seed: 2)
    )
  }

  /// Bob accepts the init Alice asked for with `reason`: his session exists, a hello owed, and a
  /// resend as well when Alice's init said she lost messages.
  private func accepted(_ reason: InitReason) async throws -> (alice: RatchetPeer, bob: RatchetPeer)
  {
    let (alice, bob) = try peers()
    bob.directory.know(bob.did, alice.did)
    let envelope = try #require(
      try await alice.service.buildInit(ourDid: alice.did, peerDid: bob.did, reason: reason))
    let body = try #require(try JSONObject(parsing: envelope).optJSONObject("body"))
    _ = try await bob.service.acceptInit(
      ourDid: bob.did, peerDid: alice.did, createdTimeSeconds: Self.now / 1_000, body: body)
    return (alice, bob)
  }

  private func sessions(
    _ peer: RatchetPeer, messages: FakeMessageRepository, hello: StubHelloSender,
    control: FakeControlOutboxRepository = FakeControlOutboxRepository(),
    sleeper: TestClock = TestClock(), isMain: Bool = true,
    isolated: any IsolatedMailboxes = NoIsolatedMailboxes(), rootNaming: [String: String] = [:],
    firstWriteHeld: Set<String> = [], introductions: Introductions? = nil,
    asked: OSAllocatedUnfairLock<[String]> = OSAllocatedUnfairLock(initialState: [])
  ) -> RatchetSessionsImpl {
    var linkedTo: (@Sendable () -> Introductions)?
    if let introductions { linkedTo = { introductions } }
    return RatchetSessionsImpl(
      service: { peer.service }, messages: { messages }, directory: peer.directory,
      initSender: { hello }, control: { control }, isMain: { isMain }, isolated: isolated,
      clock: clock, sleeper: sleeper, ownRootNaming: { rootNaming[$0] },
      firstWriteHeld: { firstWriteHeld.contains($0) },
      firstWriteAsked: { did in asked.withLock { $0.append(did) } },
      introductions: linkedTo)
  }

  private static let root = "did:peer:2.EzAliceRoot"
  private static let phoneDid = "did:peer:2.EzAlicePhone"

  /// A linked device of `root`, whose contacts are all heard from.
  private func linked() async throws -> (device: RatchetPeer, introductions: Introductions) {
    let device = try RatchetPeer(did: Self.phoneDid, clock: clock, seed: 4)
    try await device.storage.deviceStore.putOwnDevice(
      OwnDeviceRecord(
        id: "main", name: "phone", platform: "android", main: true, linkOurDid: "l-ours",
        linkPeerDid: "l-peer"))
    _ = try await device.storage.deviceStore.apply(
      DeviceListRecord(rootDid: Self.root, own: true, version: 1, tag: "t", blob: Data([1])),
      devices: [
        DeviceRecord(
          rootDid: Self.root, deviceDid: Self.phoneDid, ik: Data(count: 32), thisDevice: true)
      ], now: 1)
    let introductions = Introductions(
      directory: device.storage.devices,
      requests: { fatalError("nothing is asked of the main device") }, atMaximum: { false },
      heard: { _, _ in true }, chatOf: { _, _ in "chat-1" }, changed: { _ in })
    return (device, introductions)
  }

  @Test("a connect of a linked device asks for a waiting pair with no session, as it speaks")
  func waitingPairAskedAtConnect() async throws {
    let (device, introductions) = try await linked()
    let bob = "did:peer:2.EzBob"
    let messages = FakeMessageRepository()
    // The outbox names our root, and the sessions live under the device DID
    messages.stub { $0.pairsAwaitingSession = { [RatchetPair(ourDid: Self.root, peerDid: bob)] } }
    let connect = sessions(
      device, messages: messages, hello: StubHelloSender(), isMain: false,
      introductions: introductions)

    try await runFlush(connect) { !device.initSender.all.isEmpty }

    #expect(device.initSender.all.map(\.ourDid) == [Self.phoneDid])
    #expect(device.initSender.all.map(\.peerDid) == [bob])
  }

  @Test(
    "a contact that never answers gets one init in the first day, and one in seven days after",
    arguments: [Int64(0), 30])
  func silentContactAskedSeldom(daysPaired: Int64) async throws {
    let (device, introductions) = try await linked()
    let pair = RatchetPair(ourDid: Self.phoneDid, peerDid: "did:peer:2.EzBob")
    let connects = sessions(
      device, messages: FakeMessageRepository(), hello: StubHelloSender(), isMain: false,
      introductions: introductions)
    let hour: Int64 = 60 * 60 * 1_000
    let since = clock.currentTimeMillis - daysPaired * 24 * hour
    var inits: [Int64] = []

    // A connect an hour, for eight days
    for connect in 0..<(8 * 24) {
      let before = device.initSender.all.count
      await connects.askAgain(device.service, introductions, pair, since: since)
      if device.initSender.all.count > before {
        inits.append(Int64(connect))
        // What the sender does with the ask: the init is built, which is what the pace counts from
        _ = try await device.service.buildInit(
          ourDid: pair.ourDid, peerDid: pair.peerDid, reason: .new)
      }
      clock.advance(by: .seconds(60 * 60))
    }

    #expect(inits.filter { $0 < 24 } == [0])
    #expect(inits.count == 2)
  }

  /// Every one of `dids` is a mailbox of its own.
  private struct Mailboxes: IsolatedMailboxes {
    let dids: Set<String>

    func isIsolated(_ ourDid: String) async -> Bool { dids.contains(ourDid) }
    func isolatedDid(ofConversation conversationId: String) async throws -> String? { nil }
  }

  @Test("a connect serves no session of a mailbox of its own: its link coming up does")
  func mailboxSessionWaitsForItsLink() async throws {
    let (alice, bob) = try await accepted(.failed)
    let messages = FakeMessageRepository()
    let hello = StubHelloSender()
    let held = sessions(
      bob, messages: messages, hello: hello, isolated: Mailboxes(dids: [bob.did]))

    let connect = Task { await held.flushUntilCancelled {} }
    try await Task.sleep(for: .milliseconds(200))
    connect.cancel()
    #expect(hello.asks.isEmpty)
    #expect(resends(messages) == 0)

    #expect(await held.serveMailbox("did:peer:2.EzOther").isEmpty)
    #expect(hello.asks.isEmpty)

    #expect(await held.serveMailbox(bob.did) == [RatchetPair(ourDid: bob.did, peerDid: alice.did)])
    #expect(hello.asks == ["\(bob.did)>\(alice.did)"])
    #expect(resends(messages) == 1)
    #expect(try await bob.service.owedOf(ourDid: bob.did, peerDid: alice.did) == nil)
  }

  @Test(
    "a session that arrives for a mailbox is served on it, with no connection of the main socket")
  func mailboxSessionThatArrivesIsServed() async throws {
    let (alice, bob) = try peers()
    bob.directory.know(bob.did, alice.did)
    let messages = FakeMessageRepository()
    let handed = OSAllocatedUnfairLock(initialState: [RatchetPair]())
    let reaches = OSAllocatedUnfairLock(initialState: [MailboxReach?]())
    let held = sessions(
      bob, messages: messages, hello: StubHelloSender(), isolated: Mailboxes(dids: [bob.did]))
    let reading = Task(
      operation: held.mailboxSessions { pair in
        handed.withLock { $0.append(pair) }
        reaches.withLock { $0.append(MailboxReach.current) }
      })
    defer { reading.cancel() }

    let envelope = try #require(
      try await alice.service.buildInit(ourDid: alice.did, peerDid: bob.did, reason: .new))
    let body = try #require(try JSONObject(parsing: envelope).optJSONObject("body"))
    _ = try await bob.service.acceptInit(
      ourDid: bob.did, peerDid: alice.did, createdTimeSeconds: Self.now / 1_000, body: body)
    let deadline = ContinuousClock.now + .seconds(10)
    while handed.withLock({ $0.isEmpty }), ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(10))
    }

    #expect(handed.withLock { $0 } == [RatchetPair(ourDid: bob.did, peerDid: alice.did)])
    #expect(reaches.withLock { $0.map { $0?.mailbox } } == [bob.did])
  }

  @Test(
    "a session from a spare handed over on the link pair writes its mailbox nothing until its link")
  func spareSessionWaitsForTheLink() async throws {
    let (alice, bob) = try peers()
    bob.directory.know(bob.did, alice.did)
    let messages = FakeMessageRepository()
    messages.stub {
      $0.pairsAwaitingSession = { [RatchetPair(ourDid: bob.did, peerDid: alice.did)] }
    }
    let held = sessions(
      bob, messages: messages, hello: StubHelloSender(), isolated: Mailboxes(dids: [bob.did]))
    let handed = OSAllocatedUnfairLock(initialState: 0)
    let reading = Task(operation: held.mailboxSessions { _ in handed.withLock { $0 += 1 } })
    defer { reading.cancel() }
    let flushed = {
      messages.calls.contains { if case .flushAwaitingSession = $0 { true } else { false } }
    }

    try await bob.service.startFromSpare(
      ourDid: bob.did, peerDid: alice.did,
      bundle: try await alice.service.mintBundle(ourDid: alice.did))
    try await Task.sleep(for: .milliseconds(200))
    #expect(!flushed())
    #expect(handed.withLock { $0 } == 0)

    _ = await held.serveMailbox(bob.did)
    #expect(flushed())
  }

  @Test("a restore is announced from a mailbox of its own only once that mailbox's link is up")
  func mailboxRestoreWaitsForItsLink() async throws {
    let (alice, bob) = try peers()
    alice.directory.setPeers([RatchetPair(ourDid: alice.did, peerDid: bob.did)])
    let held = sessions(
      alice, messages: FakeMessageRepository(), hello: StubHelloSender(),
      isolated: Mailboxes(dids: [alice.did]))

    await held.announceRestored()
    #expect(alice.initSender.all.isEmpty)

    _ = await held.serveMailbox(alice.did)
    #expect(alice.initSender.all.map(\.peerDid) == [bob.did])
    #expect(alice.initSender.all.first?.reason == .restored)
  }

  @Test(
    "a linked device asks its root for a session when the DID its list names is reached",
    arguments: [false, true])
  func aNamedDidAsksItsRoot(opening: Bool) async throws {
    let (alice, bob) = try peers()
    let held = sessions(
      alice, messages: FakeMessageRepository(), hello: StubHelloSender(), isMain: false,
      isolated: Mailboxes(dids: [alice.did, "did:peer:2.EzUnnamed"]),
      rootNaming: [alice.did: bob.did])

    await SweptLinkUp.$active.withValue(true) {
      _ = await held.serveMailbox("did:peer:2.EzUnnamed")
    }
    #expect(alice.initSender.all.isEmpty)

    // A wake, a send of the person and a redial bring a link up at a time the app did not draw
    _ = await held.serveMailbox(alice.did)
    #expect(alice.initSender.all.isEmpty)

    // The sweep's link-up, or the one opening the chat made
    let value = opening ? OpenedLinkUp.$active : SweptLinkUp.$active
    await value.withValue(true) { _ = await held.serveMailbox(alice.did) }
    #expect(alice.initSender.all.map(\.peerDid) == [bob.did])
    #expect(alice.initSender.all.first?.reason == .new)
  }

  @Test("a DID that may not be written from yet asks for no session, and then asks once")
  func aHeldDidWaits() async throws {
    let (alice, bob) = try peers()
    let asked = OSAllocatedUnfairLock(initialState: [String]())
    func serve(held: Set<String>) async {
      let sessions = sessions(
        alice, messages: FakeMessageRepository(), hello: StubHelloSender(), isMain: false,
        isolated: Mailboxes(dids: [alice.did]), rootNaming: [alice.did: bob.did],
        firstWriteHeld: held, asked: asked)
      await SweptLinkUp.$active.withValue(true) { _ = await sessions.serveMailbox(alice.did) }
    }

    await serve(held: [alice.did])
    #expect(alice.initSender.all.isEmpty)
    #expect(asked.withLock { $0 }.isEmpty)

    await serve(held: [])
    #expect(alice.initSender.all.map(\.peerDid) == [bob.did])
    #expect(asked.withLock { $0 } == [alice.did])
  }

  @Test("a DID that has a session with its root asks for none")
  func aSessionIsAskedForOnce() async throws {
    let (alice, bob) = try await accepted(.new)
    let held = sessions(
      bob, messages: FakeMessageRepository(), hello: StubHelloSender(), isMain: false,
      isolated: Mailboxes(dids: [bob.did]), rootNaming: [bob.did: alice.did])

    await SweptLinkUp.$active.withValue(true) { _ = await held.serveMailbox(bob.did) }

    #expect(bob.initSender.all.isEmpty)
  }

  /// Whether `bob` owes nothing to `peerDid` within five seconds.
  private func owesNothing(_ bob: RatchetPeer, to peerDid: String) async -> Bool {
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: .seconds(5))
    while clock.now < deadline {
      if (try? await bob.service.owedOf(ourDid: bob.did, peerDid: peerDid)) == nil { return true }
      try? await Task.sleep(for: .milliseconds(1))
    }
    return false
  }

  private func resends(_ messages: FakeMessageRepository) -> Int {
    messages.calls.filter { if case .resendUndelivered = $0 { true } else { false } }.count
  }

  /// `peer` as it is after a restore, with `n` telling the init apart from the ones before it, and
  /// `bob` as the one that takes it.
  private func restoredInit(
    from alice: RatchetPeer, to bob: RatchetPeer, createdAfter n: Int64
  ) async throws -> (JSONObject, Int64) {
    let envelope = try #require(
      try await alice.service.buildInit(
        ourDid: alice.did, peerDid: bob.did, reason: .restored, haveUntil: 0))
    return (
      try #require(try JSONObject(parsing: envelope).optJSONObject("body")), Self.now / 1_000 + n
    )
  }

  /// Runs `flushUntilCancelled` until `done` says so, then cancels it.
  private func runFlush(
    _ sessions: RatchetSessionsImpl, until done: @escaping @Sendable () -> Bool
  ) async throws {
    let task = Task { await sessions.flushUntilCancelled {} }
    let deadline = ContinuousClock.now + .seconds(20)
    while !done(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
    task.cancel()
    #expect(done())
  }

  @Test(
    "a sweep at connect serves the hello, then the outbox, then the resend, and clears the debts")
  func sweepServesWhatTheSessionOwes() async throws {
    let (alice, bob) = try await accepted(.failed)
    let messages = FakeMessageRepository()
    let hello = StubHelloSender()

    try await runFlush(sessions(bob, messages: messages, hello: hello)) {
      messages.calls.contains {
        if case .resendUndelivered = $0 { true } else { false }
      }
    }

    #expect(hello.asks == ["\(bob.did)>\(alice.did)"])
    let served = messages.calls.compactMap { call -> String? in
      switch call {
      case .flushAwaitingSession(let own, let peer): "flush \(own)>\(peer)"
      case .resendUndelivered(let own, let peer, _): "resend \(own)>\(peer)"
      default: nil
      }
    }
    #expect(served == ["flush \(bob.did)>\(alice.did)", "resend \(bob.did)>\(alice.did)"])
    try await Task.sleep(for: .milliseconds(100))
    #expect(try await bob.service.owedOf(ourDid: bob.did, peerDid: alice.did) == nil)
  }

  @Test("a connect in a call sends nothing to a pair made in its room, and all of it after")
  func heldPairWaits() async throws {
    let (alice, bob) = try peers()
    let pair = RatchetPair(ourDid: bob.did, peerDid: alice.did)
    let bundle = try await bob.service.mintBundle(ourDid: bob.did)
    _ = try await bob.service.startOutbound(
      ourDid: bob.did, peerDid: alice.did,
      bundle: try await alice.service.mintBundle(ourDid: alice.did))
    _ = try await alice.service.startOutbound(ourDid: alice.did, peerDid: bob.did, bundle: bundle)
    let ct = try await alice.seal("m-1", to: bob)
    _ = await bob.service.openLive(
      ourDid: bob.did, peerDid: alice.did, ciphertext: ct, accept: { _ in true }, held: { _ in })
    bob.directory.setPeers([pair])
    let messages = FakeMessageRepository()
    messages.stub { $0.pairsAwaitingSession = { [pair] } }
    let parked = OSAllocatedUnfairLock(initialState: 0)
    let sessions = RatchetSessionsImpl(
      service: { bob.service }, messages: { messages }, directory: bob.directory,
      initSender: { StubHelloSender() }, control: { FakeControlOutboxRepository() },
      parkSpare: { _, _ in parked.withLock { $0 += 1 } }, clock: clock, ownRootNaming: { _ in nil },
      firstWriteHeld: { _ in false },
      firstWriteAsked: { _ in }, introductions: nil)
    let swept = OSAllocatedUnfairLock(initialState: 0)
    let flush = Task { await sessions.flushUntilCancelled { swept.withLock { $0 += 1 } } }
    defer { flush.cancel() }
    let flushed = { @Sendable in
      messages.calls.contains { if case .flushAwaitingSession = $0 { true } else { false } }
    }
    let deadline = ContinuousClock.now + .seconds(20)
    while swept.withLock({ $0 }) == 0, ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(5))
    }

    #expect(!flushed())
    #expect(parked.withLock { $0 } == 0)

    await bob.service.releaseHeld()
    while parked.withLock({ $0 }) == 0, ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(5))
    }
    #expect(flushed())
    #expect(parked.withLock { $0 } == 1)
  }

  @Test("a hello the mediator did not take stays owed, and the outbox is still served")
  func helloNotTakenStaysOwed() async throws {
    let (alice, bob) = try await accepted(.new)
    let messages = FakeMessageRepository()
    let hello = StubHelloSender()
    hello.take(false)

    try await runFlush(sessions(bob, messages: messages, hello: hello)) {
      messages.calls.contains {
        if case .flushAwaitingSession = $0 { true } else { false }
      }
    }

    #expect(hello.asks == ["\(bob.did)>\(alice.did)"])
    #expect(try await bob.service.owedOf(ourDid: bob.did, peerDid: alice.did)?.hello == true)
  }

  @Test("a pair the outbox waits on is served once its session exists, and not before")
  func sweepServesAPairTheOutboxWaitsOn() async throws {
    let (alice, bob) = try peers()
    let bundle = try await bob.service.mintBundle(ourDid: bob.did)
    let messages = FakeMessageRepository()
    messages.stub {
      $0.pairsAwaitingSession = { [RatchetPair(ourDid: alice.did, peerDid: bob.did)] }
    }
    let hello = StubHelloSender()
    let flushes = {
      messages.calls.filter { if case .flushAwaitingSession = $0 { true } else { false } }.count
    }

    // No session yet: the sweep leaves the pair to the session's arrival
    let waiting = Task {
      await sessions(alice, messages: messages, hello: hello).flushUntilCancelled {}
    }
    try await Task.sleep(for: .milliseconds(300))
    #expect(flushes() == 0)

    // The session's arrival is nudged to the running reader
    _ = try await alice.service.startOutbound(ourDid: alice.did, peerDid: bob.did, bundle: bundle)
    let deadline = ContinuousClock.now + .seconds(20)
    while flushes() == 0, ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(20))
    }
    waiting.cancel()

    #expect(flushes() >= 1)
  }

  // MARK: The resend interval

  @Test("an init within ten minutes of the last is refused and costs no second resend")
  func initWithinTheIntervalIsRefused() async throws {
    let bob = try RatchetPeer(did: "did:peer:2.EzBob", clock: clock, seed: 2)
    let alice = "did:peer:2.EzAlice"
    bob.directory.know(bob.did, alice)
    let messages = FakeMessageRepository()
    let hello = StubHelloSender()
    let control = FakeControlOutboxRepository()
    let sleeper = TestClock()
    let flushing = Task {
      await sessions(bob, messages: messages, hello: hello, control: control, sleeper: sleeper)
        .flushUntilCancelled {}
    }
    defer { flushing.cancel() }
    // Each init is from the same restored phone, asking again: the key is the one we hold. A new
    // `RatchetPeer` makes new identity keys whatever its seed, so the phone is made once.
    let restored = try RatchetPeer(did: alice, clock: clock, seed: 10)
    func ask(_ n: Int64) async throws {
      let (body, created) = try await restoredInit(from: restored, to: bob, createdAfter: n)
      _ = try await bob.service.acceptInit(
        ourDid: bob.did, peerDid: alice, createdTimeSeconds: created, body: body)
    }

    // The first init asks for everything and gets it at once
    try await ask(1)
    #expect(await waitUntil { resends(messages) == 1 })
    #expect(
      await waitUntil {
        control.calls == [
          .owePeerTimer(ourDid: bob.did, peerDid: alice),
          .owePeerProfileIn(ourDid: bob.did, peerDid: alice),
        ]
      })
    #expect(await owesNothing(bob, to: alice))

    // More follow, a second apart: each is refused, with no hello and no resend
    for n in 2...6 {
      clock.advance(by: .seconds(1))
      let (body, created) = try await restoredInit(from: restored, to: bob, createdAfter: Int64(n))
      let outcome = try await bob.service.acceptInit(
        ourDid: bob.did, peerDid: alice, createdTimeSeconds: created, body: body)
      #expect(outcome == .refusedRateLimited)
    }
    #expect(hello.asks.count == 1)
    #expect(resends(messages) == 1)
    #expect(await owesNothing(bob, to: alice))

    // Ten minutes on, the next one is taken and answered
    clock.advance(by: .seconds(10 * 60))
    try await ask(7)
    #expect(await waitUntil { resends(messages) == 2 })
    #expect(await waitUntil { control.calls.count == 4 })
    #expect(await owesNothing(bob, to: alice))
  }

  @Test("the interval of one pair does not hold back another")
  func intervalIsPerPair() async throws {
    let bob = try RatchetPeer(did: "did:peer:2.EzBob", clock: clock, seed: 2)
    let messages = FakeMessageRepository()
    let sleeper = TestClock()
    let flushing = Task {
      await sessions(bob, messages: messages, hello: StubHelloSender(), sleeper: sleeper)
        .flushUntilCancelled {}
    }
    defer { flushing.cancel() }
    var seen: [String] = []
    for (n, peer) in ["did:peer:2.EzAlice", "did:peer:2.EzCarol"].enumerated() {
      bob.directory.know(bob.did, peer)
      let restored = try RatchetPeer(did: peer, clock: clock, seed: 20)
      let (body, created) = try await restoredInit(from: restored, to: bob, createdAfter: 1)
      _ = try await bob.service.acceptInit(
        ourDid: bob.did, peerDid: peer, createdTimeSeconds: created, body: body)
      #expect(await waitUntil { resends(messages) == n + 1 })
      seen.append(peer)
    }

    #expect(sleeper.sleeperCount == 0)
    let resentTo = messages.calls.compactMap { call -> String? in
      if case .resendUndelivered(_, let peer, _) = call { peer } else { nil }
    }
    #expect(resentTo == seen)
  }

  @Test("a resend that fails stays owed and owes no timer, and the next try waits out the interval")
  func failedResendWaitsTheIntervalBeforeItsNextTry() async throws {
    let (alice, bob) = try await accepted(.failed)
    struct Down: Error {}
    let messages = FakeMessageRepository()
    messages.stub { $0.resendUndelivered = { _, _, _ in throw Down() } }
    let control = FakeControlOutboxRepository()
    let sleeper = TestClock()
    let sessions = sessions(
      bob, messages: messages, hello: StubHelloSender(), control: control, sleeper: sleeper)
    let flushing = Task { await sessions.flushUntilCancelled {} }

    #expect(await waitUntil { resends(messages) == 1 })
    flushing.cancel()
    await flushing.value
    #expect(control.calls.isEmpty)
    #expect(try await bob.service.owedOf(ourDid: bob.did, peerDid: alice.did)?.resend == true)

    // The next connection's sweep comes at once: the failed try counts as one, so it waits
    let next = Task { await sessions.flushUntilCancelled {} }
    defer { next.cancel() }
    #expect(await sleeper.waitForSleepers(1))
    #expect(resends(messages) == 1)

    // Ten minutes on, the owed resend is tried again
    clock.advance(by: .seconds(10 * 60))
    sleeper.advance(by: .seconds(10 * 60))
    #expect(await waitUntil { resends(messages) == 2 })
  }

  @Test("the wait ends with the connection: what it leaves owed is served by the next sweep")
  func waitEndsWithTheConnection() async throws {
    let bob = try RatchetPeer(did: "did:peer:2.EzBob", clock: clock, seed: 2)
    let alice = "did:peer:2.EzAlice"
    bob.directory.know(bob.did, alice)
    let messages = FakeMessageRepository()
    let sleeper = TestClock()
    let sessions = sessions(bob, messages: messages, hello: StubHelloSender(), sleeper: sleeper)
    let flushing = Task { await sessions.flushUntilCancelled {} }
    let restored = try RatchetPeer(did: alice, clock: clock, seed: 30)
    let (body, created) = try await restoredInit(from: restored, to: bob, createdAfter: 1)
    _ = try await bob.service.acceptInit(
      ourDid: bob.did, peerDid: alice, createdTimeSeconds: created, body: body)
    #expect(await waitUntil { resends(messages) == 1 })
    #expect(await owesNothing(bob, to: alice))
    // Owed again a moment later, as a resend that failed is: the interval since the first is not up
    try await bob.service.oweResend(ourDid: bob.did, peerDid: alice)
    #expect(await sleeper.waitForSleepers(1))

    flushing.cancel()
    await flushing.value

    #expect(await waitUntil { sleeper.sleeperCount == 0 })
    sleeper.advance(by: .seconds(10 * 60))
    try await Task.sleep(for: .milliseconds(50))
    #expect(resends(messages) == 1)
    #expect(try await bob.service.owedOf(ourDid: bob.did, peerDid: alice)?.resend == true)

    // The next connection's sweep: the interval is up, so it is sent
    clock.advance(by: .seconds(10 * 60))
    let next = Task { await sessions.flushUntilCancelled {} }
    defer { next.cancel() }
    #expect(await waitUntil { resends(messages) == 2 })
  }

  @Test("announcing a restore asks every peer that has no session for one, as restored")
  func announceRestoredAsksEveryPeer() async throws {
    let (alice, bob) = try peers()
    alice.directory.setPeers([RatchetPair(ourDid: alice.did, peerDid: bob.did)])
    let messages = FakeMessageRepository()

    await sessions(alice, messages: messages, hello: StubHelloSender()).announceRestored()

    #expect(alice.initSender.all.map(\.peerDid) == [bob.did])
    #expect(alice.initSender.all.first?.reason == .restored)
  }

  @Test("a linked device announces nothing as restored")
  func linkedDeviceAnnouncesNothing() async throws {
    let (alice, bob) = try peers()
    alice.directory.setPeers([RatchetPair(ourDid: alice.did, peerDid: bob.did)])

    await sessions(
      alice, messages: FakeMessageRepository(), hello: StubHelloSender(), isMain: false
    ).announceRestored()

    #expect(alice.initSender.all.isEmpty)
  }

  @Test("announcing a restore reaches every listed device of each peer, as restored")
  func announceRestoredReachesListedDevices() async throws {
    let verifier = FakeDeviceVerifier()
    let alice = try RatchetPeer(
      did: "did:peer:2.EzAlice", clock: clock, seed: 1, verifier: verifier)
    let bobRoot = "did:peer:2.EzBob"
    let phone = "did:peer:2.EzBobPhone"
    let list = FakeDeviceVerifier.blob(root: bobRoot, version: 3, devices: [phone])
    verifier.accepts(
      list,
      as: VerifiedDevices(
        version: 3, rootDid: bobRoot,
        devices: [ListedDevice(did: phone, ik: Data(repeating: 1, count: 32))], tag: "bob-tag-0001"
      ))
    alice.directory.know(alice.did, bobRoot)
    _ = try await alice.intake?.apply(list, ourDid: alice.did)
    alice.directory.setPeers([RatchetPair(ourDid: alice.did, peerDid: bobRoot)])

    await sessions(alice, messages: FakeMessageRepository(), hello: StubHelloSender())
      .announceRestored()

    #expect(Set(alice.initSender.all.map(\.peerDid)) == [bobRoot, phone])
    #expect(alice.initSender.all.allSatisfy { $0.reason == .restored })
  }

  @Test("an init that came inside a ratchet frame is not an init")
  func initInsideARatchetFrameIsIgnored() async throws {
    let (alice, bob) = try peers()
    bob.directory.know(bob.did, alice.did)
    let envelope = try #require(
      try await alice.service.buildInit(ourDid: alice.did, peerDid: bob.did, reason: .new))
    var json = try JSONObject(parsing: envelope)
    json.put("to", JSONArray([bob.did]))
    json.put(InboundChannel.fieldChannel, InboundChannel.ratchet)

    await sessions(bob, messages: FakeMessageRepository(), hello: StubHelloSender())
      .handleInit(json.serialized() ?? "")

    #expect(try await bob.service.hasSession(ourDid: bob.did, peerDid: alice.did) == false)
  }

  @Test("a bare init is accepted: the session exists, with a hello owed")
  func bareInitIsAccepted() async throws {
    let (alice, bob) = try peers()
    bob.directory.know(bob.did, alice.did)
    let envelope = try #require(
      try await alice.service.buildInit(ourDid: alice.did, peerDid: bob.did, reason: .new))
    var json = try JSONObject(parsing: envelope)
    json.put("to", JSONArray([bob.did]))
    json.put("from", alice.did)
    json.put(InboundChannel.fieldChannel, InboundChannel.bare)
    json.put(InboundChannel.fieldCreatedTime, Self.now / 1_000)

    await sessions(bob, messages: FakeMessageRepository(), hello: StubHelloSender())
      .handleInit(json.serialized() ?? "")

    #expect(try await bob.service.hasSession(ourDid: bob.did, peerDid: alice.did))
    #expect(try await bob.service.owedOf(ourDid: bob.did, peerDid: alice.did)?.hello == true)
  }

  @Test("a restored init under another identity key tells the directory, a first init does not")
  func restoredInitWithANewKeyIsReported() async throws {
    let (alice, bob) = try peers()
    bob.directory.know(bob.did, alice.did)
    let sessions = sessions(bob, messages: FakeMessageRepository(), hello: StubHelloSender())
    func bare(_ envelope: String, createdAfter n: Int64) throws -> String {
      var json = try JSONObject(parsing: envelope)
      json.put("to", JSONArray([bob.did]))
      json.put("from", alice.did)
      json.put(InboundChannel.fieldChannel, InboundChannel.bare)
      json.put(InboundChannel.fieldCreatedTime, Self.now / 1_000 + n)
      return json.serialized() ?? ""
    }
    let first = try #require(
      try await alice.service.buildInit(ourDid: alice.did, peerDid: bob.did, reason: .new))
    await sessions.handleInit(try bare(first, createdAfter: 0))
    #expect(bob.directory.restored.isEmpty)

    let restoredAlice = try RatchetPeer(did: alice.did, clock: clock, seed: 5)
    let second = try #require(
      try await restoredAlice.service.buildInit(
        ourDid: alice.did, peerDid: bob.did, reason: .restored, haveUntil: 0))
    clock.advance(by: .seconds(601))
    await sessions.handleInit(try bare(second, createdAfter: 60))

    #expect(bob.directory.restored == [RatchetPair(ourDid: bob.did, peerDid: alice.did)])
  }
}
