import NyxFoundation
import NyxLogicTestSupport
import Testing

@testable import NyxDomain

/// Pins when `WebSocketInitializer` replays the outbox, and in what order: nyx-android's
/// `WebSocketInitializerOutboxSweepTest`.
///
/// Rosters go out ahead of the message outbox: every missing roster silently drops other members'
/// messages at that member, since an unknown group DID routes nowhere and the frame is ACKed and
/// lost. An unconfirmed accept starts at once, since its scanner may already show the chat as
/// live, but beside the rosters: it waits up to 10 s for the mediator's confirmation, and must not
/// hold them back.
///
/// The settle delay runs on a `TestClock`, so it is virtual time. The user stays logged out, so the
/// connect path stays idle and only `isConnected` drives the sweep. Where Android mocks the sweep's
/// use cases, which are final classes here, the real ones run over
/// `SocketSessionFakes`, and each step shows as its first read: the rosters as
/// `getGroupsWithPendingRoster()`, the failed messages as `getFailedMessages()`, the accepts as
/// `resumeUnconfirmedAccepts` and the foreground watcher as a reader of `AppVisibility.starts`.
@Suite(.timeLimit(.minutes(1)))
final class WebSocketInitializerOutboxSweepTests {
  private let fixture = InitializerFixture()
  private let initializer: WebSocketInitializer

  init() {
    initializer = fixture.makeInitializer()
  }

  deinit {
    initializer.cleanup()
  }

  @Test("should replay queued rosters before the message outbox once the connection settles")
  func rostersBeforeMessages() async throws {
    // Given
    let steps = recordSteps()
    initializer.start()

    // When the connection authenticates and holds
    try await fixture.authenticate()

    // Then nothing replays inside the settle delay
    fixture.advance(1_999)
    fixture.expectSettleDelayParked(until: 2_000)
    #expect(fixture.acceptResumes == 0)
    #expect(steps.events == [])

    // And after it, rosters go ahead of messages, and unconfirmed accepts are resumed too
    fixture.advance(2)
    try await fixture.waitFor("no sweep") {
      steps.events.count == 2 && fixture.acceptResumes == 1
    }
    #expect(steps.events == ["rosters", "messages"])
  }

  @Test("should send the chat timers owed after the rosters and before the failed messages")
  func controlOutboxBetweenRostersAndMessages() async throws {
    // Given
    let steps = recordSteps()
    fixture.fakes.controlOutbox.stub {
      $0.flush = {
        steps.record("control")
        return ControlFlushSummary(sent: 0, dropped: 0, owed: 0)
      }
    }
    initializer.start()

    // When the connection authenticates and holds past the settle delay
    try await fixture.authenticate()
    fixture.advance(2_001)

    // Then
    try await fixture.waitFor("no sweep") { steps.events.count == 3 }
    #expect(steps.events == ["rosters", "control", "messages"])
  }

  @Test(
    "should send the chat timers owed again each time a ratchet session is ready, and on its own link what a mailbox's pair was owed",
    arguments: [
      (nil, 1),
      (RatchetPair(ourDid: "did:peer:2.EzOurs", peerDid: "did:peer:2.EzPeer"), 1),
    ] as [(RatchetPair?, Int)])
  func controlOutboxOnASession(pair: RatchetPair?, passes: Int) async throws {
    // A pair of a mailbox is its reader's alone, on that mailbox's link
    // Given a connection that holds, with the ratchet's flush parked on it and the reader of the
    // mailboxes' sessions up
    try await fixture.fakes.signIn()
    initializer.start()
    try await fixture.waitFor("no reader of mailbox sessions") {
      fixture.fakes.ratchetSessions.mailboxReaders == 1
    }
    try await fixture.authenticate()
    fixture.advance(2_001)
    try await fixture.waitFor("no ratchet flush") { fixture.fakes.ratchetSessions.flushes == 1 }
    try await fixture.waitFor("no first control flush") {
      fixture.fakes.controlOutbox.flushCount >= 1
    }
    let before = fixture.fakes.controlOutbox.flushCount

    // When a session arrives
    await fixture.fakes.ratchetSessions.sessionReady(pair)

    // Then a control frame that found none goes now
    #expect(fixture.fakes.controlOutbox.flushCount == before + passes)
  }

  @Test("should not hold the roster and message replay back behind an unconfirmed accept")
  func acceptDoesNotHoldTheReplayBack() async throws {
    // Given an accept whose barrier ACK is slow to come back: a device thawing with a decode
    // backlog can take the whole confirmation budget
    let barrier = TestGate()
    fixture.fakes.invites.stub {
      $0.resumeUnconfirmedAccepts = { _ in
        try await barrier.wait()
        return 0
      }
    }
    let steps = recordSteps()
    initializer.start()

    // When the connection authenticates and holds past the settle delay
    try await fixture.authenticate()
    fixture.advance(2_001)

    // Then rosters and messages go out while the accept is still waiting
    try await fixture.waitFor("the replay waited for the accept") { steps.events.count == 2 }
    #expect(fixture.acceptResumes == 1)
    #expect(steps.events == ["rosters", "messages"])
  }

  @Test("should cancel an in-flight accept resume when the connection drops")
  func dropCancelsTheAcceptResume() async throws {
    // Given an accept resume still waiting on the mediator when the connection goes away
    let interrupted = StateValue(false)
    fixture.fakes.invites.stub {
      $0.resumeUnconfirmedAccepts = { _ in
        do {
          try await awaitCancellation()
        } catch {
          interrupted.value = true
          throw error
        }
      }
    }
    initializer.start()
    try await fixture.authenticate()
    fixture.advance(2_001)
    try await fixture.waitFor("no accept resume") { fixture.acceptResumes == 1 }

    // When the connection drops mid-resume
    fixture.socket.connected = false

    // Then it goes with the rest of the sweep rather than outliving the connection it was for
    try await fixture.waitFor("The in-flight accept resume was cancelled") { interrupted.value }
  }

  @Test(
    "should watch for the foreground to replay what the outbox deferred, while the connection holds"
  )
  func watchesTheForegroundWhileTheConnectionHolds() async throws {
    // Given a watcher that runs until it is cancelled
    let visibility = fixture.fakes.visibility
    initializer.start()

    // When the connection authenticates and holds past the settle delay
    try await fixture.authenticate()
    fixture.advance(2_001)

    // Then it watches beside the sweep
    try await fixture.waitFor("no watcher") {
      fixture.fakes.messages.calls.contains(.getFailedMessages) && visibility.readerCount == 1
    }
    #expect(visibility.readerCount == 1)

    // And it goes with the connection (`docs/protocols/attachments.md`, "Lifetimes")
    fixture.socket.connected = false
    try await fixture.waitFor("The watcher outlived its connection") { visibility.readerCount == 0 }
    #expect(fixture.errorLines == [])
  }

  @Test("should keep retrying accepts for as long as the connection holds")
  func keepsRetryingAcceptsWhileTheConnectionHolds() async throws {
    // Given an accept outbox that waits for unconfirmed accepts until it is cancelled
    let cancelled = StateValue(false)
    fixture.fakes.invites.stub {
      $0.resumeUnconfirmedAccepts = { _ in
        do {
          try await awaitCancellation()
        } catch {
          cancelled.value = true
          throw error
        }
      }
    }
    initializer.start()

    // When the connection authenticates and then holds for a long time
    try await fixture.authenticate()
    fixture.advance(60 * 60 * 1_000)

    // Then the outbox is still running: an accept that goes unconfirmed on this socket is not
    // left for a reconnect that may be hours away
    try await fixture.waitFor("no accept resume") { fixture.acceptResumes == 1 }
    #expect(fixture.fakes.invites.unconfirmedReaderCount == 1)
    #expect(!cancelled.value, "The accept outbox stopped while the connection held")
  }

  @Test("should resume unconfirmed invite accepts on every authenticated connect")
  func resumesAcceptsOnEveryConnect() async throws {
    // Given a connection that authenticates, holds, drops and authenticates again
    let invites = fixture.fakes.invites
    initializer.start()
    try await fixture.authenticate()
    fixture.advance(2_001)
    try await fixture.waitFor("no accept resume") {
      fixture.acceptResumes == 1 && invites.unconfirmedReaderCount == 1
    }
    fixture.socket.connected = false
    try await fixture.waitFor("the sweep outlived its connection") {
      invites.unconfirmedReaderCount == 0
    }

    // When
    try await fixture.authenticate()
    fixture.advance(2_001)

    // Then an accept left unconfirmed by the drop gets another go on the new connection
    try await fixture.waitFor("no second accept resume") { fixture.acceptResumes == 2 }
  }

  @Test("should replay neither outbox while the connection is not authenticated")
  func noReplayWhileNotAuthenticated() async throws {
    // Given
    let steps = recordSteps()
    initializer.start()
    try await fixture.awaitConnectionObservers()

    // When a long time passes on a connection that never authenticates
    fixture.advance(10_000)

    // Then no settle delay starts, and nothing replays
    await fixture.expectNoSettleDelay()
    #expect(fixture.acceptResumes == 0)
    #expect(steps.events == [])
  }

  @Test("should replay neither outbox when the connection falls inside the settle delay")
  func noReplayWhenTheConnectionFallsInsideTheDelay() async throws {
    // Given a connection that authenticates
    let steps = recordSteps()
    initializer.start()
    try await fixture.authenticate()

    // When it drops again before the settle delay is over
    fixture.advance(1_000)
    fixture.socket.connected = false
    try await fixture.waitFor("the settle delay outlived its connection") {
      fixture.clock.sleeperCount == 0
    }
    fixture.advance(5_000)

    // Then no replay starts against a socket that is already gone
    #expect(steps.events == [])
  }

  @Test("should cancel an in-flight message replay when the connection drops")
  func dropCancelsTheMessageReplay() async throws {
    // Given a message replay still running when the connection goes away
    let interrupted = StateValue(false)
    fixture.fakes.messages.stub {
      $0.getFailedMessages = {
        do {
          try await awaitCancellation()
        } catch {
          interrupted.value = true
          throw error
        }
      }
    }
    initializer.start()
    try await fixture.authenticate()
    fixture.advance(2_001)
    try await fixture.waitFor("no message replay") {
      fixture.fakes.messages.calls.contains(.getFailedMessages)
    }

    // When the connection drops mid-replay
    fixture.socket.connected = false

    // Then collectLatest cancels the replay, which is how a drop reaches the sweep's budget
    try await fixture.waitFor("The in-flight replay was cancelled") { interrupted.value }
    #expect(fixture.errorLines == [])
  }

  @Test("should start no sweep while the connection is not authenticated")
  func noSweepWhileNotAuthenticated() async throws {
    // Given
    initializer.start()
    try await fixture.awaitConnectionObservers()

    // When
    fixture.advance(10_000)

    // Then no settle delay starts
    await fixture.expectNoSettleDelay()
  }

  // MARK: - Fixtures

  /// Records the sweep's rosters and failed-message reads, in order, as "rosters" and "messages".
  private func recordSteps() -> Timeline {
    let steps = Timeline()
    fixture.fakes.groups.stub {
      $0.getGroupsWithPendingRoster = {
        steps.record("rosters")
        return []
      }
    }
    fixture.fakes.messages.stub {
      $0.getFailedMessages = {
        steps.record("messages")
        return []
      }
    }
    return steps
  }
}
