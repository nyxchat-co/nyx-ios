import Foundation
import NyxDomain
import NyxFoundation
import NyxProtocol
import NyxTestSupport
import Testing
import os

@testable import NyxNetwork

/// The advertise writer's attributes (`docs/protocols/push.md`, "Advertise attributes and hints";
/// `docs/protocols/whistles.md`, "Transport: one socket over Tor per whistle"): the live frame
/// every advertise is, the attributes it carries on a `push/1` connection, the privacy level's
/// push, NACKs, and the one serialised writer per DID. Ported from nyx-android's
/// `MediatorAuthAdvertiserAttributesTest`.
///
/// The control plane is real (`ControlCorrelator`, `MediatorControlClient`) over a fake socket and
/// Navia, so the plaintext checked is the one the mediator would receive, and its wait runs on a
/// `TestClock`. The attributes come from a fake reader; its own rules are
/// `ReceiveDidAttributesReaderTests`'.
@Suite(.timeLimit(.minutes(1)))
struct MediatorAuthAdvertiserAttributesTests {
  static let did = "did:peer:2.Ez6LSadvertisedDid"
  static let otherDID = "did:peer:2.Ez6LSotherDid"
  static let mediatorDID = "did:peer:2.EzMediatorDid"
  static let nonce = "nxOV5L-Q5IU1RQVVwZqaVg"
  static let connectionID = 7
  static let authType = "https://didcomm.org/navia/1.0/auth"
  static let controlPacked = FakeFramePacker.packed

  let packer = FakeFramePacker()
  let writer = FakeConnectionWriter()
  let reader = FakeAttributesReader()
  let setting = FakePushAllowance()
  let correlator = ControlCorrelator()
  let clock = TestClock()
  let sink = RecordingLogSink()
  let controlClient: MediatorControlClient

  init() {
    controlClient = MediatorControlClient(
      correlator: correlator, writer: { [writer] in writer }, packer: packer,
      mediatorDidRepository: FakeMediatorDidRepository(),
      lockDeadlineCheck: FakeLockDeadlineCheck(),
      mediatorDID: Self.mediatorDID, clock: clock, newID: WireLimits.newID,
      log: sink.log(.websocket))
    ackEveryFrame(on: Self.connectionID)
  }

  private func advertiser(
    ringAuthority: any CallRingAuthority = FakeCallRingAuthority(),
    pushAllowed: (@Sendable () -> Bool?)? = nil
  ) -> MediatorAuthAdvertiser {
    MediatorAuthAdvertiser(
      controlClient: controlClient, ringAuthority: ringAuthority,
      attributes: { [reader] in reader },
      pushAllowed: pushAllowed ?? setting.read, log: sink.log(.websocket))
  }

  private func connected(_ features: Set<MediatorFeature>, id: Int = connectionID) {
    correlator.onAuthenticated(
      connectionID: id, session: MediatorSession(nonce: Self.nonce, features: features))
  }

  /// The mediator answers each control frame as it is written: an ACK on `connectionID`.
  private func ackEveryFrame(on connectionID: Int) {
    writer.answer { [packer, correlator] _ in
      correlator.onAck(connectionID: connectionID, ids: [packer.lastID])
      return true
    }
  }

  /// The mediator answers each control frame as it is written with a NACK of `code`.
  private func nackEveryFrame(_ code: NackCode, retryAfterSeconds: Int64?) {
    writer.answer { [packer, correlator] _ in
      correlator.onNack(
        connectionID: Self.connectionID, ids: [packer.lastID], code: code,
        retryAfterSeconds: retryAfterSeconds)
      return true
    }
  }

  /// The mediator takes each control frame and answers none.
  private func answerNothing() {
    writer.answer(nil)
  }

  /// The control plaintexts handed to Navia, in order.
  private var controlFrames: [JSONObject] { packer.plaintexts }

  // MARK: No feature: the binding alone

  @Test("with no feature listed, every advertise is a live frame with the session and nothing else")
  func noFeatureIsTheBindingAlone() async throws {
    let requests: [AdvertiseRequest] = [
      .opening(.chat), .listed(.invite), .listed(.conversation),
    ]
    let advertiser = advertiser()
    for features in [Set<MediatorFeature>(), [.iceServers, .blob]] {
      connected(features)
      for request in requests {
        let before = controlFrames.count

        let result = try await advertiser.advertise(Self.did, request: request)

        #expect(result.value != nil)
        #expect(controlFrames.count == before + 1)
        let call = try #require(packer.calls.last)
        #expect(call.from == Self.did && call.to == Self.mediatorDID && !call.openNavia)
        let frame = try #require(controlFrames.last)
        #expect(frame.optString("type") == Self.authType)
        #expect(frame.optString("from") == Self.did)
        #expect(frame.optJSONArray("to")?.optString(0) == Self.mediatorDID)
        // The nonce binds it to this connection; no attribute rides on it
        #expect(body(of: frame) == ["session": .string(Self.nonce)])
      }
    }
    #expect(reader.reads.isEmpty)
  }

  @Test("with no session at all, an advertise is refused before anything is packed")
  func noSessionIsRefused() async throws {
    correlator.onAuthenticated(connectionID: Self.connectionID, session: nil)

    let result = try await advertiser().advertise(Self.did, request: .opening(.connection))

    #expect(result.value == nil)
    #expect(packer.calls.isEmpty)
    #expect(writer.writes.isEmpty)
  }

  @Test("with no feature listed, a change sends nothing")
  func noFeatureChangeSendsNothing() async throws {
    connected([])

    let result = try await advertiser().advertise(Self.did, request: .changed)

    #expect(result.value != nil)
    #expect(packer.calls.isEmpty)
    #expect(reader.reads.isEmpty)
  }

  // MARK: push/1: a control frame

  @Test(
    """
    on a push connection an advertise is a control frame from the advertised DID with session, \
    class and wake
    """)
  func pushAdvertiseIsAControlFrame() async throws {
    connected([.push])
    reader.answer { read in
      read == .init(did: Self.did, request: .opening(.connection))
        ? AdvertiseAttrs.of(.connection) : nil
    }

    let result = try await advertiser().advertise(Self.did, request: .opening(.connection))

    #expect(result.value != nil)
    let pack = try #require(packer.calls.first)
    #expect(packer.calls.count == 1)
    #expect(pack.from == Self.did && pack.to == Self.mediatorDID && !pack.openNavia)
    #expect(
      writer.writes == [.init(connectionID: Self.connectionID, frame: Self.controlPacked)])
    let frame = try #require(controlFrames.first)
    #expect(frame.optString("type") == Self.authType)
    #expect(frame.optString("from") == Self.did)
    #expect(
      body(of: frame) == [
        "session": .string(Self.nonce), "class": "connection", "wake": ["message"],
      ])
  }

  @Test("an advertise reads its attributes when it is written, for the request it was given")
  func readsTheAttributesForItsRequest() async throws {
    connected([.push])

    _ = try await advertiser().advertise(Self.did, request: .listed(.invite))

    #expect(reader.reads == [.init(did: Self.did, request: .listed(.invite))])
  }

  @Test("a muted DID is advertised with its class and an empty wake")
  func mutedDidHasAnEmptyWake() async throws {
    connected([.push])
    reader.answer(with: .of(.chat, muted: true))

    _ = try await advertiser().advertise(Self.did, request: .changed)

    #expect(controlFrames.count == 1)
    #expect(
      body(of: controlFrames[0]) == ["session": .string(Self.nonce), "class": "chat", "wake": []])
  }

  @Test("the closing advertise carries an empty wake and no class")
  func closingAdvertise() async throws {
    connected([.push])
    reader.answer(with: .closing)

    _ = try await advertiser().advertise(Self.did, request: .changed)

    #expect(controlFrames.count == 1)
    #expect(body(of: controlFrames[0]) == ["session": .string(Self.nonce), "wake": []])
  }

  @Test("at a level without push every wake is empty and the class stays")
  func noPushEmptiesEveryWake() async throws {
    connected([.push])
    setting.allowed = false
    let advertiser = advertiser()
    for didClass in DidClass.allCases {
      reader.answer(with: .of(didClass))

      _ = try await advertiser.advertise(Self.did, request: .opening(didClass))

      let frame = try #require(controlFrames.last)
      #expect(
        body(of: frame)
          == ["session": .string(Self.nonce), "class": .string(didClass.rawValue), "wake": []])
    }
    #expect(controlFrames.count == DidClass.allCases.count)
  }

  @Test("while the level has not been read a change sends nothing and an opening says no push")
  func unresolvedLevelAdvertisesNoPush() async throws {
    connected([.push])
    reader.answer(with: .of(.connection))
    let advertiser = advertiser(pushAllowed: { nil })

    _ = try await advertiser.advertise(Self.did, request: .changed)
    #expect(controlFrames.isEmpty)

    _ = try await advertiser.advertise(Self.did, request: .opening(.connection))
    let frame = try #require(controlFrames.first)
    #expect(
      body(of: frame)
        == ["session": .string(Self.nonce), "class": "connection", "wake": []])
  }

  @Test("with call listed and no push an advertise carries the session and call: false")
  func callWithoutPushCarriesOnlyTheCallMembers() async throws {
    connected([.call])

    _ = try await advertiser().advertise(Self.did, request: .opening(.chat))

    let frame = try #require(controlFrames.first)
    #expect(controlFrames.count == 1)
    #expect(body(of: frame) == ["session": .string(Self.nonce), "call": false])
  }

  @Test("a DID with no call peer advertises call: false, with no call_auth and no ring")
  func notCallableAdvertisesNoCall() async throws {
    connected([.push, .call, .iceServers])
    reader.answer(with: .of(.chat))

    _ = try await advertiser().advertise(Self.did, request: .listed(.conversation))

    let frame = try #require(controlFrames.first)
    #expect(controlFrames.count == 1)
    #expect(
      body(of: frame) == [
        "session": .string(Self.nonce), "class": "chat", "call": false, "wake": ["message"],
      ])
  }

  @Test(
    "a callable DID on a call connection advertises call: true, its verifier as call_auth and ring, at every level"
  )
  func callableAdvertisesTheCall() async throws {
    connected([.push, .call])
    reader.answer(with: .of(.chat).callable(peer: "did:peer:2.Ez6LSpeer"))

    _ = try await advertiser().advertise(Self.did, request: .listed(.conversation))

    let frame = try #require(controlFrames.first)
    #expect(
      body(of: frame) == [
        "session": .string(Self.nonce), "class": "chat", "call": true,
        "call_auth": .string(Base64Url.encode(FakeCallRingAuthority.verifier)),
        "wake": ["message", "ring"],
      ])
    #expect(!(frame.serialized() ?? "").contains("did:peer:2.Ez6LSpeer"))
  }

  @Test("a callable DID whose Navia is closed fails the advertise and sends nothing")
  func closedNaviaSendsNothing() async throws {
    connected([.push, .call])
    reader.answer(with: .of(.chat).callable(peer: "did:peer:2.Ez6LSpeer"))

    let result = try await advertiser(ringAuthority: FakeCallRingAuthority(verifier: nil))
      .advertise(Self.did, request: .listed(.conversation))

    #expect(result.value == nil)
    #expect(controlFrames.isEmpty)
  }

  @Test("a DID with nothing left to say is not advertised")
  func nothingLeftToSay() async throws {
    connected([.push])
    reader.answer(with: nil)

    let result = try await advertiser().advertise(Self.did, request: .listed(.conversation))

    #expect(result.value != nil)
    #expect(packer.calls.isEmpty)
  }

  @Test("an advertise with attributes waits the 30 s AUTH budget for its answer")
  func waitsTheAuthBudget() async throws {
    connected([.push])
    answerNothing()
    let advertiser = advertiser()
    let finished = OSAllocatedUnfairLock(initialState: false)

    let pending = Task {
      let result = try await advertiser.advertise(Self.did, request: .changed)
      finished.withLock { $0 = true }
      return result
    }
    try #require(await clock.waitForSleepers(1))
    clock.advance(by: AppConstants.Mediator.authAckTimeout - .milliseconds(1))
    await Task.yield()
    #expect(clock.sleeperCount == 1)
    #expect(!finished.withLock { $0 })

    clock.advance(by: .milliseconds(2))
    guard case .error(let error) = try await pending.value else {
      Issue.record("An unanswered advertise is an error")
      return
    }
    #expect(error.message == "Timeout waiting for server ACK")
  }

  // MARK: NACKs

  @Test("a NACKed advertise is an error and is not sent again by the writer")
  func nackedAdvertiseIsNotSentAgain() async throws {
    connected([.push])
    nackEveryFrame(.invalid, retryAfterSeconds: nil)

    let result = try await advertiser().advertise(Self.did, request: .listed(.conversation))

    guard case .error(let error) = result else {
      Issue.record("A NACKed advertise is an error")
      return
    }
    #expect(error.message == "Advertise refused: invalid")
    #expect(controlFrames.count == 1)
  }

  @Test(
    """
    after rate_limited the pass and changes wait for a later connection, and a new DID still goes \
    out
    """)
  func rateLimitedHoldsTheConnection() async throws {
    connected([.push])
    let advertiser = advertiser()
    nackEveryFrame(.rateLimited, retryAfterSeconds: 600)
    #expect(
      try await advertiser.advertise(Self.did, request: .listed(.conversation)).value == nil)
    ackEveryFrame(on: Self.connectionID)

    // When, on the same connection
    let listed = try await advertiser.advertise(Self.otherDID, request: .listed(.conversation))
    let changed = try await advertiser.advertise(Self.otherDID, request: .changed)
    let opening = try await advertiser.advertise(Self.otherDID, request: .opening(.connection))

    // Then only the new DID, which needs its binding now, was written
    #expect(listed.value == nil)
    #expect(changed.value == nil)
    #expect(opening.value != nil)
    #expect(controlFrames.count == 2)

    // ...and the next connection advertises again
    connected([.push], id: Self.connectionID + 1)
    ackEveryFrame(on: Self.connectionID + 1)
    #expect(
      try await advertiser.advertise(Self.otherDID, request: .listed(.conversation)).value != nil)
    #expect(controlFrames.count == 3)
  }

  @Test(
    "unavailable with retry_after_s waits for a later connection, unavailable without it does not"
  )
  func unavailableHoldsOnlyWithRetryAfter() async throws {
    connected([.push])
    let advertiser = advertiser()
    nackEveryFrame(.unavailable, retryAfterSeconds: nil)
    _ = try await advertiser.advertise(Self.did, request: .changed)
    ackEveryFrame(on: Self.connectionID)
    #expect(try await advertiser.advertise(Self.did, request: .changed).value != nil)

    nackEveryFrame(.unavailable, retryAfterSeconds: 30)
    _ = try await advertiser.advertise(Self.did, request: .changed)
    ackEveryFrame(on: Self.connectionID)
    #expect(try await advertiser.advertise(Self.did, request: .changed).value == nil)
    #expect(controlFrames.count == 3)
  }

  // MARK: One writer per DID

  @Test("two changes of one DID go out one after the other, the later reading the newer state")
  func twoChangesOfOneDidAreSerialised() async throws {
    connected([.push])
    answerNothing()
    let advertiser = advertiser()
    reader.answer(with: .of(.chat))

    // Given a first advertise written and waiting for its ACK
    let first = Task { try await advertiser.advertise(Self.did, request: .changed) }
    #expect(await waitUntil { writer.writes.count == 1 })
    #expect(controlFrames.count == 1)

    // When the conversation is muted and its change asks for an advertise
    reader.answer(with: .of(.chat, muted: true))
    let second = Task { try await advertiser.advertise(Self.did, request: .changed) }
    #expect(await waitUntil { advertiser.waiterCount(for: Self.did) == 1 })

    // Then the second waits for the first, and reads the state only once its turn comes
    #expect(controlFrames.count == 1)
    #expect(reader.reads.count == 1)

    correlator.onAck(connectionID: Self.connectionID, ids: [controlFrames[0].optString("id")])
    #expect(try await first.value.value != nil)
    #expect(await waitUntil { writer.writes.count == 2 })
    #expect(body(of: controlFrames[1])["wake"] == [])

    correlator.onAck(connectionID: Self.connectionID, ids: [controlFrames[1].optString("id")])
    #expect(try await second.value.value != nil)
  }

  @Test("advertises of different DIDs do not wait for each other")
  func differentDidsRunSideBySide() async throws {
    connected([.push])
    answerNothing()
    let advertiser = advertiser()

    let first = Task { try await advertiser.advertise(Self.did, request: .changed) }
    let second = Task { try await advertiser.advertise(Self.otherDID, request: .changed) }
    #expect(await waitUntil { writer.writes.count == 2 })

    // They begin side by side, so in either order
    #expect(Set(controlFrames.map { $0.optString("from") }) == [Self.did, Self.otherDID])
    correlator.onAck(connectionID: Self.connectionID, ids: controlFrames.map { $0.optString("id") })
    #expect(try await first.value.value != nil)
    #expect(try await second.value.value != nil)
  }

  @Test(
    "a change asked for in the background returns at once and is advertised on the writer's scope"
  )
  func advertiseLaterReturnsAtOnce() async throws {
    connected([.push])
    let reading = TestGate()
    reader.answer { _ in
      try await reading.wait()
      return .of(.chat)
    }
    let advertiser = advertiser()

    advertiser.advertiseLater(Self.did)
    #expect(controlFrames.isEmpty)
    reading.open()
    #expect(await waitUntil { writer.writes.count == 1 })

    #expect(reader.reads == [.init(did: Self.did, request: .changed)])
    #expect(controlFrames.first?.optString("from") == Self.did)
  }

  // MARK: Not on Android

  @Test("should report a database error and send nothing when the attributes cannot be read")
  func unreadableAttributesAreADatabaseError() async throws {
    connected([.push])
    reader.answer { _ in throw TestFailure("SELECT * FROM conversations WHERE \(Self.did)") }

    let result = try await advertiser().advertise(Self.did, request: .changed)

    guard case .error(let error) = result else {
      Issue.record("Unreadable attributes are an error")
      return
    }
    #expect(error.kind == .databaseError)
    #expect(error.message == "Could not read the advertise attributes")
    #expect(packer.calls.isEmpty)
    #expect(
      sink.messages(at: .warning) == [
        "Could not read the attributes of a DID to advertise (TestFailure)"
      ])
  }

  @Test("should rethrow a cancellation while the attributes are read")
  func rethrowsCancellationWhileReading() async throws {
    connected([.push])
    reader.answer { _ in throw CancellationError() }

    await #expect(throws: CancellationError.self) {
      try await advertiser().advertise(Self.did, request: .changed)
    }
    #expect(packer.calls.isEmpty)
  }

  @Test("should rethrow the cancellation of an advertise waiting for its DID's turn")
  func rethrowsCancellationWhileWaitingItsTurn() async throws {
    connected([.push])
    answerNothing()
    let advertiser = advertiser()
    let first = Task { try await advertiser.advertise(Self.did, request: .changed) }
    #expect(await waitUntil { writer.writes.count == 1 })
    let second = Task { try await advertiser.advertise(Self.did, request: .changed) }
    #expect(await waitUntil { advertiser.waiterCount(for: Self.did) == 1 })

    second.cancel()

    await #expect(throws: CancellationError.self) { try await second.value }
    #expect(reader.reads.count == 1)
    correlator.onAck(connectionID: Self.connectionID, ids: [controlFrames[0].optString("id")])
    #expect(try await first.value.value != nil)
  }

  @Test("should advertise in the background nothing for a blank DID")
  func advertisesNothingLaterForABlankDid() async throws {
    connected([.push])
    let advertiser = advertiser()

    // When a blank DID and then a real one are advertised in the background
    advertiser.advertiseLater(" \t")
    advertiser.advertiseLater(Self.did)
    #expect(await waitUntil { writer.writes.count == 1 })

    // Then only the real one was read and written; the blank one started no task to read it
    #expect(reader.reads == [.init(did: Self.did, request: .changed)])
    #expect(controlFrames.map { $0.optString("from") } == [Self.did])
  }

  @Test("should log a refusal by its wire code, without the DID")
  func logsARefusalWithoutTheDid() async throws {
    connected([.push])
    nackEveryFrame(.rateLimited, retryAfterSeconds: 600)
    let advertiser = advertiser()

    _ = try await advertiser.advertise(Self.did, request: .listed(.conversation))
    _ = try await advertiser.advertise(Self.did, request: .changed)

    #expect(sink.messages(at: .warning) == ["The mediator refused an advertise (rate_limited)"])
    #expect(
      sink.messages(at: .debug).contains(
        "Advertise held until a later connection, as the mediator asked"))
    #expect(!sink.messages.contains { $0.contains(Self.did) })
  }
}
