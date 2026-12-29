import NyxFoundation
import NyxLogicTestSupport
import NyxProtocol
import Testing
import os

@testable import NyxDomain

/// `ReadvertiseReceiveDidsUseCase`: ported from nyx-android's `ReadvertiseReceiveDidsUseCaseTest`.
///
/// The routing repository is the recording fake: the properties worth pinning are about timing (how
/// many advertises are in flight, which ones start after the connection drops or the pass is
/// cancelled), and a fake whose advertises park on per-DID gates makes each of those a plain
/// assertion.
///
/// The advertises in flight begin in any order among themselves, so where Android checks the start
/// order of one pass, the window of four in flight is checked as a set, and each later DID exactly,
/// with the advertises parked on their gates and released one at a time in list order.
@Suite(.timeLimit(.minutes(1)))
struct ReadvertiseReceiveDidsUseCaseTests {
  static let whistle1 = "did:peer:2.Ez6LSwhistle1"
  private static let whistle2 = "did:peer:2.Ez6LSwhistle2"
  private static let invite1 = "did:peer:2.Ez6LSinvite1"
  static let direct1 = "did:peer:2.Ez6LSdirect1"
  private static let mailbox1 = "did:peer:2.Ez6LSmailbox1"
  private static let mailbox2 = "did:peer:2.Ez6LSmailbox2"
  static let group1 = "did:peer:2.Ez6LSgroup1"
  static let movingBack = "did:peer:2.Ez6LSmovingBack"
  private static let agedOut1 = "did:peer:2.Ez6LSagedOut1"
  private static let agedOut2 = "did:peer:2.Ez6LSagedOut2"

  private struct Failure: Error {}

  let inviteRepository = FakeInviteRepository()
  let webSocketRepository = FakeWebSocketRepository()
  private let push = FakePushRegistrationRepository()
  let routing = FakeMediatorRoutingRepository()
  let mailboxes = FakeMailboxRegistry()
  let sink = RecordingLogSink()

  /// The clock the daily pass waits on, and the jitter it adds to the interval: none, so a test
  /// names the instant of each pass.
  private let clock = TestClock()
  private let jitter = OSAllocatedUnfairLock(initialState: Duration.zero)

  var useCase: ReadvertiseReceiveDidsUseCase {
    let jitter = jitter
    return ReadvertiseReceiveDidsUseCase(
      inviteRepository: inviteRepository,
      mediatorRoutingRepository: routing, webSocketRepository: webSocketRepository,
      pushRegistration: push, mailboxRegistry: mailboxes, sleeper: clock,
      jitter: { jitter.withLock { $0 } },
      log: sink.log(.websocket))
  }

  // MARK: What gets advertised

  @Test("should advertise every DID the device receives on")
  func advertisesEveryDid() async throws {
    // Given one DID from each source
    givenSources(
      whistle: [Self.whistle1], invite: [Self.invite1], conversation: [Self.direct1, Self.group1])

    // When
    let summary = try await useCase()

    // Then
    #expect(Set(routing.started) == [Self.whistle1, Self.invite1, Self.direct1, Self.group1])
    #expect(summary == .init(total: 4, failed: 0, skipped: 0))
  }

  @Test("should advertise whistle DIDs first, then pending invite DIDs, then conversation DIDs")
  func advertisesInPriorityOrder() async throws {
    // Given more DIDs than may be in flight at once, so the order survives the cap
    givenSources(
      whistle: [Self.whistle1, Self.whistle2], invite: [Self.invite1],
      conversation: [Self.direct1, Self.group1])

    // When / Then the costliest route to lose comes back first
    _ = try await passInWindows([
      Self.whistle1, Self.whistle2, Self.invite1, Self.direct1, Self.group1,
    ])
  }

  @Test("should advertise a DID that appears in two sources once")
  func advertisesADuplicateOnce() async throws {
    // Given an offered invite whose DID already sits on a direct conversation
    givenSources(invite: [Self.invite1], conversation: [Self.invite1, Self.direct1])

    // When
    let summary = try await useCase()

    // Then it keeps its first position and costs one AUTH
    expectInWindows(routing.started, [Self.invite1, Self.direct1])
    #expect(routing.request(for: Self.invite1) == .listed(.invite))
    #expect(summary.total == 2)
  }

  @Test("should advertise no mailbox DID, whichever source lists it")
  func advertisesNoMailbox() async throws {
    // Given a mailbox among the invites and one among the conversations
    mailboxes.dids = [Self.mailbox1, Self.mailbox2]
    givenSources(
      invite: [Self.mailbox1, Self.invite1], conversation: [Self.mailbox2, Self.direct1])

    // When
    let summary = try await useCase()

    // Then only the main-bound DIDs go on the main socket
    expectInWindows(routing.started, [Self.invite1, Self.direct1])
    #expect(summary.total == 2)
  }

  @Test("should advertise nothing when the mailbox registry cannot be read")
  func advertisesNothingWithoutTheRegistry() async throws {
    // Given a registry that fails, so no DID can be told from a mailbox
    mailboxes.failReads(with: Failure())
    givenSources(invite: [Self.invite1], conversation: [Self.direct1])

    // When
    let summary = try await useCase()

    // Then the pass fails closed
    #expect(routing.started.isEmpty)
    #expect(summary == .init(total: 0, failed: 0, skipped: 0))
  }

  @Test("should advertise each DID as the source that listed it")
  func advertisesEachDidAsItsSource() async throws {
    // Given one DID from each source
    givenSources(
      whistle: [Self.whistle1], invite: [Self.invite1], conversation: [Self.direct1, Self.group1])

    // When
    _ = try await useCase()

    // Then the writer reads each one's attributes from its own source when it writes it
    #expect(routing.request(for: Self.whistle1) == .listed(.invite))
    #expect(routing.request(for: Self.invite1) == .listed(.invite))
    #expect(routing.request(for: Self.direct1) == .listed(.conversation))
    #expect(routing.request(for: Self.group1) == .listed(.conversation))
    #expect(routing.started.count == 4)
  }

  @Test(
    "should advertise the new DID of a chat that moves back to the main account as a conversation")
  func advertisesTheNewDidOfAMoveBack() async throws {
    givenSources(whistle: [], invite: [], conversation: [Self.direct1])
    mailboxes.movingBack = [Self.movingBack]

    _ = try await useCase()

    #expect(routing.request(for: Self.movingBack) == .listed(.conversation))
    #expect(routing.started.count == 2)
  }

  @Test("a DID that the invite source lists is advertised as an invite's whatever else lists it")
  func inviteSourceWins() async throws {
    // Given one DID in all three sources, and one in the invite and conversation sources
    givenSources(
      whistle: [Self.whistle1], invite: [Self.whistle1, Self.invite1],
      conversation: [Self.invite1, Self.whistle1])

    // When
    _ = try await useCase()

    // Then the invite entry wins, so the DID never goes out as class chat (docs/protocols/push.md,
    // "Advertise attributes and hints")
    expectInWindows(routing.started, [Self.whistle1, Self.invite1])
    #expect(routing.request(for: Self.whistle1) == .listed(.invite))
    #expect(routing.request(for: Self.invite1) == .listed(.invite))
  }

  @Test("should advertise nothing when the device receives on no DIDs")
  func advertisesNothingWithoutDids() async throws {
    // When
    let summary = try await useCase()

    // Then
    #expect(routing.started.isEmpty)
    #expect(summary == .init(total: 0, failed: 0, skipped: 0))
  }

  // MARK: Closing advertises (push/1 only)

  @Test("without push-1 the pass sweeps no invite and closes no aged-out DID")
  func withoutPushNoClosing() async throws {
    // Given a connection whose advertises carry no attributes, and an aged-out PENDING DIRECT DID
    givenSources(whistle: [Self.whistle1], conversation: [Self.direct1])
    routing.agedOutDids = [Self.agedOut1]

    // When
    let summary = try await useCase()

    // Then the pass is today's: the three sources and nothing else
    expectInWindows(routing.started, [Self.whistle1, Self.direct1])
    #expect(summary.total == 2)
    #expect(routing.agedOutReads == 0)
    #expect(!inviteRepository.calls.contains(.sweepExpiredInvites))
  }

  @Test("with push-1 the pass sweeps expired invites before it reads the pending ones")
  func withPushSweepsFirst() async throws {
    // Given
    routing.attributes = true
    givenSources(invite: [Self.invite1])

    // When
    _ = try await useCase()

    // Then an invite past its TTL gets its closing advertise from the sweep, on this connection
    #expect(inviteRepository.calls == [.sweepExpiredInvites, .pendingInviteDids])
  }

  @Test("with push-1 the pass closes every aged-out PENDING DIRECT DID, last and as a change")
  func withPushClosesAgedOutDids() async throws {
    // Given one DID from each source, and two aged-out PENDING DIRECT DIDs
    routing.attributes = true
    givenSources(whistle: [Self.whistle1], invite: [Self.invite1], conversation: [Self.direct1])
    routing.agedOutDids = [Self.agedOut1, Self.agedOut2]

    // When / Then they go after every DID that still receives, as changes, which the writer
    // closes
    let summary = try await passInWindows([
      Self.whistle1, Self.invite1, Self.direct1, Self.agedOut1, Self.agedOut2,
    ])
    #expect(routing.request(for: Self.agedOut1) == .changed)
    #expect(routing.request(for: Self.agedOut2) == .changed)
    #expect(summary.total == 5)
  }

  @Test("an aged-out DID that a source still lists keeps that source")
  func agedOutDidKeepsItsSource() async throws {
    // Given a DID both a live conversation and the aged-out list name
    routing.attributes = true
    givenSources(conversation: [Self.direct1])
    routing.agedOutDids = [Self.direct1, Self.agedOut1]

    // When
    _ = try await useCase()

    // Then it is advertised once, as the conversation it still is
    expectInWindows(routing.started, [Self.direct1, Self.agedOut1])
    #expect(routing.request(for: Self.direct1) == .listed(.conversation))
  }

  @Test("a sweep that throws costs the pass nothing")
  func failingSweepCostsNothing() async throws {
    // Given an invite store that fails the sweep
    routing.attributes = true
    inviteRepository.stub { $0.sweepExpiredInvites = { throw TestFailure("store unavailable") } }
    givenSources(invite: [Self.invite1], conversation: [Self.direct1])
    routing.agedOutDids = [Self.agedOut1]

    // When
    let summary = try await useCase()

    // Then
    expectInWindows(routing.started, [Self.invite1, Self.direct1, Self.agedOut1])
    #expect(summary == .init(total: 3, failed: 0, skipped: 0))
  }

  // MARK: Push coming back

  @Test("should run one pass at once for the connection")
  func runsOnePassAtOnce() async throws {
    // Given
    givenSources(whistle: [Self.whistle1], conversation: [Self.direct1])

    // When
    let running = startReadvertising()
    defer { running.cancel() }
    #expect(await waitUntil { passes == 1 })

    // Then
    expectInWindows(routing.started, [Self.whistle1, Self.direct1])
    #expect(routing.conversationReads == 1)
  }

  @Test("push coming back runs exactly one more pass on a push-1 connection")
  func turningOnAgainRunsOneMorePass() async throws {
    // Given the connection's pass is done
    routing.attributes = true
    givenSources(whistle: [Self.whistle1], conversation: [Self.direct1])
    let running = startReadvertising()
    defer { running.cancel() }
    #expect(await waitUntil { passes == 1 })

    // When push comes back
    push.signalResumed()
    #expect(await waitUntil { passes == 2 })

    // Then every DID is advertised once more, so its wake types come back on this connection
    expectInWindows(Array(routing.started.prefix(2)), [Self.whistle1, Self.direct1])
    expectInWindows(Array(routing.started.dropFirst(2)), [Self.whistle1, Self.direct1])
    #expect(routing.conversationReads == 2)
  }

  @Test("push coming back runs no pass without push-1")
  func turningOnAgainWithoutPushRunsNothing() async throws {
    // Given a connection whose advertises carry no wake
    givenSources(conversation: [Self.direct1])
    let running = startReadvertising()
    defer { running.cancel() }
    #expect(await waitUntil { passes == 1 })

    // When
    push.signalResumed()
    // The cue is taken and the connection asked: one check in the pass, one for the cue
    #expect(await waitUntil { routing.attributeChecks == 2 })

    // Then only the connection's own pass ran
    #expect(routing.started == [Self.direct1])
    #expect(routing.conversationReads == 1)
  }

  @Test("push coming back during a pass gets one more pass after it, never beside it")
  func resumedDuringAPassCostsOneMorePass() async throws {
    // Given the connection's pass waiting on the mediator
    routing.attributes = true
    givenSources(conversation: [Self.direct1])
    let gate = routing.gate(Self.direct1)
    routing.outcome = { _ in
      try await gate.wait()
      return .success(())
    }
    let running = startReadvertising()
    defer { running.cancel() }
    #expect(await waitUntil { routing.inFlight == 1 })

    // When push comes back twice meanwhile
    push.signalResumed()
    push.signalResumed()

    // Then no second pass starts beside the first
    #expect(routing.conversationReads == 1)
    #expect(routing.maxInFlight == 1)

    // When the first pass ends
    gate.open()
    #expect(await waitUntil { passes == 2 })

    // Then the two turns cost one more pass, after it
    #expect(routing.conversationReads == 2)
    #expect(routing.started == [Self.direct1, Self.direct1])
    #expect(routing.maxInFlight == 1)
  }

  // MARK: The unanswered invites

  @Test(
    "an invite nobody answered is closed once the connection has settled, and the main socket let go"
  )
  func unansweredInviteLetsTheMainSocketGo() async throws {
    // Given an unanswered invite on the main socket and one on a mailbox
    mailboxes.dids = [Self.direct1]
    let asked = OSAllocatedUnfairLock<[[Bool]]>(initialState: [])
    inviteRepository.stub {
      $0.dropUnansweredInvites = { _, receivedOn in
        let onMain = [receivedOn(Self.invite1), receivedOn(Self.direct1)]
        let first = asked.withLock {
          $0.append(onMain)
          return $0.count == 1
        }
        return first ? [Self.invite1] : []
      }
    }
    let released = OSAllocatedUnfairLock(initialState: 0)
    let settling = TestClock()
    let useCase = ReadvertiseReceiveDidsUseCase(
      inviteRepository: inviteRepository,
      mediatorRoutingRepository: routing, webSocketRepository: webSocketRepository,
      pushRegistration: push, mailboxRegistry: mailboxes,
      mainSocketDemandChanged: { released.withLock { $0 += 1 } },
      clock: ManualClock(wallMillis: 1_000), sleeper: clock, drainSleeper: settling,
      jitter: { .zero }, log: sink.log(.websocket))
    let running = Task { try await useCase.readvertiseUntilCancelled() }
    defer { running.cancel() }
    #expect(await settling.waitForSleepers(1))
    #expect(asked.withLock { $0.isEmpty })

    // When
    await settle(settling)

    // Then
    #expect(await waitUntil { released.withLock { $0 } == 1 })
    #expect(asked.withLock { $0 } == [[true, false]])
    #expect(inviteRepository.calls.contains(.dropUnansweredInvites(since: 1_000)))
    #expect(routing.request(for: Self.invite1) == .changed)

    // A DID that is left may have come to only wait, so the demand is asked again with nothing dropped
    #expect(await settling.waitForSleepers(1))
    settling.advance(by: .seconds(60 * 60))
    await settle(settling)
    #expect(await waitUntil { released.withLock { $0 } == 2 })
  }

  @Test("an unanswered invite waits while the queue is still coming, and through a suspension")
  func unansweredInviteWaitsForTheQueue() async throws {
    // Given a connection that keeps bringing deliveries from before it came up
    let since: Int64 = 1_000
    let settling = TestClock()
    let useCase = ReadvertiseReceiveDidsUseCase(
      inviteRepository: inviteRepository,
      mediatorRoutingRepository: routing, webSocketRepository: webSocketRepository,
      pushRegistration: push, mailboxRegistry: mailboxes, clock: ManualClock(wallMillis: since),
      sleeper: clock, drainSleeper: settling, jitter: { .zero }, log: sink.log(.websocket))
    let running = Task { try await useCase.readvertiseUntilCancelled() }
    defer { running.cancel() }
    var steps = 0
    await settle(settling) {
      steps += 1
      webSocketRepository.queueProgress = QueueProgress(steps: steps, settledUntil: since - 1)
    }

    // When the app is suspended for longer than the queue takes to settle
    #expect(await settling.waitForSleepers(1))
    settling.advance(by: AppConstants.Invite.drainSettle)

    // Then nothing is dropped until a delivery from after the connection came up is settled
    #expect(await settling.waitForSleepers(1))
    #expect(!inviteRepository.calls.contains(.dropUnansweredInvites(since: since)))
    webSocketRepository.queueProgress = QueueProgress(steps: steps + 1, settledUntil: since + 1)
    settling.advance(by: AppConstants.Invite.drainStep)
    #expect(
      await waitUntil {
        inviteRepository.calls.contains(.dropUnansweredInvites(since: since))
      })
  }

  /// Lets `clock` pass the time a quiet connection takes to settle, one look at a time.
  private func settle(_ clock: TestClock, beforeEach look: () -> Void = {}) async {
    for _ in 0..<Int(AppConstants.Invite.drainSettle / AppConstants.Invite.drainStep) {
      #expect(await clock.waitForSleepers(1))
      look()
      clock.advance(by: AppConstants.Invite.drainStep)
    }
  }

  // MARK: The daily pass

  private static let day = Duration.seconds(24 * 60 * 60)
  private static let hour = Duration.seconds(60 * 60)

  @Test("a socket that stays up for 25 hours re-advertises once more")
  func dailyPassRunsAfterADay() async throws {
    // Given the connection's own pass is done, and a jitter of any size
    givenSources(invite: [Self.invite1], conversation: [Self.direct1])
    jitter.withLock { $0 = .seconds(3_599) }
    let running = startReadvertising()
    defer { running.cancel() }
    #expect(await waitUntil { passes == 1 })
    expectInWindows(routing.started, [Self.invite1, Self.direct1])
    #expect(await clock.waitForSleepers(1))

    // When the socket has been up for 25 h, which is past the interval plus its whole jitter
    clock.advance(by: Self.day + Self.hour)

    // Then every DID went out once more, and the next pass is a day away
    #expect(await waitUntil { passes == 2 })
    expectInWindows(Array(routing.started.dropFirst(2)), [Self.invite1, Self.direct1])
    #expect(routing.conversationReads == 2)
    #expect(await clock.waitForSleepers(1))
    #expect(clock.nextDeadline == .at(.seconds(25 * 60 * 60) + Self.day + .seconds(3_599)))
  }

  @Test("the daily pass does not run before the interval and its jitter are up")
  func dailyPassWaitsForTheIntervalAndTheJitter() async throws {
    givenSources(conversation: [Self.direct1])
    jitter.withLock { $0 = .seconds(1_800) }
    let running = startReadvertising()
    defer { running.cancel() }
    #expect(await waitUntil { passes == 1 })
    #expect(await clock.waitForSleepers(1))

    clock.advance(by: Self.day + .seconds(1_800) - .milliseconds(1))

    // Not a millisecond early: the sleeper holds
    #expect(clock.sleeperCount == 1)
    #expect(routing.started == [Self.direct1])

    clock.advance(by: .milliseconds(1))
    #expect(await waitUntil { passes == 2 })
    #expect(routing.started == [Self.direct1, Self.direct1])
  }

  @Test("a socket that stays up for a week re-advertises every day")
  func dailyPassRepeats() async throws {
    givenSources(conversation: [Self.direct1])
    let running = startReadvertising()
    defer { running.cancel() }
    #expect(await waitUntil { passes == 1 })

    for day in 1...7 {
      #expect(await clock.waitForSleepers(1))
      clock.advance(by: Self.day)
      #expect(await waitUntil { passes == day + 1 })
    }

    #expect(routing.conversationReads == 8)
  }

  @Test("the jitter is drawn anew for each pass, between none and an hour")
  func jitterIsDrawnForEachPass() async throws {
    #expect(AppConstants.Mediator.readvertiseJitter == Self.hour)
    let draws = (0..<2_000).map { _ in ReadvertiseReceiveDidsUseCase.randomJitter() }
    #expect(draws.allSatisfy { $0 >= .zero && $0 < Self.hour })
    #expect(Set(draws).count > 1)

    // Each pass asks for its own
    givenSources(conversation: [Self.direct1])
    let asked = OSAllocatedUnfairLock(initialState: 0)
    let useCase = ReadvertiseReceiveDidsUseCase(
      inviteRepository: inviteRepository,
      mediatorRoutingRepository: routing, webSocketRepository: webSocketRepository,
      pushRegistration: push, mailboxRegistry: mailboxes, sleeper: clock,
      jitter: {
        asked.withLock { $0 += 1 }
        return .zero
      }, log: sink.log(.websocket))
    let running = Task { try await useCase.readvertiseUntilCancelled() }
    defer { running.cancel() }
    #expect(await waitUntil { passes == 1 })
    #expect(await clock.waitForSleepers(1))
    clock.advance(by: Self.day)
    #expect(await waitUntil { passes == 2 })
    #expect(await clock.waitForSleepers(1))

    #expect(asked.withLock { $0 } == 2)
  }

  @Test("a disconnect cancels the daily pass")
  func disconnectCancelsTheDailyPass() async throws {
    // Given a connection's run, as the initializer cancels it when the connection ends
    givenSources(conversation: [Self.direct1])
    let running = startReadvertising()
    #expect(await waitUntil { passes == 1 })
    #expect(await clock.waitForSleepers(1))

    // When the connection ends and a week goes by
    running.cancel()
    await #expect(throws: CancellationError.self) { try await running.value }
    #expect(clock.sleeperCount == 0)
    clock.advance(by: .seconds(7 * 24 * 60 * 60))

    // Then nothing but the connect-time pass was sent
    #expect(routing.started == [Self.direct1])
    #expect(passes == 1)
  }

  @Test("a run that ends because its cues ended takes the daily pass with it")
  func endedCuesEndTheDailyPass() async throws {
    givenSources(conversation: [Self.direct1])
    let running = startReadvertising()
    defer { running.cancel() }
    #expect(await waitUntil { passes == 1 })
    #expect(await waitUntil { push.resumedReaderCount == 1 })

    push.endCues()
    try await running.value

    #expect(await waitUntil { clock.sleeperCount == 0 })
    clock.advance(by: .seconds(7 * 24 * 60 * 60))
    #expect(routing.started == [Self.direct1])
  }

  @Test("the daily pass lists what the connect-time pass does, and no DID that no source lists")
  func dailyPassListsTheSameSources() async throws {
    // Given every source, and a whistle DID no source lists
    givenSources(invite: [Self.invite1], conversation: [Self.direct1, Self.group1])
    let running = startReadvertising()
    defer { running.cancel() }
    #expect(await waitUntil { passes == 1 })
    #expect(await clock.waitForSleepers(1))

    clock.advance(by: .seconds(3 * 25 * 60 * 60))
    #expect(await waitUntil { passes == 2 })

    // Then the second pass sent the same three, as the same sources, and nothing else
    let first = Set(routing.started.prefix(3))
    #expect(first == [Self.invite1, Self.direct1, Self.group1])
    #expect(Set(routing.started.dropFirst(3)) == first)
    #expect(routing.started.count == 6)
    #expect(!routing.started.contains(Self.whistle1))
    #expect(routing.request(for: Self.invite1) == .listed(.invite))
  }

  @Test("the daily pass waits for the pass in hand, never running beside it")
  func dailyPassWaitsForThePassInHand() async throws {
    // Given the connect-time pass parked on the mediator past the day
    givenSources(conversation: [Self.direct1])
    let gate = routing.gate(Self.direct1)
    routing.outcome = { _ in
      try await gate.wait()
      return .success(())
    }
    let running = startReadvertising()
    defer { running.cancel() }
    #expect(await waitUntil { routing.inFlight == 1 })
    #expect(await clock.waitForSleepers(1))
    clock.advance(by: Self.day)

    // Then the daily pass is due and has not started beside it: a pass beside it would be in flight
    // within the wait
    #expect(await waitUntil { clock.sleeperCount == 0 })
    #expect(!(await waitUntil(timeout: .milliseconds(200)) { routing.maxInFlight > 1 }))
    #expect(routing.conversationReads == 1)

    // When the first pass ends
    gate.open()

    // Then the daily one follows
    #expect(await waitUntil { passes == 2 })
    #expect(routing.conversationReads == 2)
    #expect(routing.maxInFlight == 1)
  }

  @Test("a switch turned on during the daily pass gets its pass after it, never beside it")
  func switchDuringTheDailyPass() async throws {
    // Given the daily pass parked on the mediator, the connect-time pass done
    routing.attributes = true
    givenSources(conversation: [Self.direct1])
    let gate = routing.gate(Self.direct1)
    let routing = routing
    routing.outcome = { _ in
      if routing.conversationReads >= 2 { try await gate.wait() }
      return .success(())
    }
    let running = startReadvertising()
    defer { running.cancel() }
    #expect(await waitUntil { passes == 1 })
    #expect(await clock.waitForSleepers(1))
    clock.advance(by: Self.day)
    #expect(await waitUntil { routing.inFlight == 1 })
    #expect(routing.conversationReads == 2)

    // When push comes back meanwhile
    push.signalResumed()

    // Then no pass starts beside the daily one
    #expect(await waitUntil { routing.attributeChecks >= 2 })
    #expect(!(await waitUntil(timeout: .milliseconds(200)) { routing.maxInFlight > 1 }))
    #expect(routing.conversationReads == 2)

    // When the daily pass ends
    gate.open()

    // Then the switch's pass follows
    #expect(await waitUntil { routing.conversationReads == 3 })
    #expect(routing.maxInFlight == 1)
  }

  // MARK: Failures stay contained

  @Test("should keep advertising after one DID fails")
  func keepsAdvertisingAfterAFailure() async throws {
    // Given the mediator never ACKs the first DID
    givenSources(whistle: [Self.whistle1], conversation: [Self.direct1, Self.group1])
    routing.outcome = { did in
      did == Self.whistle1
        ? .error(.networkError(message: "Timeout waiting for server ACK")) : .success(())
    }

    // When
    let summary = try await useCase()

    // Then one unreachable DID costs the others nothing
    expectInWindows(routing.started, [Self.whistle1, Self.direct1, Self.group1])
    #expect(summary == .init(total: 3, failed: 1, skipped: 0))
  }

  @Test("should keep advertising the other DIDs when one advertise throws")
  func keepsAdvertisingAfterAThrow() async throws {
    // Given an advertiser that throws for the first DID instead of returning an error
    givenSources(whistle: [Self.whistle1], conversation: [Self.direct1, Self.group1])
    routing.outcome = { did in
      if did == Self.whistle1 { throw TestFailure("advertiser broke") }
      return .success(())
    }

    // When
    let summary = try await useCase()

    // Then the throw is counted and does not cancel its siblings or escape the pass
    expectInWindows(routing.started, [Self.whistle1, Self.direct1, Self.group1])
    #expect(summary == .init(total: 3, failed: 1, skipped: 0))
  }

  @Test("should count a stray cancellation from an advertise as a failure")
  func strayCancellationIsAFailure() async throws {
    // Given an advertiser that leaks a timeout-style cancellation while the pass is still live
    givenSources(whistle: [Self.whistle1], conversation: [Self.direct1])
    routing.outcome = { did in
      if did == Self.whistle1 { throw CancellationError() }
      return .success(())
    }

    // When
    let summary = try await useCase()

    // Then
    expectInWindows(routing.started, [Self.whistle1, Self.direct1])
    #expect(summary == .init(total: 2, failed: 1, skipped: 0))
  }

  @Test("should keep going when one source cannot be read")
  func keepsGoingWhenASourceFails() async throws {
    // Given an unreadable invite store
    inviteRepository.stub { $0.pendingInviteDids = { throw TestFailure("store unavailable") } }
    givenSources(conversation: [Self.direct1])

    // When
    let summary = try await useCase()

    // Then conversations still get their routes back
    expectInWindows(routing.started, [Self.direct1])
    #expect(summary == .init(total: 1, failed: 0, skipped: 0))
  }

  @Test("should keep going when the conversation source cannot be read")
  func keepsGoingWhenTheConversationSourceFails() async throws {
    // Given an unreadable database
    givenSources(whistle: [Self.whistle1], invite: [Self.invite1])
    routing.conversationFailure = TestFailure("database closed")

    // When
    let summary = try await useCase()

    // Then
    expectInWindows(routing.started, [Self.whistle1, Self.invite1])
    #expect(summary.total == 2)
  }
}
