import NyxFoundation
import NyxLogicTestSupport
import Testing
import os

@testable import NyxDomain

/// Pins how `WebSocketInitializer` drives `ReadvertiseReceiveDidsUseCase`: its passes for one
/// connection (`readvertiseUntilCancelled()`) start 500 ms after each authenticated connect and are
/// abandoned when the connection flaps, so the next connect starts them afresh: nyx-android's
/// `WebSocketInitializerReadvertiseTest`.
///
/// The settle delay runs on a `TestClock`, so it is virtual time. The user stays logged out, so the
/// connect path stays idle and only `isConnected` drives the pass. Where Android mocks the use
/// case, a struct here, the real one runs over `SocketSessionFakes`: a pass shows as its first
/// read, of the whistle DIDs, and the passes of one connection wait for push to come back, a
/// reader of `PushRegistrationRepository.resumed`.
///
/// `should log and swallow a pass that throws and keep observing` is not ported: the use case
/// throws nothing but the cancellation of its caller, so the backstop has nothing to catch
/// (`docs/parity.md`).
@Suite(.timeLimit(.minutes(1)))
final class WebSocketInitializerReadvertiseTests {
  private let fixture = InitializerFixture()
  private let initializer: WebSocketInitializer

  init() {
    initializer = fixture.makeInitializer()
  }

  deinit {
    initializer.cleanup()
  }

  @Test("should re-advertise once the connection has held for 500 ms")
  func readvertisesAfterTheSettleDelay() async throws {
    // Given
    initializer.start()

    // When the connection authenticates
    try await fixture.authenticate()

    // Then nothing runs before the settle delay, and exactly one pass runs after it
    fixture.advance(499)
    fixture.expectSettleDelayParked(until: 500)
    #expect(fixture.readvertisePasses == 0)
    fixture.advance(2)
    try await fixture.waitFor("no pass") {
      fixture.readvertisePasses == 1 && fixture.fakes.pushRegistration.resumedReaderCount == 1
    }
    #expect(fixture.readvertisePasses == 1)
  }

  @Test("should not re-advertise while the connection is not authenticated")
  func noPassWhileNotAuthenticated() async throws {
    // Given
    initializer.start()
    try await fixture.awaitConnectionObservers()

    // When a long time passes on a connection that never authenticates
    fixture.advance(10_000)

    // Then no settle delay starts, and no pass
    await fixture.expectNoSettleDelay()
    #expect(fixture.readvertisePasses == 0)
  }

  @Test("should drop a pending re-advertise when the connection falls before the settle delay")
  func dropsAPendingPass() async throws {
    // Given a connection that authenticates
    initializer.start()
    try await fixture.authenticate()

    // When it drops again inside the settle window
    fixture.advance(300)
    fixture.socket.connected = false
    try await fixture.waitFor("the settle delay outlived its connection") {
      fixture.clock.sleeperCount == 0
    }
    fixture.advance(1_000)

    // Then no pass starts against a socket that is already gone
    #expect(fixture.readvertisePasses == 0)
  }

  @Test("should cancel an in-flight pass when the connection flaps")
  func flapCancelsThePass() async throws {
    // Given a pass that is still waiting on the store
    let cancelledPasses = OSAllocatedUnfairLock(initialState: 0)
    fixture.fakes.invites.stub {
      $0.pendingInviteDids = {
        do {
          try await awaitCancellation()
        } catch {
          cancelledPasses.withLock { $0 += 1 }
          throw error
        }
      }
    }
    initializer.start()
    try await fixture.authenticate()
    fixture.advance(501)
    try await fixture.waitFor("no pass") { fixture.readvertisePasses == 1 }

    // When the connection drops
    fixture.socket.connected = false

    // Then the pass is abandoned rather than left waiting on a dead socket
    try await fixture.waitFor("the pass outlived its connection") {
      cancelledPasses.withLock { $0 } == 1
    }
    #expect(fixture.errorLines == [])

    // And the next connect runs a fresh one
    try await waitForTheDropToSettle()
    try await fixture.authenticate()
    fixture.advance(501)
    try await fixture.waitFor("no second pass") { fixture.readvertisePasses == 2 }
  }

  @Test("should run a fresh pass on every reconnect")
  func freshPassOnEveryReconnect() async throws {
    // Given
    initializer.start()

    // When the connection comes up, drops and comes up again
    try await fixture.authenticate()
    fixture.advance(501)
    try await fixture.waitFor("no pass") {
      fixture.readvertisePasses == 1 && fixture.fakes.pushRegistration.resumedReaderCount == 1
    }
    fixture.socket.connected = false
    try await fixture.waitFor("the passes outlived their connection") {
      fixture.fakes.pushRegistration.resumedReaderCount == 0
    }
    try await waitForTheDropToSettle()
    try await fixture.authenticate()
    fixture.advance(501)

    // Then
    try await fixture.waitFor("no second pass") { fixture.readvertisePasses == 2 }
  }

  // MARK: - Fixtures

  /// Waits until no settle delay of the connection that dropped is still parked.
  private func waitForTheDropToSettle(sourceLocation: SourceLocation = #_sourceLocation)
    async throws
  {
    let clock = fixture.clock
    try await fixture.waitFor(
      "a settle delay outlived its connection", sourceLocation: sourceLocation
    ) { clock.sleeperCount == 0 }
  }
}
