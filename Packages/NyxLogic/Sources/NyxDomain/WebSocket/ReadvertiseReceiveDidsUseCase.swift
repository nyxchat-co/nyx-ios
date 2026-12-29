import NyxFoundation
import NyxProtocol

/// Advertises every DID this device receives on to the mediator again, once per authenticated
/// connect (`docs/protocols/whistles.md`, "Transport: one socket over Tor per whistle"), once more
/// each time push comes back while that connection lists `push/1`, and again
/// each `AppConstants.Mediator.readvertiseInterval` (a day, plus up to an hour at random) while
/// that connection stays up (`readvertiseUntilCancelled()`).
///
/// **A safety net, not a routine need.** The mediator keeps its DID-to-account map (`DIDS_MAP`) in
/// its Postgres-backed store, so a mapping survives restarts, and advertising a DID that is already
/// mapped to this account is a no-op. This pass restores a route in the cases that still lose one:
/// a store reset or migration, a mapping rebound to another account, and an insert that lost a race
/// on the mediator (it relies on the client advertising again on its next reconnect).
///
/// **Daily pass.** The mediator ends a DID's binding 90 days after its last advertise, so a socket
/// that outlives that would stop receiving with nothing on the wire to say so. A connection that
/// stays authenticated repeats the whole pass once a day, with the same frames as the connect-time
/// one, and ends with the connection. Neither pass lists whistle DIDs: each whistle link
/// advertises its DID by authenticating as it on every dial over Tor, and the main socket never
/// carries a whistle DID (`WhistlePacked`). A mailbox DID is left out the same way, though the
/// sources list it: it is told to the mediator by its own link, and an advertise of it on the main
/// socket would tie it to this device's account.
///
/// **Order**, most costly to lose first:
/// 1. the pairwise DID of every unexpired invite this device offered: QR codes a scanner may still
///    answer;
/// 2. our DID on every direct conversation that can still receive, then our group DID in every
///    group.
///
/// A DID that appears in both sources is advertised once, at its first position, and as the
/// invite that listed it there (`docs/protocols/push.md`, "Advertise attributes and hints"). DIDs
/// are told apart by their code units, as Kotlin's map keys are.
///
/// **Attributes.** Each DID goes to the advertise writer with the source that listed it
/// (`AdvertiseRequest.listed`). On a connection whose session lists `push/1` the writer reads that
/// source's inputs (mute, the conversation's state) when it writes the advertise, not when this
/// pass gathered the DIDs, so a change made while the pass runs is not overtaken by it; on any
/// other connection it sends today's advertise.
///
/// **Closing advertises** (`docs/protocols/push.md`, "Advertise attributes and hints"), on a
/// connection whose session lists `push/1` only; on any other the pass is exactly the three sources
/// above. An invite that expired and a PENDING DIRECT row that aged out count as deleted, and
/// nothing else notices either:
/// - the pass first sweeps expired invites (`InviteRepository.sweepExpiredInvites()`), whose
///   closing advertises go out on the advertise writer's own tasks;
/// - last in its order, after every DID that still receives, it advertises our DID on each
///   PENDING DIRECT row that aged out (`MediatorRoutingRepository.agedOutPendingDids()`) as a
///   change (`AdvertiseRequest.changed`), which the writer sends as the closing advertise. A DID
///   another source lists keeps that source.
///
/// **At most `maxInFlight` advertises in flight.** The mediator processes one socket's frames one
/// at a time and queues at most 100 ACKs per socket, dropping any ACK past that. Four keeps the
/// pipeline busy while staying far from that queue. Each advertise waits up to 30 s for its ACK, so
/// the worst case is ceil(N / 4) × 30 s, and only while a connected mediator stalls: a disconnect
/// fails every in-flight wait at once, and the caller abandons the whole pass by cancelling it. A
/// slot is taken before each launch, so advertises are launched in list order: none is launched
/// until every DID ahead of it has been. The child tasks in flight may begin in any order among
/// themselves, so the order above holds window by window: a DID can begin ahead of at most three
/// earlier DIDs, the ones still in flight when it is launched. Once the connection reports down, no
/// new advertise starts; the next connect runs a fresh pass.
///
/// **Never throws**, except to propagate cancellation of the pass. Each source read, and the sweep,
/// is caught on its own on purpose: one unreadable store (a Navia secure-store error, a database
/// failure) must not cost the other sources their routes. The initializer that calls this keeps its
/// own catch as a backstop. A failed or throwing advertise is counted and the others carry on.
///
/// Logs counts only. Which DIDs one device receives on is exactly the linkage no log may carry.
public struct ReadvertiseReceiveDidsUseCase: NoParamsUseCase {
  /// Outcome of one pass.
  public struct Summary: Sendable, Hashable {
    /// Distinct DIDs gathered from every readable source.
    public let total: Int
    /// Advertises that did not end in the mediator's ACK.
    public let failed: Int
    /// DIDs left unadvertised because the connection went down first.
    public let skipped: Int

    public init(total: Int, failed: Int, skipped: Int) {
      self.total = total
      self.failed = failed
      self.skipped = skipped
    }
  }

  /// See the type's documentation: the mediator handles one socket's frames serially.
  static let maxInFlight = 4

  private static let sourceInvite = "invite"
  private static let sourceConversation = "conversation"
  private static let sourceAgedOut = "aged-out pending"
  private static let sourceMovingBack = "moving-back"
  private static let sourceUnanswered = "unanswered invite"
  private static let unansweredInterval: Duration = .seconds(60 * 60)

  private let inviteRepository: any InviteRepository
  private let mediatorRoutingRepository: any MediatorRoutingRepository
  private let webSocketRepository: any WebSocketRepository
  private let pushRegistration: any PushRegistrationRepository
  private let mailboxRegistry: any MailboxRegistry
  private let mainSocketDemandChanged: @Sendable () async -> Void
  private let clock: any NyxClock
  private let sleeper: any Clock<Duration>
  private let drainSleeper: any Clock<Duration>
  private let jitter: @Sendable () -> Duration
  private let log: NyxLog

  /// How much a daily pass is put off by at most, drawn at random, so devices do not align.
  static func randomJitter() -> Duration {
    let bound = AppConstants.Mediator.readvertiseJitter.wholeMilliseconds
    return .milliseconds(Int64.random(in: 0..<bound))
  }

  public init(
    inviteRepository: any InviteRepository,
    mediatorRoutingRepository: any MediatorRoutingRepository,
    webSocketRepository: any WebSocketRepository,
    pushRegistration: any PushRegistrationRepository,
    mailboxRegistry: any MailboxRegistry,
    mainSocketDemandChanged: @escaping @Sendable () async -> Void = {}
  ) {
    self.init(
      inviteRepository: inviteRepository,
      mediatorRoutingRepository: mediatorRoutingRepository,
      webSocketRepository: webSocketRepository,
      pushRegistration: pushRegistration, mailboxRegistry: mailboxRegistry,
      mainSocketDemandChanged: mainSocketDemandChanged, log: NyxLog(.websocket))
  }

  init(
    inviteRepository: any InviteRepository,
    mediatorRoutingRepository: any MediatorRoutingRepository,
    webSocketRepository: any WebSocketRepository,
    pushRegistration: any PushRegistrationRepository,
    mailboxRegistry: any MailboxRegistry,
    mainSocketDemandChanged: @escaping @Sendable () async -> Void = {},
    clock: any NyxClock = SystemClock(),
    sleeper: any Clock<Duration> = ContinuousClock(),
    drainSleeper: any Clock<Duration> = ContinuousClock(),
    jitter: @escaping @Sendable () -> Duration = ReadvertiseReceiveDidsUseCase.randomJitter,
    log: NyxLog
  ) {
    self.inviteRepository = inviteRepository
    self.mediatorRoutingRepository = mediatorRoutingRepository
    self.webSocketRepository = webSocketRepository
    self.pushRegistration = pushRegistration
    self.mailboxRegistry = mailboxRegistry
    self.mainSocketDemandChanged = mainSocketDemandChanged
    self.clock = clock
    self.sleeper = sleeper
    self.drainSleeper = drainSleeper
    self.jitter = jitter
    self.log = log
  }

  /// One pass.
  ///
  /// - Throws: `CancellationError` only, when the pass is cancelled; the advertises in flight are
  ///   cancelled with it and no further one starts.
  public func callAsFunction() async throws -> Summary {
    // Closing advertises exist only where advertises carry attributes (see the type's docs)
    let withAttributes = mediatorRoutingRepository.advertisesAttributes()
    if withAttributes { try await sweepExpiredInvites() }

    // First source wins: an invite's DID is advertised as an invite's, whatever else lists it
    // (`docs/protocols/push.md`, "Advertise attributes and hints"). A whistle DID is never
    // advertised: no source lists one
    let inviteDids = try await source(Self.sourceInvite) {
      try await inviteRepository.pendingInviteDids()
    }
    let conversationDids = try await source(Self.sourceConversation) {
      try await mediatorRoutingRepository.conversationReceiveDids()
    }
    // Unlike a source, an unreadable mailbox registry stops the pass: a DID that cannot be told
    // from a mailbox is not advertised
    let mailboxDids: Set<CodeUnitKey>
    do {
      mailboxDids = Set(try await mailboxRegistry.mailboxDids().map(CodeUnitKey.init))
    } catch {
      if error is CancellationError { try Task.checkCancellation() }
      log.warning("Could not read the mailbox DIDs, nothing is advertised: \(errorTypeName(error))")
      return Summary(total: 0, failed: 0, skipped: 0)
    }
    var dids: [(did: String, request: AdvertiseRequest)] = []
    var listed = mailboxDids
    func list(_ sourceDids: [String], as request: AdvertiseRequest) {
      for did in sourceDids where !did.isBlank && listed.insert(CodeUnitKey(did)).inserted {
        dids.append((did, request))
      }
    }
    list(inviteDids, as: .listed(.invite))
    list(conversationDids, as: .listed(.conversation))
    // The new DID of a chat that moves back to the main account takes the chat's attributes before
    // the chat names it
    let movingBack = try await source(Self.sourceMovingBack) {
      try await mailboxRegistry.movingBackDids()
    }
    list(movingBack, as: .listed(.conversation))
    if withAttributes {
      let agedOut = try await source(Self.sourceAgedOut) {
        try await mediatorRoutingRepository.agedOutPendingDids()
      }
      list(agedOut, as: .changed)
    }
    if dids.isEmpty { return Summary(total: 0, failed: 0, skipped: 0) }

    let (started, failed) = try await withThrowingTaskGroup(of: Bool.self) { group in
      var started = 0
      var failed = 0
      var inFlight = 0
      for (did, request) in dids {
        // The slot comes before the launch, so DIDs launch in list order and the priority holds
        // window by window (see the type's documentation).
        if inFlight == Self.maxInFlight {
          if try await group.next() == false { failed += 1 }
          inFlight -= 1
        }
        try Task.checkCancellation()
        guard webSocketRepository.isConnected else { break }
        started += 1
        inFlight += 1
        group.addTask {
          try Task.checkCancellation()
          return try await advertise(did, request: request)
        }
      }
      for try await acked in group where !acked { failed += 1 }
      return (started, failed)
    }

    let summary = Summary(total: dids.count, failed: failed, skipped: dids.count - started)
    let message =
      "Re-advertised \(started - summary.failed)/\(summary.total) receive DID(s), "
      + "\(summary.failed) failed, \(summary.skipped) skipped"
    if summary.failed == 0 && summary.skipped == 0 {
      log.debug(message)
    } else {
      log.warning(message)
    }
    return summary
  }

  /// A pass now, then one more each time push comes back
  /// (`PushRegistrationRepository.resumed`) while the connection's session lists
  /// `push/1`, and one more each `AppConstants.Mediator.readvertiseInterval` plus up to
  /// `readvertiseJitter` at random, until the caller cancels it. Meant to run for the life of one
  /// authenticated connection: while the level had no push every advertise carried `wake: []`, and the
  /// pass gives each DID its wake types back without waiting for the next connection
  /// (`docs/protocols/push.md`, "Advertise attributes and hints"). On a connection without `push/1`
  /// no advertise carries a `wake`, so push coming back there runs nothing.
  ///
  /// The cues are taken from before the first pass, so push coming back while that pass runs
  /// gets a pass of its own after it: the first pass may have written some DIDs before the level
  /// moved. Passes never overlap, the daily one included, which waits for the pass in hand; cues
  /// that arrive during one are merged into one more (`PushRegistrationRepository.resumed`
  /// keeps them from its access on, merged), as Android's conflated channel merges them.
  ///
  /// The daily pass is timed by the monotonic clock, which keeps counting while the device sleeps.
  ///
  /// - Throws: `CancellationError` once the caller cancels it; it returns only if the repository
  ///   ends the cues.
  public func readvertiseUntilCancelled() async throws {
    let cues = pushRegistration.resumed
    // The daily pass and the pass of a resumption never run beside each other, nor beside the first
    let passes = AsyncLock()
    try await withThrowingTaskGroup(of: Void.self) { group in
      group.addTask {
        while true {
          try await sleeper.sleep(for: AppConstants.Mediator.readvertiseInterval + jitter())
          try await passes.withLock { _ = try await self() }
        }
      }
      group.addTask { try await dropUnansweredInvites() }
      try await passes.withLock { _ = try await self() }
      for await _ in cues where mediatorRoutingRepository.advertisesAttributes() {
        try await passes.withLock { _ = try await self() }
      }
      // The cues end without an error when the task is cancelled.
      try Task.checkCancellation()
      group.cancelAll()
    }
  }

  /// Drops the invites on this connection that nobody answered in time, closes their DIDs and lets
  /// the main socket go if nothing holds it any more (`InviteRepository.dropUnansweredInvites`).
  /// An invite is judged by a moment the connection had been up for, once all that waited at the
  /// mediator then has come (`awaitDrained(since:)`). Runs until cancelled.
  private func dropUnansweredInvites() async throws {
    while true {
      let since = clock.currentTimeMillis
      try await awaitDrained(since: since)
      let dropped = try await source(Self.sourceUnanswered) {
        let mailboxes = Set(try await mailboxRegistry.mailboxDids().map(CodeUnitKey.init))
        return try await inviteRepository.dropUnansweredInvites(since: since) {
          !mailboxes.contains(CodeUnitKey($0))
        }
      }
      for did in dropped { _ = try await advertise(did, request: .changed) }
      // Every time: a DID that is left may have come to only wait. On a task of its own: the
      // disconnect cancels this one
      Task { [mainSocketDemandChanged] in await mainSocketDemandChanged() }
      try await drainSleeper.sleep(for: Self.unansweredInterval)
    }
  }

  /// Returns once the connection has brought all that the mediator held at `since`: it has held for
  /// `Invite.drainSettle`, and either a delivery from after `since` is settled or none has arrived
  /// or been settled for as long. Time the app spent suspended counts towards neither.
  private func awaitDrained(since: Int64) async throws {
    let step = AppConstants.Invite.drainStep
    let settle = AppConstants.Invite.drainSettle
    var held = Duration.zero
    var quiet = Duration.zero
    var steps = webSocketRepository.queueProgress.steps
    while true {
      let slept = try await drainSleeper.measure { try await drainSleeper.sleep(for: step) }
      let queue = webSocketRepository.queueProgress
      if slept >= step * 2 {
        quiet = .zero
      } else {
        held += step
        quiet = queue.steps == steps ? quiet + step : .zero
      }
      steps = queue.steps
      let caughtUp = queue.settledUntil.map { $0 > since } ?? false
      if quiet >= settle || (caughtUp && held >= settle) { return }
    }
  }

  /// One advertise, reported as ACKed or not. Anything it throws counts as not ACKed, so one
  /// advertise cannot cancel its siblings. A cancellation is rethrown when this pass is being
  /// cancelled; a stray one, such as a timeout leaking out of the advertiser, counts as a failure.
  private func advertise(_ did: String, request: AdvertiseRequest) async throws -> Bool {
    do {
      if case .success = try await mediatorRoutingRepository.advertise(did, request: request) {
        return true
      }
      return false
    } catch is CancellationError {
      try Task.checkCancellation()
      return false
    } catch {
      return false
    }
  }

  /// `InviteRepository.sweepExpiredInvites()`, caught as a source read is (`source`).
  private func sweepExpiredInvites() async throws {
    do {
      try await inviteRepository.sweepExpiredInvites()
    } catch {
      if error is CancellationError { try Task.checkCancellation() }
      log.warning("Could not sweep expired invites: \(errorTypeName(error))")
    }
  }

  /// Reads one source of DIDs; an unreadable source contributes none and the others carry on.
  /// Cancellation follows the same rule as `advertise`. The log names the error type only.
  private func source(
    _ name: String, _ read: () async throws -> [String]
  ) async throws -> [String] {
    do {
      return try await read()
    } catch {
      if error is CancellationError { try Task.checkCancellation() }
      log.warning("Could not read \(name) receive DIDs: \(errorTypeName(error))")
      return []
    }
  }
}
