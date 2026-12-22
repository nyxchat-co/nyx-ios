import NyxProtocol
import Testing

@testable import NyxNetwork

/// `ControlCorrelator`: the session of the authenticated connection, and the waiters of control
/// requests, each matched only by an answer that arrived on the connection it was sent on
/// (`docs/protocols/whistles.md`, "Transport: one socket over Tor per whistle": ACK and NACK by
/// `body.ids`, a content reply by `body.request_id`). The port of nyx-android's
/// `ControlCorrelatorTest`.
@Suite(.timeLimit(.minutes(1)))
struct ControlCorrelatorTests {
  private static let replyType = "https://didcomm.org/navia/1.0/blob-upload-grant"

  private let correlator = ControlCorrelator()

  private let session = MediatorSession(nonce: "nonce-1", features: [.blob])

  private func registered(_ connectionID: Int, _ id: String) throws -> AsyncOneShot<ControlResult> {
    try #require(correlator.register(connectionID: connectionID, id: id))
  }

  // MARK: - Answers

  @Test("should complete a waiter with Acked when an ACK on its connection names its id")
  func ackCompletes() throws {
    let waiter = try registered(3, "req-1")

    let matched = correlator.onAck(connectionID: 3, ids: ["other", "req-1"])

    #expect(matched == 1)
    #expect(waiter.completedValue == .acked)
    #expect(correlator.pendingCount == 0)
  }

  @Test("should complete a waiter with the code and retry of a NACK naming its id")
  func nackCompletes() throws {
    let waiter = try registered(3, "req-1")

    let matched = correlator.onNack(
      connectionID: 3, ids: ["req-1"], code: .rateLimited, retryAfterSeconds: 600)

    #expect(matched == 1)
    #expect(waiter.completedValue == .nacked(code: .rateLimited, retryAfterSeconds: 600))
  }

  @Test("should complete a waiter with a reply naming it as request_id")
  func replyCompletes() throws {
    let waiter = try registered(3, "req-1")

    let matched = correlator.onReply(
      connectionID: 3, requestID: "req-1", type: Self.replyType, body: #"{"request_id":"req-1"}"#)

    #expect(matched == 1)
    #expect(
      waiter.completedValue == .replied(type: Self.replyType, body: #"{"request_id":"req-1"}"#))
  }

  @Test("should leave a waiter pending when the answer arrived on another connection")
  func otherConnection() throws {
    let waiter = try registered(3, "req-1")

    #expect(correlator.onAck(connectionID: 4, ids: ["req-1"]) == 0)
    #expect(
      correlator.onNack(connectionID: 2, ids: ["req-1"], code: .invalid, retryAfterSeconds: nil)
        == 0)
    #expect(
      correlator.onReply(connectionID: 4, requestID: "req-1", type: Self.replyType, body: "{}")
        == 0)

    #expect(!waiter.isCompleted)
    #expect(correlator.pendingCount == 1)
  }

  @Test("should leave a waiter pending when the answer names another id")
  func otherID() throws {
    let waiter = try registered(3, "req-1")

    #expect(correlator.onAck(connectionID: 3, ids: ["req-2"]) == 0)
    #expect(correlator.onAck(connectionID: 3, ids: []) == 0)
    #expect(
      correlator.onReply(connectionID: 3, requestID: "req-2", type: Self.replyType, body: "{}")
        == 0)

    #expect(!waiter.isCompleted)
  }

  @Test("should match one answer per request, so a second answer for the id matches nothing")
  func oneAnswer() throws {
    let waiter = try registered(3, "req-1")
    correlator.onNack(connectionID: 3, ids: ["req-1"], code: .gone, retryAfterSeconds: nil)

    #expect(correlator.onAck(connectionID: 3, ids: ["req-1"]) == 0)
    #expect(waiter.completedValue == .nacked(code: .gone, retryAfterSeconds: nil))
  }

  @Test("should match ids code unit for code unit, as Kotlin's String.equals does")
  func codeUnitIDs() throws {
    // "é" precomposed and decomposed: equal to Swift's String, two ids to Kotlin
    let precomposed = "req-\u{E9}"
    let decomposed = "req-e\u{301}"
    let waiter = try registered(3, precomposed)

    #expect(correlator.onAck(connectionID: 3, ids: [decomposed]) == 0)
    #expect(!waiter.isCompleted)
    #expect(correlator.register(connectionID: 3, id: decomposed) != nil)
    #expect(correlator.onAck(connectionID: 3, ids: [precomposed]) == 1)
    #expect(waiter.completedValue == .acked)
  }

  // MARK: - Registration

  @Test("should refuse a second registration of an id that is still waiting")
  func secondRegistration() throws {
    let first = try registered(3, "req-1")

    #expect(correlator.register(connectionID: 3, id: "req-1") == nil)
    #expect(correlator.register(connectionID: 4, id: "req-1") == nil)

    correlator.onAck(connectionID: 3, ids: ["req-1"])
    #expect(first.completedValue == .acked)
  }

  @Test(
    "should remove only the waiter it is handed, so an earlier attempt cannot drop a later one's")
  func unregisterOwnOnly() throws {
    let first = try registered(3, "req-1")
    correlator.unregister("req-1", first)
    let second = try registered(4, "req-1")

    // When - the first attempt unregisters again, as a deferred cleanup can after a race
    correlator.unregister("req-1", first)

    // Then - the second attempt still gets its answer
    #expect(correlator.onAck(connectionID: 4, ids: ["req-1"]) == 1)
    #expect(second.completedValue == .acked)
  }

  @Test("should leave an unregistered waiter pending, so a late answer matches nothing")
  func unregisteredPending() throws {
    let waiter = try registered(3, "req-1")
    correlator.unregister("req-1", waiter)

    #expect(correlator.onAck(connectionID: 3, ids: ["req-1"]) == 0)
    #expect(!waiter.isCompleted)
    #expect(correlator.pendingCount == 0)
  }

  // MARK: - The connection

  @Test("should publish no connection before the first authentication")
  func noConnection() {
    #expect(correlator.connection == nil)
  }

  @Test("should publish the connection and its session on authentication")
  func publishesConnection() {
    correlator.onAuthenticated(connectionID: 3, session: session)

    #expect(correlator.connection == MediatorConnection(id: 3, session: session))
    #expect(correlator.connection?.lists(.blob) == true)
    #expect(correlator.connection?.lists(.push) != true)
  }

  @Test("should publish a connection without a session for a mediator that sent none")
  func connectionWithoutSession() throws {
    correlator.onAuthenticated(connectionID: 3, session: nil)

    let connection = try #require(correlator.connection)
    #expect(connection.session == nil)
    #expect(!MediatorFeature.allCases.contains { connection.lists($0) })
  }

  @Test("should replace the session on the next connection")
  func replacesSession() {
    correlator.onAuthenticated(connectionID: 3, session: session)
    correlator.onConnectionEnded(connectionID: 3)

    let next = MediatorSession(nonce: "nonce-2", features: [])
    correlator.onAuthenticated(connectionID: 5, session: next)

    #expect(correlator.connection == MediatorConnection(id: 5, session: next))
  }

  @Test("should clear the connection and fail its waiters as lost when it ends")
  func endsConnection() throws {
    correlator.onAuthenticated(connectionID: 3, session: session)
    let first = try registered(3, "req-1")
    let second = try registered(3, "req-2")

    correlator.onConnectionEnded(connectionID: 3)

    #expect(correlator.connection == nil)
    #expect(first.completedValue == .connectionLost)
    #expect(second.completedValue == .connectionLost)
    #expect(correlator.pendingCount == 0)
  }

  @Test("should fail the waiters of an earlier connection too when one ends")
  func endsEarlierWaiters() throws {
    let straggler = try registered(2, "req-old")

    correlator.onConnectionEnded(connectionID: 3)

    #expect(straggler.completedValue == .connectionLost)
  }

  @Test("should leave a newer connection and its waiters alone when an older one ends")
  func leavesNewerConnection() throws {
    correlator.onAuthenticated(connectionID: 5, session: session)
    let waiter = try registered(5, "req-1")

    correlator.onConnectionEnded(connectionID: 3)

    #expect(correlator.connection == MediatorConnection(id: 5, session: session))
    #expect(!waiter.isCompleted)
    #expect(correlator.onAck(connectionID: 5, ids: ["req-1"]) == 1)
  }

  @Test("should stream the connection, the current one first, then every change")
  func streamsConnection() async {
    correlator.onAuthenticated(connectionID: 3, session: session)
    var changes = correlator.observeConnection().makeAsyncIterator()

    correlator.onAuthenticated(connectionID: 3, session: session)
    correlator.onConnectionEnded(connectionID: 3)
    correlator.onAuthenticated(connectionID: 4, session: nil)

    #expect(await changes.next() == .some(MediatorConnection(id: 3, session: session)))
    // The same connection again changes nothing, as a StateFlow conflates it
    #expect(await changes.next() == .some(nil))
    #expect(await changes.next() == .some(MediatorConnection(id: 4, session: nil)))
  }
}
