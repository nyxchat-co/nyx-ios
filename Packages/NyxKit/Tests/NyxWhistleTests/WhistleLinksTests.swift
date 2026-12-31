import Foundation
import NyxDomain
import NyxFoundation
import NyxNetwork
import NyxProtocol
import NyxTestSupport
import NyxTor
import Testing

@testable import NyxNavia
@testable import NyxWhistle

/// `WhistleLinks` and `WhistleLink` over scripted sockets, a scripted proof of work, a fake Tor and
/// a test clock: the isolation of one link per whistle DID, the wait for Tor with nothing dialled,
/// the handshake, the sends that never leave the link's own socket, and the foreground and
/// background of the links. Mirrors nyx-android's `WhistleLinksTest` for the parts iOS has.
@Suite(.timeLimit(.minutes(1)))
struct WhistleLinksTests {
  static let did = "did:peer:2.Ez6LSwhistleOne"
  static let didB = "did:peer:2.Ez6LSwhistleTwo"
  static let mediator = "did:peer:2.EzMediatorOnion"
  static let conversation = "conv-1"
  static let nonce = "session-nonce-1"

  let clock = TestClock()
  let clocks = ManualClock(wallMillis: 1_000)
  let tor: FakeWhistleTor
  let sockets = ScriptedSockets()
  let navia = FakeWhistleNavia()
  let pow = FakePowSolver()
  let deliveries = FakeDeliveries()
  let visibility: FakeVisibility
  let repository = FakeWhistleRepository()
  let receipts = RecordingDeliveredReceiptQueue()
  let linkedUp = Recorded<String>()
  let logs = RecordingLogSink()
  let links: WhistleLinks

  init(
    torStatus: TorStatus = .ready, visible: Bool = true,
    bridges: @escaping @Sendable () async throws -> TorBridgeChoice = { TorBridgeChoice() },
    linked: [LinkedWhistle] = [LinkedWhistle(whistleDid: did, conversationId: conversation)]
  ) {
    let tor = FakeWhistleTor(status: torStatus)
    let visibility = FakeVisibility(visible: visible)
    let repository = repository
    let linkedUp = linkedUp
    repository.stub {
      $0.linkedWhistles = { linked }
      $0.onLinkUp = { linkedUp.append($0) }
    }
    self.tor = tor
    self.visibility = visibility
    links = WhistleLinks(
      tor: tor, bridges: bridges, sockets: sockets, pow: pow, navia: navia,
      deliveries: deliveries, visibility: visibility, whistles: { repository },
      receipts: receipts, mediatorDID: Self.mediator, clock: clock, wallClock: clocks,
      randomUnit: { 0.5 }, log: logs.log(.whistles))
  }

  // MARK: Waiting for Tor

  @Test("the wait for Tor is dated on the monotonic clock, which a change of the date cannot move")
  func waitIsDatedMonotonically() async throws {
    let rig = Self(torStatus: .off)
    let states = rig.record(Self.conversation)
    rig.links.onSessionOpen()
    let began = rig.clocks.monotonicNow

    rig.links.wake(Self.did)

    #expect(await waitUntil { states.values.contains(.waitingForTor(since: began)) })
  }

  @Test(
    "a link with a reason and no Tor waits, asks for Tor, and dials, resolves and packs nothing")
  func waitsForTorAndDialsNothing() async throws {
    let rig = Self(torStatus: .off)
    let states = rig.record(Self.conversation)
    rig.links.onSessionOpen()

    rig.links.wake(Self.did)

    #expect(await waitUntil { states.values.contains { Self.isWaiting($0) } })
    #expect(await waitUntil { rig.tor.calls.contains("start") })
    #expect(rig.tor.calls.contains("hold:whistles"))
    #expect(rig.sockets.opened.isEmpty)
    #expect(rig.navia.calls.isEmpty)
  }

  @Test(
    "a send into a link that waits for Tor packs nothing, wakes the link and says not connected")
  func sendWhileWaitingForTor() async throws {
    let rig = Self(torStatus: .off)
    rig.links.onSessionOpen()

    let result = try await rig.links.send(
      whistleDid: Self.did, to: "did:peer:2.thread", envelope: #"{"id":"m-1"}"#, openNavia: false)

    #expect(result == .notConnected)
    #expect(rig.navia.calls.isEmpty)
    #expect(rig.sockets.opened.isEmpty)
    #expect(await waitUntil { rig.tor.calls.contains("start") })
  }

  @Test("giving up a turn's dial leaves what a message of the person asked for")
  func givingUpKeepsTheSendsDemand() async throws {
    // Given - a text waits for Tor, and a turn asks for the same link
    let rig = Self(torStatus: .off)
    let states = rig.record(Self.conversation)
    rig.links.onSessionOpen()
    _ = try await rig.links.send(
      whistleDid: Self.did, to: "did:peer:2.thread", envelope: #"{"id":"m-1"}"#, openNavia: false)
    let turn = Task { await rig.links.awaitUpForTurn(Self.did, timeout: .seconds(90)) }
    #expect(await waitUntil { states.values.contains { Self.isWaiting($0) } })
    // The turn has asked for its dial by now
    try await Task.sleep(for: .milliseconds(100))

    // When - the turn gives its dial up
    turn.cancel()
    rig.links.giveUp(Self.did)
    try await Task.sleep(for: .milliseconds(100))
    rig.tor.set(.ready)

    // Then - the link dials for the text all the same, a gap after Tor came back and well before
    // its foreground poll
    await rig.passSpread()
    #expect(await waitUntil { rig.sockets.opened.count == 1 })
  }

  @Test("a turn that asks for a link in the background leaves nothing to dial at the return")
  func turnAsksNothingInTheBackground() async throws {
    // Given - a link that is parked by the background
    let rig = Self()
    rig.links.onSessionOpen()
    rig.visibility.background()
    try await Task.sleep(for: .milliseconds(100))
    let turn = Task { await rig.links.awaitUpForTurn(Self.did, timeout: .seconds(90)) }
    try await Task.sleep(for: .milliseconds(100))

    // When - the app returns
    turn.cancel()
    rig.visibility.foreground()

    // Then - no socket is opened for the turn
    try await Task.sleep(for: .milliseconds(200))
    #expect(rig.sockets.opened.isEmpty)
  }

  @Test("whistle links that waited for Tor together dial a gap apart")
  func whistleLinksSpreadAfterTor() async throws {
    let rig = Self(torStatus: .off)
    let states = rig.record(Self.conversation)
    rig.links.onSessionOpen()
    rig.links.wake(Self.did)
    rig.links.wake(Self.didB)
    #expect(await waitUntil { states.values.contains { Self.isWaiting($0) } })
    try await Task.sleep(for: .milliseconds(100))
    let gap = AppConstants.Mailbox.catchUpGap(
      raw: -Double(AppConstants.Mailbox.catchUpGapMean.components.seconds) * 1_000 * log(0.5))

    rig.tor.set(.ready)
    try await Task.sleep(for: .milliseconds(100))
    #expect(rig.sockets.opened.isEmpty)
    rig.clock.advance(by: gap)

    #expect(await waitUntil { rig.sockets.opened.count == 1 })
    try await Task.sleep(for: .milliseconds(100))
    #expect(rig.sockets.opened.count == 1)
    rig.clock.advance(by: gap)
    #expect(await waitUntil { rig.sockets.opened.count == 2 })
  }

  @Test("a wait withdrawn from the line costs those behind it nothing")
  func withdrawnWaitIsSkipped() async {
    let clock = TestClock()
    let line = SpreadLine(clock: clock)
    let first = line.wait(.seconds(10))
    let second = line.wait(.seconds(10))
    let gaveUp = Task { for await _ in first {} }
    #expect(await clock.waitForSleepers(1))

    gaveUp.cancel()
    await gaveUp.value
    let done = Task { for await _ in second {} }
    #expect(await clock.waitForSleepers(1))
    #expect(clock.nextDeadline == .at(.seconds(10)))
    clock.advance(by: .seconds(10))

    await done.value
  }

  @Test("a dial given up while Tor is down is not made once Tor returns")
  func givenUpDialIsNotMade() async throws {
    let rig = Self(torStatus: .off)
    let states = rig.record(Self.conversation)
    rig.links.onSessionOpen()
    let turn = Task { await rig.links.awaitUpForTurn(Self.did, timeout: .seconds(90)) }
    #expect(await waitUntil { states.values.contains { Self.isWaiting($0) } })

    rig.links.giveUp(Self.did)
    turn.cancel()
    try await Task.sleep(for: .milliseconds(100))
    rig.tor.set(.ready)

    try await Task.sleep(for: .milliseconds(200))
    #expect(rig.sockets.opened.isEmpty)
  }

  @Test("once Tor is ready the waiting link dials its own whistle DID and authenticates")
  func dialsWhenTorBecomesReady() async throws {
    let rig = Self(torStatus: .off)
    rig.links.onSessionOpen()
    rig.links.wake(Self.did)
    #expect(await waitUntil { rig.tor.calls.contains("start") })
    #expect(rig.sockets.opened.isEmpty)

    rig.tor.set(.ready)
    await rig.passSpread()

    #expect(await waitUntil { rig.sockets.opened.count == 1 })
    #expect(rig.sockets.opened[0].whistleDid == Self.did)
    try await rig.acknowledgeAuth(rig.sockets.sockets[0])
    #expect(await waitUntil { rig.links.isUp(Self.did) })
    #expect(await waitUntil { rig.linkedUp.values == [Self.did] })
  }

  @Test("a wait that outlives its bound answers false and a link that comes up answers true")
  func awaitUp() async throws {
    let rig = Self(torStatus: .off)
    rig.links.onSessionOpen()
    let links = rig.links
    let timedOut = Task { await links.awaitUp(Self.did, timeout: .seconds(60)) }
    #expect(await waitUntil { rig.clock.sleeperCount > 0 })

    rig.clock.advance(by: .seconds(61))

    #expect(await timedOut.value == false)

    rig.tor.set(.ready)
    let comesUp = Task { await links.awaitUp(Self.did, timeout: .seconds(60)) }
    await rig.passSpread()
    #expect(await waitUntil { rig.sockets.opened.count >= 1 })
    try await rig.acknowledgeAuth(rig.sockets.sockets[0])
    #expect(await comesUp.value)
  }

  // MARK: One link per whistle DID

  @Test(
    "each whistle DID has its own link, socket and AUTH, and a retired link gives its port back")
  func oneLinkPerWhistleDid() async throws {
    let rig = Self()
    rig.links.onSessionOpen()

    rig.links.wake(Self.did)
    rig.links.wake(Self.didB)

    #expect(await waitUntil { rig.sockets.opened.count == 2 })
    #expect(Set(rig.sockets.opened.map(\.whistleDid)) == [Self.did, Self.didB])
    for socket in rig.sockets.sockets {
      try await rig.acknowledgeAuth(socket)
    }
    let authors = rig.sockets.sockets.compactMap { socket in
      (try? JSONObject(parsing: socket.sent[0]))?.optString("from")
    }
    #expect(Set(authors) == [Self.did, Self.didB])
    #expect(await waitUntil { rig.links.isUp(Self.did) && rig.links.isUp(Self.didB) })

    // A link that is up ends after its idle close, once the whistle is retired
    rig.links.retire(Self.did)

    #expect(
      await waitUntil {
        rig.clock.advance(by: .seconds(1))
        return rig.sockets.released == [Self.did]
      })
    // Only the retired whistle's port is given back
    #expect(rig.sockets.released == [Self.did])
  }

  // MARK: The handshake

  @Test("the AUTH names the whistle DID, the fixed client record, and carries the proof")
  func authBody() async throws {
    let rig = Self()
    rig.links.onSessionOpen()
    rig.links.wake(Self.did)
    #expect(await waitUntil { rig.sockets.sockets.first?.sent.count == 1 })

    let auth = try JSONObject(parsing: try #require(rig.sockets.sockets[0].sent.first))
    let body = try #require(auth.optJSONObject("body"))
    #expect(auth.optString("from") == Self.did)
    #expect(auth.optString("type") == MediatorPlaintext.typeAuth)
    #expect(body.optString("challenge") == ScriptedSockets.challenge)
    ScriptedSockets.expectClientRecord(body)
    #expect(body.optJSONObject("pow")?.optLong("n") == Int64(FakePowSolver.counter))
    #expect(!auth.has("device_epoch"))
  }

  @Test("an account the mediator has not accepted solves at bits_new, one it has at bits_known")
  func powBitsFollowTheEstablishedMark() async throws {
    let fresh = Self()
    fresh.links.onSessionOpen()
    fresh.links.wake(Self.did)
    #expect(await waitUntil { fresh.pow.solves.count == 1 })
    #expect(fresh.pow.solves == [FakePowSolver.Solve(nonceLength: 16, did: Self.did, bits: 12)])

    let known = Self()
    known.navia.setEstablished(true)
    known.links.onSessionOpen()
    known.links.wake(Self.did)
    #expect(await waitUntil { known.pow.solves.count == 1 })
    #expect(known.pow.solves == [FakePowSolver.Solve(nonceLength: 16, did: Self.did, bits: 8)])
  }

  @Test("a hello asking for an unknown algorithm or too many bits is not answered")
  func refusesAHardOrUnknownProof() async throws {
    for hello in [
      ScriptedSockets.hello(algorithm: "scrypt"),
      ScriptedSockets.hello(known: 8, new: AppConstants.Whistle.powMaxBits + 1),
    ] {
      let rig = Self()
      rig.sockets.greet(with: hello)
      rig.links.onSessionOpen()
      rig.links.wake(Self.did)

      #expect(await waitUntil { rig.sockets.opened.count >= 1 })
      #expect(await waitUntil { rig.sockets.sockets[0].isEnded })
      #expect(rig.pow.solves.isEmpty)
      #expect(rig.sockets.sockets[0].sent.isEmpty)
      #expect(!rig.links.isUp(Self.did))
    }
  }

  @Test("pow_required clears the established mark and dials again at once")
  func powRequiredRedials() async throws {
    let rig = Self()
    rig.navia.setEstablished(true)
    rig.links.onSessionOpen()
    rig.links.wake(Self.did)
    #expect(await waitUntil { rig.sockets.sockets.first?.sent.count == 1 })

    rig.sockets.sockets[0].push("pow_required")

    #expect(await waitUntil { rig.sockets.opened.count == 2 })
    #expect(rig.navia.calls.contains("established:false"))
    #expect(rig.sockets.opened.map(\.attempt) == [0, 0])
  }

  @Test("a dial that fails is redialled after the first backoff, on the next host")
  func redialAfterAFailedDial() async throws {
    let rig = Self()
    rig.sockets.fail(with: TestFailure("no route"))
    rig.links.onSessionOpen()
    rig.links.wake(Self.did)
    #expect(await waitUntil { rig.sockets.opened.count == 1 })
    // The backoff sleep, beside the poll's: the first redial after the first failure
    #expect(
      await waitUntil {
        rig.clock.deadlines.contains { $0.offset == AppConstants.Whistle.redialFirst }
      })

    rig.clock.advance(by: AppConstants.Whistle.redialFirst)

    #expect(await waitUntil { rig.sockets.opened.count == 2 })
    #expect(rig.sockets.opened.map(\.attempt) == [0, 1])
  }

  // MARK: After the handshake

  @Test("a queued delivery goes to the inbound pipeline with this socket as its origin")
  func deliveriesGoToThePipeline() async throws {
    let rig = Self()
    let socket = try await rig.bringUp(Self.did)

    socket.push(#"{"delivery_id":"d-1","json":{"protected":"x"}}"#)

    #expect(await waitUntil { rig.deliveries.offered.count == 1 })
    let origin = rig.deliveries.offered[0].origin
    #expect(origin.whistleDid == Self.did)
    origin.ack(target: "d-1")
    #expect(await waitUntil { socket.sent.count == 2 })
    let ack = try JSONObject(parsing: socket.sent[1])
    #expect(ack.optString("type") == MediatorPlaintext.typeAck)
    #expect(ack.optString("from") == Self.did)
  }

  @Test("a send is written on the link's own socket and answered by the mediator's ACK")
  func sendIsAcknowledged() async throws {
    let rig = Self()
    let socket = try await rig.bringUp(Self.did)
    let links = rig.links

    let sending = Task {
      try await links.send(
        whistleDid: Self.did, to: "did:peer:2.thread", envelope: #"{"id":"m-1"}"#, openNavia: false)
    }
    #expect(await waitUntil { socket.sent.count == 2 })
    #expect(socket.sent[1] == #"{"id":"m-1"}"#)
    socket.push(rig.mediatorAck(for: "m-1", to: Self.did))

    #expect(try await sending.value == .acked)
  }

  @Test("a frame packed for another whistle account is refused by the link and never written")
  func refusesAFrameOfAnotherAccount() async throws {
    let rig = Self()
    let socket = try await rig.bringUp(Self.did)
    rig.navia.packRouted(as: Self.didB)

    let result = try await rig.links.send(
      whistleDid: Self.did, to: "did:peer:2.thread", envelope: #"{"id":"m-2"}"#, openNavia: false)

    guard case .failed = result else {
      Issue.record("expected a failure")
      return
    }
    #expect(socket.sent.count == 1)
  }

  @Test("a mediator frame that does not name this account is not an ACK")
  func ignoresAnotherAccountsAck() async throws {
    let rig = Self()
    rig.links.onSessionOpen()
    rig.links.wake(Self.did)
    #expect(await waitUntil { rig.sockets.sockets.first?.sent.count == 1 })
    let socket = rig.sockets.sockets[0]
    let authId = try #require(JSONObject(parsing: socket.sent[0]).optString("id"))

    socket.push(rig.mediatorAck(for: authId, to: Self.didB))

    #expect(await waitUntil { rig.navia.calls.contains("unpack") })
    #expect(!rig.links.isUp(Self.did))
  }

  // MARK: Foreground and background

  @Test("the links wake Tor before listing, poll once after a random delay, and not before")
  func foregroundPollsAfterADelay() async throws {
    let rig = Self()
    rig.links.onSessionOpen()

    #expect(await waitUntil { rig.tor.calls.contains("start") })
    #expect(rig.tor.calls.first == "dormant:false")
    #expect(await waitUntil { rig.clock.sleeperCount > 0 })
    #expect(rig.sockets.opened.isEmpty)

    // The first poll waits a random time in the first range: its middle for a random unit of 0.5
    rig.clock.advance(by: .seconds(25))

    #expect(await waitUntil { rig.sockets.opened.count == 1 })
    #expect(rig.sockets.opened[0].whistleDid == Self.did)
  }

  @Test("Tor starts with the bridges the person chose")
  func startsWithTheChosenBridges() async throws {
    let rig = Self(bridges: { TorBridgeChoice() })

    rig.links.onSessionOpen()

    #expect(await waitUntil { rig.tor.calls.contains("start") })
    #expect(rig.tor.started == [TorBridgeChoice()])
  }

  @Test("a choice that cannot be read starts no Tor and takes no hold")
  func unreadableChoiceStartsNothing() async throws {
    let rig = Self(bridges: { throw UnreadableBridges() })

    rig.links.onSessionOpen()

    #expect(
      await waitUntil {
        rig.logs.messages.contains("Tor could not be asked to start (UnreadableBridges)")
      })
    #expect(!rig.tor.calls.contains("start"))
    #expect(!rig.tor.calls.contains("hold:whistles"))
    #expect(rig.sockets.opened.isEmpty)
  }

  @Test("with no whistle Tor is told to wake and never started")
  func noWhistleNeverStartsTor() async throws {
    let rig = Self(linked: [])

    rig.links.onSessionOpen()

    #expect(await waitUntil { rig.tor.calls == ["dormant:false"] })
    rig.clock.advance(by: .seconds(120))
    #expect(rig.tor.calls == ["dormant:false"])
    #expect(rig.sockets.opened.isEmpty)
  }

  @Test("the background closes the sockets and sends Tor to sleep, the foreground wakes it first")
  func backgroundAndForeground() async throws {
    let rig = Self()
    let socket = try await rig.bringUp(Self.did)

    rig.visibility.background()

    #expect(await waitUntil { socket.isEnded })
    #expect(await waitUntil { rig.tor.calls.last == "dormant:true" })
    // A wake in the background dials nothing, and is not kept for the return
    rig.links.wake(Self.did)
    rig.clock.advance(by: .seconds(30))
    #expect(rig.sockets.opened.count == 1)

    rig.visibility.foreground()
    try await Task.sleep(for: .milliseconds(100))
    #expect(rig.sockets.opened.count == 1)

    // The link comes back at its own poll
    #expect(
      await waitUntil {
        rig.clock.advance(by: .seconds(5))
        return rig.sockets.opened.count == 2
      })
    let calls = rig.tor.calls
    let sleeps = try #require(calls.lastIndex(of: "dormant:true"))
    let wakes = try #require(calls.lastIndex(of: "dormant:false"))
    #expect(wakes > sleeps)
  }

  @Test("the background writes the held receipts before the link that carries them closes")
  func backgroundFlushesReceiptsFirst() async throws {
    let rig = Self()
    let socket = try await rig.bringUp(Self.did)
    let endedAtFlush = Recorded<Bool>()
    rig.receipts.onFlush { endedAtFlush.append(socket.isEnded) }

    rig.visibility.background()

    #expect(await waitUntil { socket.isEnded })
    #expect(endedAtFlush.values == [false])
  }

  @Test("a frame the link writes restarts its idle close")
  func writeRestartsIdleClose() async throws {
    let rig = Self()
    let socket = try await rig.bringUp(Self.did)
    #expect(await waitUntil { rig.clock.deadlines.contains(.at(.seconds(10))) })
    rig.clock.advance(by: .seconds(3))

    let written = try await rig.links.sendUnconfirmed(
      whistleDid: Self.did, to: "did:peer:2.thread", envelope: #"{"id":"m-1"}"#, openNavia: false)

    #expect(written)
    #expect(await waitUntil { rig.clock.deadlines.contains(.at(.seconds(13))) })
    #expect(!socket.isEnded)
    rig.clock.advance(by: .seconds(10))
    #expect(await waitUntil { socket.isEnded })
  }

  @Test(
    "the background lets a write still queued in the socket finish, for a second at most",
    arguments: [true, false])
  func backgroundWaitsForTheSocketToWrite(finishes: Bool) async throws {
    let rig = Self()
    let socket = try await rig.bringUp(Self.did)
    socket.holdWrites()
    let due = rig.clock.now.advanced(by: .seconds(1))

    rig.visibility.background()

    #expect(await waitUntil { rig.clock.deadlines.contains(due) })
    #expect(!socket.isEnded)
    if finishes {
      socket.releaseWrites()
    } else {
      rig.clock.advance(by: .seconds(1))
    }
    #expect(await waitUntil { socket.isEnded })
  }

  @Test("an app that is back on screen when the flush ends keeps its links")
  func quickReturnKeepsTheLinks() async throws {
    let rig = Self()
    let socket = try await rig.bringUp(Self.did)
    let linksUpAtSecondFlush = Recorded<Bool>()
    let receipts = rig.receipts
    let visibility = rig.visibility
    let tor = rig.tor
    receipts.onFlush {
      if receipts.flushCount == 1 {
        visibility.foreground()
      } else {
        linksUpAtSecondFlush.append(!socket.isEnded && !tor.calls.contains("dormant:true"))
      }
    }

    // The stops are served one after another, so the second flush starts once the first stop has
    // been answered
    visibility.background()
    #expect(await waitUntil { receipts.flushCount == 1 })
    visibility.background()

    #expect(await waitUntil { socket.isEnded })
    #expect(linksUpAtSecondFlush.values == [true])
  }

  @Test("an unconfirmed send into a link that is down is dropped and wakes nothing")
  func unconfirmedSendWakesNothing() async throws {
    let rig = Self(torStatus: .off, linked: [])
    rig.links.onSessionOpen()

    let written = try await rig.links.sendUnconfirmed(
      whistleDid: Self.did, to: "did:peer:2.thread", envelope: #"{"id":"m-1"}"#,
      openNavia: false)

    #expect(!written)
    #expect(rig.navia.calls.isEmpty)
    // A wake asks Tor to start; this is the same channel the wake below is read on
    let started = await waitUntil(timeout: .milliseconds(200)) { rig.tor.calls.contains("start") }
    #expect(!started)
    rig.links.wake(Self.did)
    #expect(await waitUntil { rig.tor.calls.contains("start") })
  }

  @Test("closing the session closes every socket and stops Tor")
  func sessionClosed() async throws {
    let rig = Self()
    let socket = try await rig.bringUp(Self.did)

    await rig.links.onSessionClosed()

    #expect(socket.isEnded)
    #expect(rig.tor.calls.last == "stop")
    #expect(!rig.links.isUp(Self.did))
  }

  // MARK: Logs

  @Test("no log line names a DID, the challenge or a frame, on a good run or a failed one")
  func logsNameNothingSecret() async throws {
    let good = Self()
    let socket = try await good.bringUp(Self.did)
    socket.drop()

    let bad = Self()
    bad.sockets.greet(with: ScriptedSockets.hello(algorithm: "scrypt"))
    bad.links.onSessionOpen()
    bad.links.wake(Self.did)
    #expect(await waitUntil { bad.sockets.opened.count >= 1 })
    let failing = Self()
    failing.sockets.fail(with: TestFailure("secret-ish text"))
    failing.links.onSessionOpen()
    failing.links.wake(Self.did)
    #expect(await waitUntil { failing.sockets.opened.count >= 1 })
    #expect(await waitUntil { failing.logs.messages.count >= 1 })

    for rig in [good, bad, failing] {
      for line in rig.logs.messages {
        for secret in [Self.did, Self.didB, Self.mediator, ScriptedSockets.challenge, "secret-ish"]
        {
          #expect(!line.contains(secret), "\(line)")
        }
      }
    }
  }

  // MARK: Helpers

  /// The states of the link of `conversation`, as the screen reads them.
  func record(_ conversation: String) -> Recorded<WhistleLinkState> {
    let states = Recorded<WhistleLinkState>()
    let stream = links.state(of: conversation)
    Task { for await state in stream { states.append(state) } }
    return states
  }

  static func isWaiting(_ state: WhistleLinkState) -> Bool {
    if case .waitingForTor = state { return true }
    return false
  }

  /// A mediator ACK of message `id`, addressed to `did`, with `extra`, members of the body in JSON
  /// text, after the ids.
  func mediatorAck(for id: String, to did: String, extra: String = "") -> String {
    #"{"id":"ack-\#(id)","type":"\#(MediatorPlaintext.typeAck)","from":"\#(Self.mediator)","to":["\#(did)"],"body":{"ids":["\#(id)"]\#(extra)}}"#
  }

  /// Answers the AUTH `socket` was written with the mediator's ACK, which carries a session that
  /// lists `features` when it is given.
  func acknowledgeAuth(_ socket: ScriptedSocket, features: [String]? = nil) async throws {
    #expect(await waitUntil { !socket.sent.isEmpty })
    let auth = try JSONObject(parsing: try #require(socket.sent.first))
    let session = features.map { listed in
      #","session":{"nonce":"\#(Self.nonce)","features":[\#(listed.map { "\"\($0)\"" }.joined(separator: ","))]}"#
    }
    socket.push(
      mediatorAck(for: auth.optString("id"), to: auth.optString("from"), extra: session ?? ""))
  }

  /// Lets the gap a link takes once Tor is back pass.
  func passSpread() async {
    try? await Task.sleep(for: .milliseconds(100))
    clock.advance(
      by: AppConstants.Mailbox.catchUpGap(
        raw: -Double(AppConstants.Mailbox.catchUpGapMean.components.seconds) * 1_000 * log(0.5)))
  }

  /// Wakes the link of `did` and takes it to authenticated; returns its socket. The AUTH ACK
  /// carries a session that lists `features` when it is given.
  func bringUp(_ did: String, features: [String]? = nil) async throws -> ScriptedSocket {
    links.onSessionOpen()
    links.wake(did)
    #expect(await waitUntil { !sockets.sockets.isEmpty })
    let socket = sockets.sockets[0]
    try await acknowledgeAuth(socket, features: features)
    #expect(await waitUntil { links.isUp(did) })
    return socket
  }
}

private struct UnreadableBridges: Error {}
