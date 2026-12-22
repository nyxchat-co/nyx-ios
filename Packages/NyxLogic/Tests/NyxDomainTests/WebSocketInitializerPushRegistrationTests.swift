import Foundation
import NyxFoundation
import NyxLogicTestSupport
import NyxProtocol
import Testing
import os

@testable import NyxDomain

/// Pins when `WebSocketInitializer` brings the push registration up to date
/// (`docs/protocols/push.md`, "Registration"): once an authenticated connection has held for 1 s,
/// and again each time the user allows notifications while one is up: nyx-android's
/// `WebSocketInitializerPushRegistrationTest`. The registrar registers `message` only while a
/// message wake can show, and the PIN's permission dialog is usually still open when the
/// connection's own pass runs, so without the second trigger a new install would wait for its next
/// connection to register at all. A grant does not cancel a pass in flight: the registrar sends one
/// push frame at a time.
///
/// The settle delay runs on a `TestClock`, so it is virtual time. The user stays logged out, so
/// only `isConnected` drives the passes. A pass is `PushRegistrationRepository.syncOnConnection()`,
/// all that Android's `SyncPushRegistrationUseCase` does, which the fake records; the dialog's
/// answers go through `RecordingNotificationPermissionPrompter.onResult(_:)`, as Android's go
/// through `NotificationPermissionRequester`.
///
/// The last three tests are iOS's: the backstop's log for a pass that throws, which Android pins
/// for the re-advertise only, and the cancellation of a pass by a drop and of a grant's pass by
/// `cleanup()`. The real push registrar behind a pass is NyxKit's: `PushRegistrarTests`, which
/// registers `message` on the sync after the user allows notifications.
@Suite(.timeLimit(.minutes(1)))
final class WebSocketInitializerPushRegistrationTests {
  private let fixture = InitializerFixture()
  private let initializer: WebSocketInitializer

  init() {
    initializer = fixture.makeInitializer()
  }

  deinit {
    initializer.cleanup()
  }

  @Test("should bring the push registration up to date once the connection has held for 1 s")
  func syncsAfterTheSettleDelay() async throws {
    // Given
    initializer.start()

    // When
    try await fixture.authenticate()

    // Then
    fixture.advance(999)
    fixture.expectSettleDelayParked(until: 1_000)
    #expect(fixture.pushPasses == 0)
    fixture.advance(2)
    try await fixture.waitFor("no pass") { fixture.pushPasses == 1 }
    #expect(fixture.pushPasses == 1)
  }

  @Test("should bring it up to date once a day while the connection holds")
  func syncsDaily() async throws {
    // Given - the connection's own pass has run
    initializer.start()
    try await fixture.authenticate()
    fixture.advance(1_001)
    try await fixture.waitFor("no pass") { fixture.pushPasses == 1 }
    let day = AppConstants.Mediator.readvertiseInterval
    try await fixture.waitFor("no daily wait") {
      fixture.clock.deadlines.contains { $0.offset >= day }
    }

    // When - a day and the longest jitter go by
    fixture.advance(
      (day + AppConstants.Mediator.readvertiseJitter).wholeMilliseconds)

    // Then - one more, and the next day's wait follows it
    try await fixture.waitFor("no daily pass") { fixture.pushPasses == 2 }
    try await fixture.waitFor("no second daily wait") {
      fixture.clock.deadlines.contains { $0.offset >= day * 2 }
    }
  }

  @Test(
    "should bring it up to date again when notifications are allowed, without a new connection")
  func syncsAgainOnAGrant() async throws {
    // Given - the connection's own pass has run
    let prompter = fixture.fakes.permissionPrompter
    initializer.start()
    try await fixture.authenticate()
    fixture.advance(1_001)
    try await fixture.waitFor("no pass") { fixture.pushPasses == 1 }

    // When - the user denies, then allows, on the same connection
    prompter.onResult(false)
    #expect(fixture.pushPasses == 1)
    prompter.onResult(true)

    // Then - at once, with no settle delay
    try await fixture.waitFor("no pass for the grant") {
      fixture.pushPasses == 2 && initializer.grantsHandled == 1
    }
    #expect(fixture.pushPasses == 2)
  }

  @Test("should not bring it up to date for a grant while no connection is authenticated")
  func noSyncForAGrantWhileNotAuthenticated() async throws {
    // Given
    initializer.start()
    try await fixture.awaitConnectionObservers()

    // When
    fixture.fakes.permissionPrompter.onResult(true)
    try await fixture.waitFor("the grant was not seen") { initializer.grantsHandled == 1 }
    fixture.advance(10_000)

    // Then - no settle delay starts either; the next authenticated connection brings it up to date
    await fixture.expectNoSettleDelay()
    #expect(fixture.pushPasses == 0)
  }

  @Test("should not cancel a pass in flight when notifications are allowed")
  func grantDoesNotCancelThePassInFlight() async throws {
    // Given - the connection's pass waits on the mediator's answer
    let answer = TestGate()
    let passes = OSAllocatedUnfairLock(initialState: (started: 0, cancelled: 0, finished: 0))
    fixture.fakes.pushRegistration.stub {
      $0.syncOnConnection = {
        let pass = passes.withLock { passes in
          passes.started += 1
          return passes.started
        }
        guard pass == 1 else { return }
        do {
          try await answer.wait()
        } catch {
          passes.withLock { $0.cancelled += 1 }
          throw error
        }
        passes.withLock { $0.finished += 1 }
      }
    }
    initializer.start()
    try await fixture.authenticate()
    fixture.advance(1_001)
    try await fixture.waitFor("no pass") { passes.withLock { $0.started } == 1 }

    // When
    fixture.fakes.permissionPrompter.onResult(true)

    // Then - the grant's pass runs beside it; the registrar's own lock puts its frame second
    try await fixture.waitFor("no pass for the grant") { passes.withLock { $0.started } == 2 }
    #expect(passes.withLock { $0.cancelled } == 0)
    answer.open()
    try await fixture.waitFor("the first pass did not finish") {
      passes.withLock { $0.finished } == 1
    }
    #expect(passes.withLock { $0.cancelled } == 0)
  }

  // MARK: - iOS

  @Test("should log a pass that throws by its type and bring the next connection up to date")
  func logsAThrowingPassByItsType() async throws {
    // Given a pass that throws
    fixture.fakes.pushRegistration.stub {
      $0.syncOnConnection = { throw TestFailure("push store unavailable") }
    }
    initializer.start()

    // When the connection authenticates
    try await fixture.authenticate()
    fixture.advance(1_001)

    // Then the failure is logged by type only
    try await fixture.waitFor("no backstop line") { !fixture.errorLines.isEmpty }
    #expect(
      fixture.errorLines == ["Could not bring the push registration up to date: TestFailure"])

    // And the observer survives it: the next connect runs another pass
    fixture.socket.connected = false
    try await fixture.waitFor("a settle delay outlived its connection") {
      fixture.clock.sleeperCount == 0
    }
    try await fixture.authenticate()
    fixture.advance(1_001)
    try await fixture.waitFor("no second pass") { fixture.pushPasses == 2 }
  }

  @Test("should cancel the connection's pass in flight when the connection drops, with no log line")
  func dropCancelsThePassInFlight() async throws {
    // Given - the connection's pass waits on the mediator's answer
    let cancelled = StateValue(false)
    fixture.fakes.pushRegistration.stub {
      $0.syncOnConnection = {
        do {
          try await awaitCancellation()
        } catch {
          cancelled.value = true
          throw error
        }
      }
    }
    initializer.start()
    try await fixture.authenticate()
    fixture.advance(1_001)
    try await fixture.waitFor("no pass") { fixture.pushPasses == 1 }

    // When
    fixture.socket.connected = false

    // Then - the cancellation is not logged as a failed pass
    try await fixture.waitFor("the pass outlived its connection") { cancelled.value }
    #expect(fixture.errorLines == [])
  }

  @Test("should end the grant observer, with no log line, when cleanup cancels a grant's pass")
  func cleanupEndsTheGrantObserver() async throws {
    // Given - the connection's own pass has run, and a grant's pass waits on the mediator
    let cancelled = StateValue(false)
    initializer.start()
    try await fixture.authenticate()
    fixture.advance(1_001)
    try await fixture.waitFor("no pass") { fixture.pushPasses == 1 }
    fixture.fakes.pushRegistration.stub {
      $0.syncOnConnection = {
        do {
          try await awaitCancellation()
        } catch {
          cancelled.value = true
          throw error
        }
      }
    }
    fixture.fakes.permissionPrompter.onResult(true)
    try await fixture.waitFor("no pass for the grant") { fixture.pushPasses == 2 }

    // When
    initializer.cleanup()

    // Then - every observer ends, the grant's among them, and the cancellation is not logged
    try await fixture.waitFor("the grant's pass outlived cleanup") { cancelled.value }
    try await fixture.waitFor("an observer outlived cleanup") { initializer.runningJobCount == 0 }
    #expect(initializer.grantsHandled == 1)
    #expect(fixture.errorLines == [])
  }
}
