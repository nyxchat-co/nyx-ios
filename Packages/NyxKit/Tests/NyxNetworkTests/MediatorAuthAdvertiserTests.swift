import Foundation
import NyxDomain
import NyxFoundation
import NyxProtocol
import NyxTestSupport
import Testing
import os

@testable import NyxNetwork

/// `MediatorAuthAdvertiser`, the single owner of the per-DID advertise
/// (`docs/protocols/whistles.md`, "Transport: one socket over Tor per whistle") that the invite and
/// whistle flows share: ported from nyx-android's `MediatorAuthAdvertiserTest`.
///
/// Three contracts are pinned here:
///  1. The advertise is a live frame: the AUTH plaintext is packed direct from the advertised DID
///     to the mediator, with `to` as a JSON array and `body.session` set to the connection's
///     nonce, under a fresh id, and written on that connection only. Its attributes are
///     `MediatorAuthAdvertiserAttributesTests`'.
///  2. The wait defaults to the 30 s AUTH ACK timeout, the same budget the connection AUTH uses.
///  3. Every outcome maps to a typed `AppResult`, and cancellation propagates.
///
/// The control plane is real (`ControlCorrelator`, `MediatorControlClient`) over a fake socket and
/// Navia, and its waits run on a `TestClock`.
@Suite(.timeLimit(.minutes(1)))
struct MediatorAuthAdvertiserTests {
  static let did = "did:peer:2.Ez6LSbysY2xFMRpGMhb7tFTLMpeuPRaqaWM8ecxnYuo1Ubg2M"
  static let mediatorDID = "did:peer:2.EzMediatorDid"
  static let nonce = "nxOV5L-Q5IU1RQVVwZqaVg"
  static let connectionID = 7
  static let explicitTimeout = Duration.milliseconds(1_234)

  let packer = FakeFramePacker()
  let writer = FakeConnectionWriter()
  let correlator = ControlCorrelator()
  let clock = TestClock()
  let sink = RecordingLogSink()

  /// A writer over the control plane, with a mediator that ACKs every frame as it is written.
  private func advertiser() -> MediatorAuthAdvertiser {
    MediatorAuthAdvertiser(
      controlClient: MediatorControlClient(
        correlator: correlator, writer: { [writer] in writer }, packer: packer,
        mediatorDidRepository: FakeMediatorDidRepository(),
        lockDeadlineCheck: FakeLockDeadlineCheck(), mediatorDID: Self.mediatorDID,
        clock: clock, newID: WireLimits.newID, log: sink.log(.websocket)),
      ringAuthority: FakeCallRingAuthority(),
      attributes: { FakeAttributesReader() },
      pushAllowed: { true },
      log: sink.log(.websocket))
  }

  @Test("a linked device advertises the DID it speaks as, whatever DID a caller names")
  func advertisesTheDeviceDid() async throws {
    connected()
    ackEveryFrame()
    let advertiser = MediatorAuthAdvertiser(
      controlClient: MediatorControlClient(
        correlator: correlator, writer: { [writer] in writer }, packer: packer,
        mediatorDidRepository: FakeMediatorDidRepository(),
        lockDeadlineCheck: FakeLockDeadlineCheck(), mediatorDID: Self.mediatorDID,
        clock: clock, newID: WireLimits.newID, log: sink.log(.websocket)),
      ringAuthority: FakeCallRingAuthority(),
      attributes: { FakeAttributesReader() },
      pushAllowed: { true },
      log: sink.log(.websocket),
      speakingAs: { $0 == Self.did ? "did:peer:2.EzTablet" : $0 })

    _ = try await advertiser.advertise(Self.did, request: opening)

    #expect(packer.calls.map(\.from) == ["did:peer:2.EzTablet"])
  }

  /// An authenticated connection whose session lists no feature.
  private func connected() {
    correlator.onAuthenticated(
      connectionID: Self.connectionID,
      session: MediatorSession(nonce: Self.nonce, features: []))
  }

  /// The mediator ACKs each frame as it is written.
  private func ackEveryFrame() {
    writer.answer { [packer, correlator] _ in
      correlator.onAck(connectionID: Self.connectionID, ids: [packer.lastID])
      return true
    }
  }

  private let opening = AdvertiseRequest.opening(.connection)

  // MARK: AUTH shape

  @Test("should pack an AUTH from the advertised DID to the mediator, with the connection's nonce")
  func packsAnAuthFromTheAdvertisedDid() async throws {
    // Given
    connected()
    ackEveryFrame()

    // When
    _ = try await advertiser().advertise(Self.did, request: opening)

    // Then
    let call = try #require(packer.calls.first)
    #expect(packer.calls.count == 1)
    #expect(call.from == Self.did && call.to == Self.mediatorDID)
    let message = try #require(packer.plaintexts.first)
    #expect(message.optString("type") == "https://didcomm.org/navia/1.0/auth")
    #expect(message.optString("from") == Self.did)
    #expect(message.optJSONObject("body")?.optString("session") == Self.nonce)

    // optJSONArray returns nil when `to` was serialized as the string "[did:peer:...]"
    let to = try #require(message.optJSONArray("to"), "`to` must be a JSON array")
    #expect(to.count == 1)
    #expect(to.optString(0) == Self.mediatorDID)
  }

  @Test("should write the AUTH on the connection it was built for")
  func writesOnTheConnectionItWasBuiltFor() async throws {
    connected()
    ackEveryFrame()

    _ = try await advertiser().advertise(Self.did, request: opening)

    #expect(
      writer.writes == [.init(connectionID: Self.connectionID, frame: FakeFramePacker.packed)])
  }

  @Test("should mint a fresh AUTH id for every advertise")
  func mintsAFreshIdForEveryAdvertise() async throws {
    connected()
    ackEveryFrame()

    _ = try await advertiser().advertise(Self.did, request: opening)
    _ = try await advertiser().advertise(Self.did, request: opening)

    // Two waits on one id would let a single ACK release both
    let ids = packer.plaintexts.map { $0.optString("id") }
    #expect(ids.count == 2)
    #expect(ids[0] != ids[1])
  }

  // MARK: Timeout

  @Test("should wait the AUTH ACK timeout by default")
  func waitsTheAuthAckTimeoutByDefault() async throws {
    // Given an advertise nobody answers
    connected()
    let advertiser = advertiser()
    let pending = Task { try await advertiser.advertise(Self.did, request: opening) }
    try #require(await clock.waitForSleepers(1))

    // When just under the 30 s AUTH budget passes
    clock.advance(by: AppConstants.Mediator.authAckTimeout - .milliseconds(1))
    await Task.yield()

    // Then it still waits, and past it it gives up
    #expect(clock.sleeperCount == 1)
    clock.advance(by: .milliseconds(2))
    expectError(try await pending.value, .networkError, "Timeout waiting for server ACK")
  }

  @Test("should pass an explicit timeout through to the ACK wait")
  func passesAnExplicitTimeoutThrough() async throws {
    connected()
    let advertiser = advertiser()
    let pending = Task {
      try await advertiser.advertise(Self.did, request: opening, timeout: Self.explicitTimeout)
    }
    try #require(await clock.waitForSleepers(1))

    clock.advance(by: Self.explicitTimeout + .milliseconds(1))

    expectError(try await pending.value, .networkError, "Timeout waiting for server ACK")
  }

  // MARK: Outcome mapping

  @Test("should succeed when the mediator ACKs the AUTH")
  func succeedsOnAck() async throws {
    connected()
    ackEveryFrame()

    #expect(try await advertiser().advertise(Self.did, request: opening).value != nil)
  }

  @Test("should report a network error when the mediator refuses the advertise, with its code")
  func nackIsANetworkError() async throws {
    connected()
    writer.answer { [packer, correlator] _ in
      correlator.onNack(
        connectionID: Self.connectionID, ids: [packer.lastID], code: .updateRequired,
        retryAfterSeconds: nil)
      return true
    }

    let result = try await advertiser().advertise(Self.did, request: opening)

    expectError(result, .networkError, "Advertise refused: update_required")
  }

  @Test("should report a network error when the connection ends while waiting")
  func connectionEndedIsANetworkError() async throws {
    connected()
    writer.answer { [correlator] _ in
      correlator.onConnectionEnded(connectionID: Self.connectionID)
      return true
    }

    let result = try await advertiser().advertise(Self.did, request: opening)

    expectError(result, .networkError, "Connection lost while waiting for server ACK")
  }

  @Test("should report a network error and pack nothing when the socket is not authenticated")
  func notConnectedIsANetworkError() async throws {
    // A correlator that never saw a connection
    let result = try await advertiser().advertise(Self.did, request: opening)

    expectError(result, .networkError, "WebSocket not connected")
    #expect(packer.calls.isEmpty)
  }

  @Test("should report a network error and write nothing when packing fails")
  func packFailureIsANetworkError() async throws {
    connected()
    packer.answer { _ in throw TestFailure("navia unavailable for \(Self.did)") }

    let result = try await advertiser().advertise(Self.did, request: opening)

    #expect(result.value == nil)
    #expect(writer.writes.isEmpty)
  }

  @Test("no log line of a failed advertise carries the DID, the failure's text or a throwable")
  func logsWithoutTheDid() async throws {
    // Given a pack that fails naming the DID
    connected()
    packer.answer { _ in throw TestFailure("navia failed for \(Self.did)") }

    // When
    _ = try await advertiser().advertise(Self.did, request: opening)

    // Then the failure is logged by type only
    #expect(!sink.messages.contains { $0.contains("did:") || $0.contains("navia failed") })
  }

  @Test("should rethrow cancellation rather than map it to an error")
  func rethrowsCancellation() async {
    // Given the pack interrupted by the caller's task being cancelled
    connected()
    packer.answer { _ in throw CancellationError() }

    // When / Then the cancellation propagates, so the caller stops with its task
    await #expect(throws: CancellationError.self) {
      try await advertiser().advertise(Self.did, request: opening)
    }
  }

  // MARK: - Fixtures

  private func expectError(
    _ result: AppResult<Void>, _ kind: AppError.Kind, _ message: String,
    sourceLocation: SourceLocation = #_sourceLocation
  ) {
    guard case .error(let error) = result else {
      Issue.record("Expected an error, got \(result)", sourceLocation: sourceLocation)
      return
    }
    #expect(error.kind == kind, sourceLocation: sourceLocation)
    #expect(error.message == message, sourceLocation: sourceLocation)
  }
}
