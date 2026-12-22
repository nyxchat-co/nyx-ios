import Foundation
import NyxFoundation
import NyxProtocol
import NyxTestSupport
import Testing
import os

@testable import NyxNetwork

/// `MediatorControlClient`: the feature gate, the frame it packs on an open Navia from the socket
/// DID straight to the mediator DID, a fresh id per attempt, the one answer it waits 10 s for, and
/// a `ControlResult` for every failure (`docs/protocols/whistles.md`, "Transport: one socket over
/// Tor per whistle"). The port of nyx-android's `MediatorControlClientTest`.
///
/// The connection and the answers go through a real `ControlCorrelator`; the socket is a fake
/// `MediatorConnectionWriter`, Navia a fake `MediatorFramePacking`, and the 10 s wait runs on a
/// `TestClock`. Android's "socket DID cannot be read" case is `unreadableSocketDID`, where the DID
/// is behind the data keys.
@Suite(.timeLimit(.minutes(1)))
struct MediatorControlClientTests {
  static let socketDID = "did:peer:2.EzSocketDid"
  static let advertisedDID = "did:peer:2.EzAdvertisedDid"
  static let mediatorDID = "did:peer:2.EzMediatorDid"
  static let nonce = "nxOV5L-Q5IU1RQVVwZqaVg"
  static let type = "https://didcomm.org/navia/1.0/push-register"
  static let replyType = "https://didcomm.org/navia/1.0/blob-upload-grant"
  static let packed = FakeFramePacker.packed
  static let connectionID = 4

  let packer = FakeFramePacker()
  let writer = FakeConnectionWriter()
  let dids = FakeMediatorDidRepository()
  let lock = FakeLockDeadlineCheck()
  let correlator = ControlCorrelator()
  let clock = TestClock()
  let sink = RecordingLogSink()
  let writerBuilds = OSAllocatedUnfairLock(initialState: 0)
  let client: MediatorControlClient

  init() {
    client = MediatorControlClient(
      correlator: correlator,
      writer: { [writer, writerBuilds] in
        writerBuilds.withLock { $0 += 1 }
        return writer
      },
      packer: packer,
      mediatorDidRepository: dids,
      lockDeadlineCheck: lock,
      mediatorDID: Self.mediatorDID,
      clock: clock,
      newID: WireLimits.newID,
      log: sink.log(.websocket)
    )
  }

  private func session(_ features: Set<MediatorFeature>, nonce: String = nonce) -> MediatorSession {
    MediatorSession(nonce: nonce, features: features)
  }

  /// An authenticated connection whose session lists `features`, with a socket DID, a pack that
  /// succeeds and a socket that takes the frame.
  private func connected(_ features: Set<MediatorFeature> = [.push]) {
    correlator.onAuthenticated(connectionID: Self.connectionID, session: session(features))
    dids.did = Self.socketDID
  }

  /// Starts a request for `type` and runs it up to its wait.
  private func started(
    members: JSONObject = JSONObject(),
    id: String? = nil,
    from: String? = nil
  ) async throws -> Task<ControlResult, any Error> {
    let waiting = clock.sleeperCount
    let task = Task { [client] in
      try await client.request(Self.type, requires: [.push], members: members, id: id, from: from)
    }
    try #require(await clock.waitForSleepers(waiting + 1))
    return task
  }

  private func expectNothingPackedOrWritten(sourceLocation: SourceLocation = #_sourceLocation) {
    #expect(packer.calls.isEmpty, sourceLocation: sourceLocation)
    #expect(writer.writes.isEmpty, sourceLocation: sourceLocation)
  }

  // MARK: - The gate

  @Test("should pack and write nothing when there is no connection")
  func noConnection() async throws {
    let result = try await client.request(Self.type, requires: [.push])

    #expect(result == .notSent(.notConnected))
    expectNothingPackedOrWritten()
    #expect(dids.reads == 0)
  }

  @Test("should pack and write nothing when the connection has no session")
  func noSession() async throws {
    correlator.onAuthenticated(connectionID: Self.connectionID, session: nil)

    let result = try await client.request(Self.type, requires: [.push])

    #expect(result == .notSent(.noSession))
    expectNothingPackedOrWritten()
  }

  @Test("should pack and write nothing when the session lists no feature")
  func noFeature() async throws {
    connected([])

    let result = try await client.request(Self.type, requires: [.push])

    #expect(result == .notSent(.featureNotListed))
    expectNothingPackedOrWritten()
  }

  @Test(
    "should pack and write nothing when the session lacks one of the features the request needs")
  func missingFeature() async throws {
    connected([.push])

    let result = try await client.request(Self.type, requires: [.push, .call])

    #expect(result == .notSent(.featureNotListed))
    expectNothingPackedOrWritten()
  }

  @Test("should pack and write nothing once the lock deadline has passed")
  func sessionClosing() async throws {
    connected()
    lock.closing = true

    let result = try await client.request(Self.type, requires: [.push])

    #expect(result == .notSent(.sessionClosing))
    expectNothingPackedOrWritten()
  }

  @Test("should send a request that names no feature as soon as the connection has a session")
  func noFeatureNeedsOnlyASession() async throws {
    // Given a session that lists nothing: an advertise of a DID without attributes needs only it
    connected([])

    // When
    let waiting = clock.sleeperCount
    let request = Task { [client] in try await client.request(Self.type, requires: []) }
    try #require(await clock.waitForSleepers(waiting + 1))
    correlator.onAck(connectionID: Self.connectionID, ids: [packer.lastID])

    // Then
    #expect(try await request.value == .acked)
    #expect(packer.calls.count == 1)
    #expect(writer.writes.count == 1)
  }

  @Test("should report whether the current connection lists a feature")
  func lists() {
    #expect(!client.lists(.push))

    correlator.onAuthenticated(connectionID: Self.connectionID, session: nil)
    #expect(!client.lists(.push))

    correlator.onAuthenticated(connectionID: Self.connectionID + 1, session: session([.push]))
    #expect(client.lists(.push))
    #expect(!client.lists(.blob))
    #expect(client.connection?.id == Self.connectionID + 1)
  }

  @Test("should reach the socket manager only to write, as Android's dagger.Lazy does")
  func writerBuiltOnlyToWrite() async throws {
    _ = client.connection
    _ = client.lists(.push)
    _ = try await client.request(Self.type, requires: [.push])
    #expect(writerBuilds.withLock { $0 } == 0)

    connected()
    let request = try await started()
    correlator.onAck(connectionID: Self.connectionID, ids: [packer.lastID])
    _ = try await request.value

    #expect(writerBuilds.withLock { $0 } == 1)
  }

  // MARK: - The frame

  @Test(
    "should pack on an open Navia, from the socket DID to the mediator, the type, a UUID v4 id and the members with the session"
  )
  func frame() async throws {
    connected()
    let members = JSONObject(["token": "fcm-token", "wakes": .array(JSONArray(["message"]))])

    let request = try await started(members: members)
    correlator.onAck(connectionID: Self.connectionID, ids: [packer.lastID])

    #expect(try await request.value == .acked)
    let call = try #require(packer.calls.first)
    #expect(packer.calls.count == 1)
    #expect(call.from == Self.socketDID)
    #expect(call.to == Self.mediatorDID)
    #expect(!call.openNavia)
    let message = try JSONObject(parsing: call.plaintext)
    #expect(message.optString("type") == Self.type)
    #expect(message.optString("from") == Self.socketDID)
    #expect(message.optJSONArray("to") == JSONArray([Self.mediatorDID]))
    let id = message.optString("id")
    let uuid = try #require(UUID(uuidString: id))
    #expect(uuid.uuid.6 >> 4 == 4)
    let body = try #require(message.optJSONObject("body"))
    #expect(body.optString("session") == Self.nonce)
    #expect(body.optString("token") == "fcm-token")
    #expect(body.optJSONArray("wakes")?.optString(0) == "message")
    #expect(Set(body.keys) == ["session", "token", "wakes"])
    #expect(writer.writes == [.init(connectionID: Self.connectionID, frame: Self.packed)])
  }

  @Test(
    "should set the connection's nonce over any session the members carry, and leave the members as they were"
  )
  func nonceOverMembers() async throws {
    connected()
    let members = JSONObject(["session": "a-stale-nonce"])

    let request = try await started(members: members)

    #expect(packer.plaintexts.first?.optJSONObject("body")?.optString("session") == Self.nonce)
    #expect(members.optString("session") == "a-stale-nonce")
    request.cancel()
  }

  @Test("should pack from the DID it is given, without reading the socket DID")
  func fromGivenDID() async throws {
    connected()

    let request = try await started(from: Self.advertisedDID)

    #expect(packer.calls.first?.from == Self.advertisedDID)
    #expect(packer.calls.first?.to == Self.mediatorDID)
    #expect(packer.plaintexts.first?.optString("from") == Self.advertisedDID)
    #expect(dids.reads == 0)
    request.cancel()
  }

  @Test("should mint a fresh id for every attempt and use the caller's id when one is given")
  func freshIDs() async throws {
    connected()

    let first = try await started()
    let firstID = packer.lastID
    correlator.onAck(connectionID: Self.connectionID, ids: [firstID])
    #expect(try await first.value == .acked)
    let second = try await started()
    let secondID = packer.lastID
    correlator.onAck(connectionID: Self.connectionID, ids: [secondID])
    #expect(try await second.value == .acked)
    let third = try await started(id: "relay-1")
    correlator.onAck(connectionID: Self.connectionID, ids: ["relay-1"])
    #expect(try await third.value == .acked)

    #expect(firstID != secondID)
    #expect(packer.lastID == "relay-1")
  }

  // MARK: - The answer

  @Test(
    "should register the waiter before the write, so an answer that lands during the write still resolves it"
  )
  func registersBeforeWrite() async throws {
    connected()
    writer.answer { [correlator, packer] _ in
      correlator.onAck(connectionID: Self.connectionID, ids: [packer.lastID])
      return true
    }

    #expect(try await client.request(Self.type, requires: [.push]) == .acked)
    #expect(correlator.pendingCount == 0)
  }

  @Test("should return the code and retry of a NACK")
  func nack() async throws {
    connected()

    let request = try await started()
    correlator.onNack(
      connectionID: Self.connectionID, ids: [packer.lastID], code: .rateLimited,
      retryAfterSeconds: 600)

    #expect(try await request.value == .nacked(code: .rateLimited, retryAfterSeconds: 600))
  }

  @Test("should return a content reply naming the request")
  func reply() async throws {
    connected()

    let request = try await started()
    let body = #"{"request_id":"\#(packer.lastID)","url":"https://blob.example.org/u"}"#
    correlator.onReply(
      connectionID: Self.connectionID, requestID: packer.lastID, type: Self.replyType, body: body)

    #expect(try await request.value == .replied(type: Self.replyType, body: body))
  }

  @Test("should time out after 10 s, and a later answer for that id matches nothing")
  func timesOut() async throws {
    connected()

    let request = try await started()
    let id = packer.lastID
    clock.advance(by: AppConstants.Mediator.controlReplyTimeout - .milliseconds(1))
    #expect(correlator.pendingCount == 1)
    #expect(clock.sleeperCount == 1)
    clock.advance(by: .milliseconds(2))

    #expect(try await request.value == .timedOut)
    #expect(correlator.onAck(connectionID: Self.connectionID, ids: [id]) == 0)
    #expect(correlator.pendingCount == 0)
  }

  @Test("should ask the socket manager once to probe the connection of a request that timed out")
  func probesAfterATimeout() async throws {
    connected()

    let request = try await started()
    clock.advance(by: AppConstants.Mediator.controlReplyTimeout)

    #expect(try await request.value == .timedOut)
    #expect(writer.probes == [Self.connectionID])
  }

  @Test("should not probe the connection of a request that was answered, refused or cut off")
  func noProbeWithoutATimeout() async throws {
    connected()

    let answered = try await started()
    correlator.onAck(connectionID: Self.connectionID, ids: [packer.lastID])
    #expect(try await answered.value == .acked)

    let nacked = try await started()
    correlator.onNack(
      connectionID: Self.connectionID, ids: [packer.lastID], code: .unavailable,
      retryAfterSeconds: nil)
    #expect(try await nacked.value == .nacked(code: .unavailable, retryAfterSeconds: nil))

    let cutOff = try await started()
    correlator.onConnectionEnded(connectionID: Self.connectionID)
    #expect(try await cutOff.value == .connectionLost)

    #expect(writer.probes == [])
  }

  @Test("should report the connection lost when it ends during the wait")
  func connectionLost() async throws {
    connected()

    let request = try await started()
    correlator.onConnectionEnded(connectionID: Self.connectionID)

    #expect(try await request.value == .connectionLost)
    #expect(correlator.pendingCount == 0)
  }

  @Test("should refuse a second request with an id that is still waiting, and write it once")
  func idInUse() async throws {
    connected()

    let first = try await started(id: "relay-1")
    let second = try await client.request(Self.type, requires: [.push], id: "relay-1")
    correlator.onAck(connectionID: Self.connectionID, ids: ["relay-1"])

    #expect(second == .notSent(.idInUse))
    #expect(try await first.value == .acked)
    #expect(writer.writes.count == 1)
  }

  // MARK: - Failures before the write

  @Test("should write nothing when the pack finds Navia closed")
  func naviaClosed() async throws {
    connected()
    packer.answer { _ in .naviaClosed }

    let result = try await client.request(Self.type, requires: [.push])

    #expect(result == .notSent(.naviaClosed))
    #expect(writer.writes.isEmpty)
    #expect(correlator.pendingCount == 0)
  }

  @Test("should write nothing when the pack fails")
  func packFails() async throws {
    connected()
    packer.answer { _ in throw QuotingError(text: "pack failed for \(Self.socketDID)") }

    let result = try await client.request(Self.type, requires: [.push])

    #expect(result == .notSent(.packFailed))
    #expect(writer.writes.isEmpty)
    #expect(!sink.messages.contains { $0.contains(Self.socketDID) })
    #expect(sink.messages.contains("Control request failed before the write (QuotingError)"))
  }

  @Test("should pack and write nothing when there is no socket DID")
  func noSocketDID() async throws {
    connected()
    dids.did = nil

    let result = try await client.request(Self.type, requires: [.push])

    #expect(result == .notSent(.noSocketDID))
    expectNothingPackedOrWritten()
  }

  @Test("should pack and write nothing when the socket DID cannot be read, as before the PIN")
  func unreadableSocketDID() async throws {
    connected()
    dids.failure = QuotingError(text: "database closed")

    let result = try await client.request(Self.type, requires: [.push])

    #expect(result == .notSent(.noSocketDID))
    expectNothingPackedOrWritten()
  }

  @Test("should throw nothing, and pack and write nothing, when the message cannot be built")
  func unwritableMembers() async throws {
    connected()
    // org.json cannot write a NaN, which an array can hold
    let members = JSONObject(["value": .array(JSONArray([.double(.nan)]))])

    let result = try await client.request(Self.type, requires: [.push], members: members)

    #expect(result == .notSent(.packFailed))
    expectNothingPackedOrWritten()
    #expect(correlator.pendingCount == 0)
  }

  @Test("should write nothing when the connection is replaced while the frame is packed")
  func replacedWhilePacking() async throws {
    connected()
    let next = session([.push], nonce: "next-nonce")
    packer.answer { [correlator] _ in
      correlator.onConnectionEnded(connectionID: Self.connectionID)
      correlator.onAuthenticated(connectionID: Self.connectionID + 1, session: next)
      return .packed(Self.packed)
    }

    let result = try await client.request(Self.type, requires: [.push])

    #expect(result == .notSent(.connectionChanged))
    #expect(writer.writes.isEmpty)
    #expect(correlator.pendingCount == 0)
  }

  @Test(
    "should report a changed connection when the socket of the frame's connection is gone at the write"
  )
  func goneAtWrite() async throws {
    connected()
    writer.answer { [correlator] _ in
      correlator.onConnectionEnded(connectionID: Self.connectionID)
      return false
    }

    let result = try await client.request(Self.type, requires: [.push])

    #expect(result == .notSent(.connectionChanged))
    #expect(correlator.pendingCount == 0)
  }

  @Test("should report a refused write when the socket does not take the frame")
  func refusedWrite() async throws {
    connected()
    writer.answer { _ in false }

    let result = try await client.request(Self.type, requires: [.push])

    #expect(result == .notSent(.socketRefused))
    #expect(correlator.pendingCount == 0)
  }

  @Test("should report a frame over the budget without waiting")
  func frameTooLarge() async throws {
    connected()
    writer.answer { _ in throw FrameTooLargeError(frameBytes: 800_000, limitBytes: 786_432) }

    let result = try await client.request(Self.type, requires: [.push])

    #expect(result == .notSent(.frameTooLarge))
    #expect(correlator.pendingCount == 0)
    #expect(clock.sleeperCount == 0)
  }

  @Test("should hand a cancelled caller its cancellation and leave no waiter")
  func cancelled() async throws {
    connected()
    let never = AsyncOneShot<MediatorPack>()
    packer.answer { _ in try await never.value() }

    // While it packs
    let packing = Task { [client] in try await client.request(Self.type, requires: [.push]) }
    try #require(await waitUntil { packer.calls.count == 1 })
    packing.cancel()
    await #expect(throws: CancellationError.self) { try await packing.value }
    #expect(correlator.pendingCount == 0)

    // While it waits for the answer
    packer.answer(nil)
    let waiting = try await started()
    #expect(correlator.pendingCount == 1)
    waiting.cancel()

    await #expect(throws: CancellationError.self) { try await waiting.value }
    #expect(correlator.pendingCount == 0)
  }

  // MARK: - The log

  @Test("should keep the nonce, the request ids and the reply body out of every log line")
  func logs() async throws {
    connected()
    let replied = try await started()
    let repliedID = packer.lastID
    correlator.onReply(
      connectionID: Self.connectionID, requestID: repliedID, type: Self.replyType,
      body: #"{"request_id":"\#(repliedID)","token":"grant-token"}"#)
    _ = try await replied.value
    let nacked = try await started(id: "relay-7")
    correlator.onNack(
      connectionID: Self.connectionID, ids: ["relay-7"], code: .staleSession,
      retryAfterSeconds: nil)
    _ = try await nacked.value
    let timedOut = try await started()
    let timedOutID = packer.lastID
    clock.advance(by: AppConstants.Mediator.controlReplyTimeout + .milliseconds(1))
    _ = try await timedOut.value

    let lines = sink.messages
    #expect(lines.contains("Control request push-register: TimedOut"))
    for secret in [Self.nonce, repliedID, "relay-7", timedOutID, "grant-token", Self.socketDID] {
      #expect(!lines.contains { $0.contains(secret) }, "\(secret) reached the log")
    }
  }
}

/// An error whose description quotes its input, as a Navia error can.
struct QuotingError: Error, CustomStringConvertible {
  let text: String

  var description: String { text }
}
