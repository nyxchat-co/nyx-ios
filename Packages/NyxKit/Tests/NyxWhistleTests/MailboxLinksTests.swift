import Foundation
import NyxDomain
import NyxFoundation
import NyxNetwork
import NyxProtocol
import NyxTestSupport
import NyxTor
import Testing
import os

@testable import NyxNavia
@testable import NyxWhistle

/// `MailboxLinks` and the link of kind `.mailbox` over scripted sockets: what the AUTH claims and
/// how it is stamped, the price of a new mailbox, one isolation key and one port per mailbox, the
/// idle close, and the routing of a send from a mailbox DID to its own link.
@Suite(.timeLimit(.minutes(1)))
struct MailboxLinksTests {
  static let did = "did:peer:2.Ez6LSmailboxOne"
  static let didB = "did:peer:2.Ez6LSmailboxTwo"
  static let mediator = "did:peer:2.EzMediatorOnion"
  static let box = 21

  let clock = TestClock()
  let clocks = ManualClock(wallMillis: 1_000)
  let tor = FakeWhistleTor(status: .ready)
  let sockets = ScriptedSockets()
  let navia = FakeWhistleNavia()
  let pow = FakePowSolver()
  let deliveries = FakeDeliveries()
  let visibility = FakeVisibility(visible: true)
  let registry = FakeMailboxRegistry(dids: [Self.did, Self.didB])
  let links: MailboxLinks

  init(
    funding: (any PayFunding)? = nil, maximum: Bool = true,
    closedRefusal: any ClosedRefusal = NoClosedRefusal(),
    closedDestination: @escaping @Sendable (String) async -> Void = { _ in }
  ) {
    sockets.greet(with: ScriptedSockets.hello(box: Self.box))
    links = MailboxLinks(
      tor: tor, bridges: { TorBridgeChoice() }, sockets: sockets, pow: pow, navia: navia,
      deliveries: deliveries, visibility: visibility, registry: { [registry] in registry },
      receipts: RecordingDeliveredReceiptQueue(), payFunding: { funding },
      mediatorDID: Self.mediator, clock: clock, wallClock: clocks, randomUnit: { 0.5 },
      log: RecordingLogSink().log(.whistles), maximum: { maximum }, closedRefusal: closedRefusal,
      closedDestination: closedDestination)
  }

  /// The AUTH the first socket was written with.
  private func auth() async throws -> JSONObject {
    #expect(await waitUntil { sockets.sockets.first?.sent.count == 1 })
    return try JSONObject(parsing: try #require(sockets.sockets[0].sent.first))
  }

  private func dial(_ did: String = Self.did) {
    links.onSessionOpen()
    links.wake(did)
  }

  @Test("a dial asked for before the session opens goes out once it opens")
  func dialWaitsForTheSession() async {
    let rig = Self()
    let up = Task { await rig.links.awaitUp(Self.did, timeout: .seconds(60)) }
    await Task.yield()
    #expect(rig.sockets.sockets.isEmpty)

    rig.links.onSessionOpen()

    #expect(await waitUntil { rig.sockets.sockets.count == 1 })
    up.cancel()
  }

  // MARK: The AUTH

  private final class RecordingRefusal: ClosedRefusal {
    private let seen = OSAllocatedUnfairLock(initialState: [(did: String, closing: Data)]())

    var taken: [(did: String, closing: Data)] { seen.withLock { $0 } }

    func take(did: String, closing: Data) async {
      seen.withLock { $0.append((did, closing)) }
    }
  }

  @Test("a mailbox AUTH answered with a closing hands it on with the mailbox's DID")
  func closedRefusal() async throws {
    let refusals = RecordingRefusal()
    let rig = Self(closedRefusal: refusals)
    rig.dial()
    _ = try await rig.auth()

    rig.sockets.sockets[0].push(
      #"{"type":"\#(MediatorDirectFrame.typeClosed)","closing":"bWluZQ"}"#)

    #expect(await waitUntil { !refusals.taken.isEmpty })
    #expect(refusals.taken.map(\.did) == [Self.did])
    #expect(refusals.taken.map(\.closing) == [Data("mine".utf8)])
  }

  @Test(
    "the AUTH claims the mailbox class, carries gen only for a restored mailbox and no device epoch",
    arguments: [(nil, nil), (2, 2)] as [(Int?, Int64?)])
  func authClaimsTheClass(restores: Int?, gen: Int64?) async throws {
    let rig = Self()
    if let restores { rig.registry.setRestoreCount(restores, of: Self.did) }

    rig.dial()
    let body = try #require(try await rig.auth().optJSONObject("body"))

    #expect(body.optString("account") == "mailbox")
    ScriptedSockets.expectClientRecord(body)
    #expect((body.has("gen") ? body.optLong("gen") : nil) == gen)
    #expect(!body.has("device_epoch"))
    #expect(rig.navia.kinds == [.mailbox])
  }

  @Test(
    "a direct frame is stamped with the mediator's time of that link, and none without a Date",
    arguments: [
      (Date(timeIntervalSince1970: 1_700_000_123), [UInt64(1_700_000_123)]),
      (nil, []),
    ] as [(Date?, [UInt64])])
  func stampIsTheServerTime(upgrade: Date?, stamps: [UInt64]) async throws {
    let rig = Self()
    rig.sockets.upgrade(at: upgrade)

    rig.dial()

    if upgrade == nil {
      // Never the device's clock: the link ends before it writes anything
      #expect(await waitUntil { rig.sockets.sockets.first?.isEnded == true })
      #expect(rig.sockets.sockets[0].sent.isEmpty)
    } else {
      _ = try await rig.auth()
    }
    #expect(rig.navia.stamps == stamps)
  }

  @Test(
    "a new mailbox solves at bits_box, a known one at bits_known, and a hello with no price fails",
    arguments: [
      (false, MailboxLinksTests.box, [MailboxLinksTests.box]), (true, MailboxLinksTests.box, [8]),
      (false, nil, []),
    ] as [(Bool, Int?, [Int])])
  func powPrice(established: Bool, offered: Int?, solved: [Int]) async throws {
    let rig = Self()
    rig.sockets.greet(with: ScriptedSockets.hello(box: offered))
    rig.navia.setEstablished(established)

    rig.dial()

    #expect(await waitUntil { rig.pow.solves.count == solved.count })
    #expect(rig.pow.solves.map(\.bits) == solved)
    if solved.isEmpty {
      #expect(await waitUntil { rig.sockets.sockets.first?.isEnded == true })
      #expect(rig.navia.stamps.isEmpty)
    }
  }

  // MARK: The call verifier

  @Test(
    "a mailbox link sets its ring verifier right after the AUTH, and clears it when the chat is blocked"
  )
  func callAuthFollowsTheChat() async throws {
    let rig = Self()
    rig.registry.setCallPeers(["did:peer:2.Ez6LSpeer", nil], of: Self.did)
    rig.links.onSessionOpen()
    rig.links.wake(Self.did)

    try await rig.acknowledgeAuth(features: "\"call/2\"")
    let socket = rig.sockets.sockets[0]
    #expect(await waitUntil { socket.sent.count == 2 })
    let set = try JSONObject(parsing: socket.sent[1])
    socket.push(rig.mediatorAck(for: set.optString("id"), to: Self.did))
    #expect(await waitUntil { socket.sent.count == 3 })
    let cleared = try JSONObject(parsing: socket.sent[2])

    #expect(set.optString("type") == MediatorPlaintext.typeCallAuth)
    #expect(
      set.optJSONObject("body")?.optString("call_auth")
        == Base64Url.encode(FakeWhistleNavia.verifier))
    #expect(!(socket.sent[1].contains("did:peer:2.Ez6LSpeer")))
    #expect(cleared.optJSONObject("body")?["call_auth"] == .null)
  }

  @Test(
    "a mailbox link sends no call-auth while Navia is closed, so the mediator keeps its verifier")
  func closedNaviaSendsNoCallAuth() async throws {
    let rig = Self()
    rig.navia.setRingVerifier(nil)
    rig.registry.setCallPeers(["did:peer:2.Ez6LSpeer"], of: Self.did, staysOpen: true)
    rig.links.onSessionOpen()
    rig.links.wake(Self.did)

    try await rig.acknowledgeAuth(features: "\"call/2\"")
    let socket = rig.sockets.sockets[0]

    #expect(await !waitUntil(timeout: .milliseconds(200)) { socket.sent.count > 1 })
  }

  @Test("a block that comes while the link is down wakes it and clears the verifier")
  func blockClearsTheVerifierWithTheLinkDown() async throws {
    let rig = Self()
    rig.registry.setCallPeers(["did:peer:2.Ez6LSpeer"], of: Self.did, staysOpen: true)
    rig.links.onSessionOpen()
    rig.links.wake(Self.did)
    try await rig.acknowledgeAuth(features: "\"call/2\"")
    let first = rig.sockets.sockets[0]
    #expect(await waitUntil { first.sent.count == 2 })
    first.push(
      rig.mediatorAck(for: try JSONObject(parsing: first.sent[1]).optString("id"), to: Self.did))
    first.drop()
    #expect(await waitUntil { !rig.links.isUp(Self.did) })

    rig.registry.setCallPeers([nil], of: Self.did, staysOpen: true)
    rig.registry.emitCallPeer(nil, of: Self.did)

    #expect(await waitUntil { rig.sockets.sockets.count == 2 })
    let second = rig.sockets.sockets[1]
    #expect(await waitUntil { second.sent.count == 1 })
    let auth = try JSONObject(parsing: second.sent[0])
    second.push(rig.mediatorAck(for: auth.optString("id"), to: Self.did, features: "\"call/2\""))
    #expect(await waitUntil { second.sent.count == 2 })
    let cleared = try JSONObject(parsing: second.sent[1])
    #expect(cleared.optString("type") == MediatorPlaintext.typeCallAuth)
    #expect(cleared.optJSONObject("body")?["call_auth"] == .null)
  }

  // MARK: Sockets

  @Test(
    "two mailboxes dial on their own DIDs, which are their isolation keys, and a retired link gives its port back"
  )
  func oneIsolationKeyEach() async throws {
    let rig = Self()
    rig.links.onSessionOpen()
    rig.links.wake(Self.did)
    rig.links.wake(Self.didB)

    #expect(await waitUntil { rig.sockets.opened.count == 2 })
    #expect(Set(rig.sockets.opened.map(\.whistleDid)) == [Self.did, Self.didB])

    rig.links.retire(Self.did)
    #expect(await waitUntil { rig.sockets.released == [Self.did] })
  }

  @Test("a mailbox link closes after 120 seconds with nothing to do, not after the whistle's 10")
  func idleCloseIsTwoMinutes() async throws {
    let rig = Self()
    rig.dial()
    try await rig.acknowledgeAuth()
    let socket = rig.sockets.sockets[0]
    #expect(await waitUntil { rig.links.isUp(Self.did) })
    #expect(await waitUntil { rig.clock.deadlines.contains(.at(.seconds(120))) })

    rig.clock.advance(by: .seconds(11))
    #expect(!socket.isEnded)

    rig.clock.advance(by: .seconds(110))
    #expect(await waitUntil { socket.isEnded })
    // Idle with no pin, demand or hold: the Tor port goes back
    #expect(await waitUntil { rig.sockets.released == [Self.did] })
  }

  @Test("a mailbox link that closes for want of traffic says since when it was up")
  func quietMailbox() async throws {
    let rig = Self()
    let quiet = Recorded<QuietMailbox>()
    let stream = rig.links.quiet()
    let reader = Task { for await mailbox in stream { quiet.append(mailbox) } }
    defer { reader.cancel() }
    rig.dial()
    try await rig.acknowledgeAuth()
    #expect(await waitUntil { rig.clock.deadlines.contains(.at(.seconds(120))) })
    rig.clocks.advance(by: .seconds(120))
    #expect(quiet.values.isEmpty)

    rig.clock.advance(by: .seconds(120))

    #expect(await waitUntil { !quiet.values.isEmpty })
    #expect(quiet.values == [QuietMailbox(did: Self.did, since: 1_000)])
  }

  @Test("a delivery's time is moved onto the device clock by the Date of its own link")
  func deliveryTimeByTheLinksClock() async throws {
    // Given a device that runs two hours ahead of the mediator
    let rig = Self()
    let now: Int64 = 1_700_000_000_000
    let hour: Int64 = 3_600_000
    rig.clocks.setWall(Date(timeIntervalSince1970: Double(now) / 1_000))
    rig.sockets.upgrade(at: Date(timeIntervalSince1970: Double(now - 2 * hour) / 1_000))
    rig.dial()
    try await rig.acknowledgeAuth()
    #expect(await waitUntil { rig.links.isUp(Self.did) })
    rig.sockets.sockets[0].push(#"{"delivery_id":"d-1","json":"{}"}"#)
    #expect(await waitUntil { rig.deliveries.offered.count == 1 })

    // When a delivery waited an hour at the mediator
    let stamp = rig.deliveries.offered[0].origin.onDeviceClock(now - 3 * hour, now: now)

    // Then
    #expect(stamp == now - hour)
  }

  @Test("closing the session gives back only the mailboxes' hold on Tor, so the wake log keeps it")
  func closingKeepsTheWakeLogsTor() async throws {
    let rig = Self()
    rig.links.onSessionOpen()

    await rig.links.onSessionClosed()

    #expect(rig.tor.calls.contains("release:mailboxes"))
    #expect(!rig.tor.calls.contains("stop"))
  }

  @Test("a mailbox-close the mediator refuses is asked again, and only its word ends the close")
  func closeIsRetriedUntilAnswered() async throws {
    let rig = Self()
    rig.links.onSessionOpen()
    let closing = Task { await rig.links.close(Self.did) }
    try await rig.acknowledgeAuth()
    let socket = rig.sockets.sockets[0]

    #expect(await waitUntil { socket.sent.count == 2 })
    let first = try JSONObject(parsing: socket.sent[1]).optString("id")
    socket.push(
      #"{"id":"n1","type":"\#(MediatorPlaintext.typeNack)","from":"\#(Self.mediator)","to":["\#(Self.did)"],"body":{"ids":["\#(first)"],"code":"unavailable"}}"#
    )

    #expect(await waitUntil { socket.sent.count == 3 })
    let second = try JSONObject(parsing: socket.sent[2]).optString("id")
    socket.push(rig.mediatorAck(for: second, to: Self.did))
    await closing.value
    #expect(socket.sent.count == 3)
  }

  @Test("a 4001 close before the AUTH ACK stops the redialling, any other close is dialled again")
  func supersededStopsRedialling() async throws {
    for (code, dialsAgain) in [(4001, false), (1006, true)] {
      let rig = Self()
      rig.dial()
      _ = try await rig.auth()

      rig.sockets.sockets[0].drop(code: code)

      if dialsAgain {
        #expect(
          await waitUntil {
            rig.clock.advance(by: .seconds(5))
            return rig.sockets.opened.count >= 2
          })
      } else {
        try await Task.sleep(for: .milliseconds(200))
        rig.clock.advance(by: .seconds(60))
        try await Task.sleep(for: .milliseconds(200))
        #expect(rig.sockets.opened.count == 1)
      }
    }
  }

  @Test("a 4001 close leaves a pinned link, a later wake and a poll with no dial, for good")
  func supersededIgnoresEveryReason() async throws {
    let rig = Self()
    rig.links.onSessionOpen()
    rig.links.pin(Self.did)
    _ = try await rig.auth()

    rig.sockets.sockets[0].drop(code: 4001)
    try await Task.sleep(for: .milliseconds(200))
    rig.links.wake(Self.did)
    rig.clock.advance(by: .seconds(120))
    try await Task.sleep(for: .milliseconds(200))

    #expect(rig.sockets.opened.count == 1)
  }

  @Test("every frame, either way, and every send tell the scheduler's observer which link it was")
  func reportsActivity() async throws {
    let rig = Self()
    let seen = Recorded<String>()
    rig.links.observe(RecordingActivity(seen))
    rig.dial()
    try await rig.acknowledgeAuth()
    #expect(await waitUntil { rig.links.isUp(Self.did) })
    let before = seen.values.filter { $0 == "frame:\(Self.did)" }.count

    rig.sockets.sockets[0].push(#"{"id":"x","type":"other"}"#)
    #expect(await waitUntil { seen.values.filter { $0 == "frame:\(Self.did)" }.count > before })

    // The answer never comes on this clock; only the call's start matters here
    let sending = Task {
      try? await rig.links.send(
        mailboxDid: Self.did, to: "did:peer:2.peer", envelope: #"{"id":"m-1"}"#, openNavia: false)
    }
    #expect(await waitUntil { seen.values.contains("send:\(Self.did)") })
    sending.cancel()
  }

  @Test("a DID with no row is never dialled: the send says not connected and no socket opens")
  func noRowNoDial() async throws {
    let rig = Self()
    rig.links.onSessionOpen()

    let result = try await rig.links.send(
      mailboxDid: "did:peer:2.EzNoRow", to: "did:peer:2.peer", envelope: #"{"id":"m-1"}"#,
      openNavia: false)

    #expect(result == .notConnected)
    #expect(rig.sockets.sockets.isEmpty)
  }

  @Test("a send that must not dial leaves a link that is down as it is")
  func noDialSend() async throws {
    let rig = Self()
    let seen = Recorded<String>()
    rig.links.observe(RecordingActivity(seen))
    rig.links.onSessionOpen()

    let result = try await NoMailboxDial.$active.withValue(true) {
      try await rig.links.send(
        mailboxDid: Self.did, to: "did:peer:2.peer", envelope: #"{"id":"m-1"}"#, openNavia: false)
    }

    #expect(result == .notConnected)
    #expect(!seen.values.contains("send:\(Self.did)"))
    try await Task.sleep(for: .milliseconds(100))
    #expect(rig.sockets.sockets.isEmpty)
  }

  @Test("work caused on one mailbox dials none, and writes nothing on another")
  func reachKeepsToItsMailbox() async throws {
    let rig = Self()
    let seen = Recorded<String>()
    rig.links.observe(RecordingActivity(seen))
    rig.links.onSessionOpen()

    let answers = try await MailboxReach.$current.withValue(MailboxReach(mailbox: Self.did)) {
      var answers: [AckResult] = []
      for did in [Self.did, Self.didB] {
        answers.append(
          try await rig.links.send(
            mailboxDid: did, to: "did:peer:2.peer", envelope: #"{"id":"m-1"}"#, openNavia: false))
        rig.links.wake(did)
        #expect(await rig.links.awaitUp(did, timeout: .seconds(60)) == false)
      }
      return answers
    }

    #expect(answers == [.notConnected, .notConnected])
    #expect(!seen.values.contains("send:\(Self.didB)"))
    try await Task.sleep(for: .milliseconds(100))
    #expect(rig.sockets.sockets.isEmpty)
  }

  @Test("links that waited for Tor dial a gap of their own after it, and the one on screen at once")
  func spreadAfterTor() async throws {
    let rig = Self()
    rig.tor.set(.off)
    rig.links.onSessionOpen()
    rig.links.wake(Self.did)
    rig.links.pin(Self.didB)
    #expect(await waitUntil { rig.tor.calls.contains { $0.hasPrefix("start") } })
    try await Task.sleep(for: .milliseconds(100))

    rig.tor.set(.ready)
    #expect(await waitUntil { rig.sockets.sockets.count == 1 })
    try await Task.sleep(for: .milliseconds(100))
    #expect(rig.sockets.opened.map(\.whistleDid) == [Self.didB])

    #expect(
      await waitUntil {
        rig.clock.advance(by: AppConstants.Mailbox.catchUpGapMax)
        return rig.sockets.opened.count == 2
      })
  }

  @Test("links that waited for Tor together take their gaps one after another")
  func gapsAfterTorFollow() async throws {
    let rig = Self()
    rig.tor.set(.off)
    rig.links.onSessionOpen()
    rig.links.wake(Self.did)
    rig.links.wake(Self.didB)
    #expect(await waitUntil { rig.tor.calls.contains { $0.hasPrefix("start") } })
    try await Task.sleep(for: .milliseconds(100))
    // The gap both links draw, `randomUnit` being the same for both
    let gap = AppConstants.Mailbox.catchUpGap(
      raw: -Double(AppConstants.Mailbox.catchUpGapMean.components.seconds) * 1_000 * log(0.5))

    rig.tor.set(.ready)
    try await Task.sleep(for: .milliseconds(100))
    rig.clock.advance(by: gap)

    #expect(await waitUntil { rig.sockets.opened.count == 1 })
    try await Task.sleep(for: .milliseconds(100))
    #expect(rig.sockets.opened.count == 1)
    rig.clock.advance(by: gap)
    #expect(await waitUntil { rig.sockets.opened.count == 2 })
  }

  @Test("below Maximum a link that waited for Tor dials at once, and a late dial is not dropped")
  func belowMaximumAfterTor() async throws {
    let rig = Self(maximum: false)
    rig.tor.set(.off)
    rig.links.onSessionOpen()
    rig.links.wake(Self.did)
    rig.links.wake(Self.didB)
    rig.links.giveUp(Self.didB)
    #expect(await waitUntil { rig.tor.calls.contains { $0.hasPrefix("start") } })
    try await Task.sleep(for: .milliseconds(100))

    rig.tor.set(.ready)

    // The clock stands, so a gap of their own would hold both back
    #expect(await waitUntil { rig.sockets.opened.count == 2 })
  }

  @Test("below Maximum, work caused elsewhere brings a mailbox up as before")
  func belowMaximumNoReach() async {
    let rig = Self(maximum: false)
    rig.links.onSessionOpen()

    MailboxReach.$current.withValue(MailboxReach(mailbox: nil)) { rig.links.wake(Self.did) }

    #expect(await waitUntil { rig.sockets.sockets.count == 1 })
  }

  @Test("work caused on one mailbox writes nothing on another that is up")
  func reachWritesNothingOnAnotherLinkThatIsUp() async throws {
    let rig = Self()
    rig.links.onSessionOpen()
    rig.links.wake(Self.did)
    try await rig.acknowledgeAuth()
    #expect(await rig.links.awaitUp(Self.did, timeout: .seconds(60)))
    rig.links.wake(Self.didB)
    try await rig.acknowledgeAuth(at: 1)
    #expect(await rig.links.awaitUp(Self.didB, timeout: .seconds(60)))

    try await MailboxReach.$current.withValue(MailboxReach(mailbox: Self.did)) {
      #expect(
        try await rig.links.send(
          mailboxDid: Self.didB, to: "did:peer:2.peer", envelope: #"{"id":"m-1"}"#, openNavia: false
        )
          == .notConnected)
      let reply = try await rig.links.request(
        whistleDid: Self.didB, type: MediatorPlaintext.typeCallAuth, requires: [],
        members: JSONObject(), id: nil, timeout: .seconds(60))
      #expect(reply.result == .notSent(.notConnected))
      #expect(
        try await rig.links.sendUnconfirmed(
          mailboxDid: Self.didB, to: "did:peer:2.peer", envelope: #"{"id":"m-2"}"#, openNavia: false
        )
          == false)
    }

    try await Task.sleep(for: .milliseconds(100))
    // Its AUTH and nothing after it
    #expect(rig.sockets.sockets[1].sent.count == 1)
  }

  @Test("an act on several chats writes each mailbox after a gap, or when the person opens it")
  func actsAreSpread() async throws {
    let rig = Self()
    rig.links.onSessionOpen()
    rig.links.wake(Self.did)
    try await rig.acknowledgeAuth()
    #expect(await rig.links.awaitUp(Self.did, timeout: .seconds(60)))
    rig.links.wake(Self.didB)
    try await rig.acknowledgeAuth(at: 1)
    #expect(await rig.links.awaitUp(Self.didB, timeout: .seconds(60)))
    let linkUps = { rig.registry.linkedUp.filter { $0 == Self.didB }.count }
    #expect(await waitUntil { linkUps() == 1 })

    rig.links.spread([Self.did, Self.didB])

    #expect(
      try await rig.links.send(
        mailboxDid: Self.didB, to: "did:peer:2.peer", envelope: #"{"id":"m-1"}"#, openNavia: false)
        == .notConnected)
    try await Task.sleep(for: .milliseconds(100))
    #expect(rig.sockets.sockets[1].sent.count == 1)
    // Its turn: what it owes is sent as at a link-up
    #expect(
      await waitUntil {
        rig.clock.advance(by: AppConstants.Mailbox.catchUpGapMax)
        return linkUps() == 2
      })

    rig.links.spread([Self.did, Self.didB])
    rig.links.pin(Self.didB)

    #expect(await waitUntil { linkUps() == 3 })
    rig.links.unpin(Self.didB)
  }

  @Test("beside a chat of the main account the first mailbox waits a gap too")
  func besideMainEveryMailboxWaits() async throws {
    let rig = Self()
    rig.links.onSessionOpen()

    rig.links.spread([Self.did], besideMain: true)
    rig.links.wake(Self.did)
    try await Task.sleep(for: .milliseconds(100))
    #expect(rig.sockets.sockets.isEmpty)

    #expect(
      await waitUntil {
        rig.clock.advance(by: AppConstants.Mailbox.catchUpGapMax)
        return rig.sockets.opened.map(\.whistleDid) == [Self.did]
      })
  }

  @Test("turns that waited through a suspension do not run together")
  func turnsRunOneAfterAnother() async throws {
    let rig = Self()
    rig.links.onSessionOpen()
    let slept = rig.clock.deadlines.count
    rig.links.spread(["did:peer:2.EzFirst", Self.did, Self.didB])
    rig.links.wake(Self.did)
    rig.links.wake(Self.didB)
    #expect(await waitUntil { rig.clock.deadlines.count > slept })

    // As a return from a suspension longer than every gap
    rig.clock.advance(by: AppConstants.Mailbox.catchUpGapMax * 10)
    try await Task.sleep(for: .milliseconds(100))
    #expect(rig.sockets.opened.map(\.whistleDid) == [Self.did])

    #expect(
      await waitUntil {
        rig.clock.advance(by: AppConstants.Mailbox.catchUpGapMax)
        return rig.sockets.opened.map(\.whistleDid) == [Self.did, Self.didB]
      })
  }

  @Test("at its turn a mailbox that is down is dialled only for what was held back")
  func turnDialsOnlyWhatOwes() async throws {
    let rig = Self()
    rig.links.onSessionOpen()
    for owes in [false, true] {
      let slept = rig.clock.deadlines.count
      rig.links.spread([Self.did, Self.didB])
      if owes { rig.links.wake(Self.didB) }
      #expect(await waitUntil { rig.clock.deadlines.count > slept })
      #expect(rig.sockets.sockets.isEmpty)
      rig.clock.advance(by: AppConstants.Mailbox.catchUpGapMax)
      try await Task.sleep(for: .milliseconds(100))
      #expect(rig.sockets.opened.map(\.whistleDid) == (owes ? [Self.didB] : []))
    }
  }

  @Test("work caused on a mailbox writes on its own link while that link is up")
  func reachWritesOnItsOwnLink() async throws {
    let rig = Self()
    rig.links.onSessionOpen()
    rig.links.wake(Self.did)
    try await rig.acknowledgeAuth()
    #expect(await rig.links.awaitUp(Self.did, timeout: .seconds(60)))

    let sending = Task {
      try await MailboxReach.$current.withValue(MailboxReach(mailbox: Self.did)) {
        try await rig.links.send(
          mailboxDid: Self.did, to: "did:peer:2.peer", envelope: #"{"id":"m-1"}"#, openNavia: false)
      }
    }
    #expect(await waitUntil { rig.sockets.sockets[0].sent.count == 2 })
    rig.sockets.sockets[0].push(rig.mediatorAck(for: "m-1", to: Self.did))

    #expect(try await sending.value == .acked)
  }

  @Test("going to the background suspends each link after a jitter of its own, up to 3 seconds")
  func backgroundIsJittered() async throws {
    let rig = Self()
    rig.dial()
    try await rig.acknowledgeAuth()
    let socket = rig.sockets.sockets[0]
    #expect(await waitUntil { rig.links.isUp(Self.did) })

    rig.visibility.background()
    #expect(await waitUntil { rig.clock.deadlines.contains(.at(.milliseconds(1_500))) })
    #expect(!socket.isEnded)

    // The foreground's jitter shares the deadline; the background's is set once the writes are out,
    // so the clock moves on until it is
    #expect(
      await waitUntil {
        rig.clock.advance(by: .seconds(1))
        return socket.isEnded
      })
  }

  @Test("going to the background suspends every link but the one a call is engaged on")
  func backgroundSparesTheCallLink() async throws {
    let rig = Self()
    rig.dial()
    try await rig.acknowledgeAuth()
    rig.links.holdForCall(Self.did)
    rig.links.wake(Self.didB)
    #expect(await waitUntil { rig.sockets.sockets.count == 2 })
    let call = rig.sockets.sockets[0]
    let other = rig.sockets.sockets[1]

    rig.visibility.background()

    #expect(
      await waitUntil {
        rig.clock.advance(by: .seconds(1))
        return other.isEnded
      })
    #expect(!call.isEnded)

    rig.links.releaseForCall(Self.did)
    #expect(!rig.links.isHeldForCall(Self.did))
  }

  // MARK: Sends

  @Test("sendVia brings the mailbox's own link up and writes the frame on it")
  func sendViaUsesTheMailboxSocket() async throws {
    let rig = Self()
    rig.links.onSessionOpen()

    let sending = Task {
      try await rig.links.sendVia(
        mailboxDid: Self.did, to: "did:peer:2.peer", envelope: #"{"id":"m-1"}"#)
    }
    try await rig.acknowledgeAuth()
    #expect(await waitUntil { rig.sockets.sockets[0].sent.count == 2 })
    let routed = try JSONObject(parsing: rig.sockets.sockets[0].sent[1])
    #expect(routed.optString("id") == "m-1")
    rig.sockets.sockets[0].push(rig.mediatorAck(for: "m-1", to: Self.did))

    #expect(try await sending.value == .acked)
    #expect(rig.sockets.opened.map(\.whistleDid) == [Self.did])
  }

  @Test(
    "a send refused for payment says so only when the wallet is empty",
    arguments: [
      (PayFundResult.noToken, AckResult.nacked(code: .paymentRequired, retryAfterSeconds: nil)),
      (.unavailable, .nacked(code: .unavailable, retryAfterSeconds: nil)),
      (.funded, .unpaidAgain),
    ])
  func refusedForPayment(funded: PayFundResult, answer: AckResult) async throws {
    let rig = Self(funding: FixedFunding(result: funded))
    rig.dial()
    try await rig.acknowledgeAuth()
    #expect(await rig.links.awaitUp(Self.did, timeout: .seconds(60)))
    let socket = rig.sockets.sockets[0]

    let sending = Task {
      try await rig.links.send(
        mailboxDid: Self.did, to: "did:peer:2.peer", envelope: #"{"id":"m-1"}"#, openNavia: false)
    }
    for frame in 2...(funded == .funded ? 3 : 2) {
      #expect(await waitUntil { socket.sent.count == frame })
      socket.push(rig.mediatorNack(for: "m-1", to: Self.did, code: .paymentRequired))
    }

    #expect(try await sending.value == answer)
  }

  @Test("a mailbox's send to a DID the mediator calls closed hands that DID over")
  func sendToAClosedDid() async throws {
    let handed = Recorded<String>()
    let rig = Self(closedDestination: { handed.append($0) })
    rig.dial()
    try await rig.acknowledgeAuth()
    #expect(await rig.links.awaitUp(Self.did, timeout: .seconds(60)))
    let socket = rig.sockets.sockets[0]

    let sending = Task {
      try await rig.links.send(
        mailboxDid: Self.did, to: "did:peer:2.peer", envelope: #"{"id":"m-1"}"#, openNavia: false)
    }
    #expect(await waitUntil { socket.sent.count == 2 })
    socket.push(rig.mediatorNack(for: "m-1", to: Self.did, code: .gone, closed: true))

    #expect(try await sending.value == .nacked(code: .gone, retryAfterSeconds: nil))
    #expect(handed.values == ["did:peer:2.peer"])
  }

  // MARK: Support

  private struct FixedFunding: PayFunding {
    let result: PayFundResult

    func fund(required: [PayMark], optional: [PayMark]) async -> PayFundResult { result }
  }

  func mediatorNack(for id: String, to did: String, code: NackCode, closed: Bool = false) -> String
  {
    let mark = closed ? #","closed":true"# : ""
    return
      #"{"id":"nack-\#(id)","type":"\#(MediatorPlaintext.typeNack)","from":"\#(Self.mediator)","to":["\#(did)"],"body":{"ids":["\#(id)"],"code":"\#(code.rawValue)"\#(mark)}}"#
  }

  struct RecordingActivity: MailboxLinkActivity {
    let seen: Recorded<String>

    init(_ seen: Recorded<String>) { self.seen = seen }

    func frame(_ mailboxDid: String) { seen.append("frame:\(mailboxDid)") }

    func sending(_ mailboxDid: String) { seen.append("send:\(mailboxDid)") }
  }

  func mediatorAck(for id: String, to did: String, features: String = "") -> String {
    #"{"id":"ack-\#(id)","type":"\#(MediatorPlaintext.typeAck)","from":"\#(Self.mediator)","to":["\#(did)"],"body":{"ids":["\#(id)"],"session":{"nonce":"session-nonce-1","features":[\#(features)]}}}"#
  }

  /// Answers the AUTH of the socket at `index`, the first one by default, with the mediator's ACK.
  func acknowledgeAuth(at index: Int = 0, features: String = "") async throws {
    #expect(
      await waitUntil { sockets.sockets.count > index && sockets.sockets[index].sent.count == 1 })
    let auth = try JSONObject(parsing: try #require(sockets.sockets[index].sent.first))
    sockets.sockets[index].push(
      mediatorAck(for: auth.optString("id"), to: auth.optString("from"), features: features))
  }
}
