import Foundation
import NyxDomain
import NyxFoundation
import NyxNavia
import NyxOnion
import NyxProtocol
import os

/// The dial loop: one connection from dial to AUTH, and the backoff between them.
extension WebSocketManager {
  /// Cancels any pending dial and starts one after `initialDelay`, retrying with backoff until a
  /// socket is opened or the connection is no longer wanted. The caller holds `stateLock`.
  ///
  /// The loop keeps `dialWaitingInBackoff` true exactly while it waits out a delay. Before every
  /// attempt it checks `dialPauseLocked(_:)` and, while paused, ends without attempting and clears
  /// `reconnectJob`, so the report or the foregrounding that ends the pause starts a new dial.
  func startDialLocked(_ state: inout State, initialDelay: Duration) {
    cancelLocked(&state, state.reconnectJob)
    state.dialWaitingInBackoff = initialDelay > .zero
    state.reconnectJob = launchJobLocked(&state) { manager, jobID in
      await manager.runDial(jobID: jobID, initialDelay: initialDelay)
    }
  }

  private func runDial(jobID: UInt64, initialDelay: Duration) async {
    var wait = initialDelay
    while true {
      if wait > .zero {
        do {
          try await clock.sleep(for: wait)
        } catch {
          return
        }
        // A newer dial can cancel this one after the sleep returned but before the lock was free.
        let active = stateLock.withLock { state in
          guard state.activeJobs.contains(jobID) else { return false }
          state.dialWaitingInBackoff = false
          return true
        }
        guard active else { return }
      }
      let proceed = stateLock.withLock { state in
        guard state.activeJobs.contains(jobID) else { return false }
        if let pause = dialPauseLocked(state) {
          log.info(pause)
          state.dialWaitingInBackoff = false
          state.reconnectJob = nil
          state.activeJobs.remove(jobID)
          isDiallingState.set(false)
          return false
        }
        isDiallingState.set(true)
        return true
      }
      guard proceed else { return }
      let attempt = await performConnection(jobID: jobID)
      if attempt == .done { return }
      let next: Duration? = stateLock.withLock { state in
        // A newer dial can cancel this one between its failed attempt and this lock. It reset the
        // backoff, and stepping it here would lengthen its first wait.
        guard state.activeJobs.contains(jobID) else { return nil }
        state.dialWaitingInBackoff = true
        // A dial that only waited for the route dialled nothing, so it is no failed try
        return attempt == .routeNotReady
          ? AppConstants.Mediator.onionTorRetry
          : state.backoff.nextDelay(random: reconnectRandom())
      }
      guard let next else { return }
      log.debug("No socket - retrying in \(Self.milliseconds(next))ms")
      wait = next
    }
  }

  /// What one dial attempt came to.
  private enum DialAttempt {
    /// The dial loop should stop: a socket was opened, the connection is no longer wanted, or the
    /// session is closing after a lock.
    case done
    /// The attempt failed and is retried after the backoff.
    case failed
    /// The route was not up in time; it is asked again without a step of the backoff.
    case routeNotReady
  }

  /// Makes one dial attempt: plans a fresh AUTH and opens a socket, on which the AUTH is built once
  /// the mediator's hello has named the challenge it holds (`authenticate(_:generation:plan:hello:)`).
  private func performConnection(jobID: UInt64) async -> DialAttempt {
    // The dialer makes the dial ready before anything else: the clearnet one refuses a host no pin
    // names, the onion one waits for Tor. The app lock's deadline is read after that wait, in
    // `prepare()`, so a lock that came due while Tor started still wins. An attempt the dialer
    // cannot make is retried on the same route.
    let attempt = stateLock.withLock { Int($0.backoff.attempts) }
    let dial: any MediatorDial
    do {
      guard let prepared = try await dialer.prepare(attempt: attempt) else { return .failed }
      dial = prepared
    } catch {
      return .routeNotReady
    }
    let authenticator = MediatorAuthenticator(
      packer: packer, lockDeadlineCheck: lockDeadlineCheck,
      socketDID: { [weak self] in await self?.getOrGenerateMediatorDID() },
      deviceEpoch: { [deviceEpoch] in try deviceEpoch?.get() },
      mediatorDID: endpoint.mediatorDID, build: buildNumber, clock: clock, newID: newID,
      log: log)
    let plan: MediatorAuthenticator.AuthPlan
    do {
      switch try await authenticator.prepare() {
      case .ready(let prepared): plan = prepared
      case .abandoned: return .done
      case .retry: return .failed
      }
    } catch {
      // Cancelled: a newer dial or disconnect() owns the connection now.
      return .done
    }

    log.info("ATTEMPTING WEBSOCKET CONNECTION")
    return stateLock.withLock { state in
      // A disconnect() that landed after the pack must not be undone by this dial, and a newer
      // dial that replaced this one owns the connection now.
      if state.intentionalDisconnect || !state.activeJobs.contains(jobID) {
        log.info("Connection no longer wanted - dial abandoned")
        return .done
      }
      // The person changed the route while the dial was made ready: the dial is not made on the
      // old one, and the route's change starts its own
      if dial.route != currentRoute {
        log.info("The route changed - dial abandoned")
        return .done
      }
      log.info("Making WebSocket request (\(dial.route) route)")
      Diag.event(.wsDial, (.route, dial.route == .onion ? DiagRoute.onion : DiagRoute.clearnet))
      // Claim a generation before the socket exists, so the socket's events can be told apart
      // from those of a socket that superseded it.
      state.connectionGeneration += 1
      let generation = state.connectionGeneration
      state.clockOffsets[generation] = MediatorClockOffset()
      state.clockOffsets = state.clockOffsets.filter {
        $0.key > generation - Self.retainedClockOffsets
      }
      state.connectionAuth = ConnectionAuth(generation: generation, authMessageID: plan.id)
      let framesReceived = FrameCounter()
      let socket = dial.open()
      state.socket = socket
      state.socketNetworkHandle = state.defaultNetworkHandle
      state.socketFramesReceived = framesReceived
      listen(
        to: socket, generation: generation, plan: plan, route: dial.route,
        framesReceived: framesReceived)
      // This dial is done once the socket is opened, but its job stays active until it returns.
      // A socket that fails at once can reach scheduleReconnectLocked in that gap, and must not
      // mistake this job for a dial still pending.
      if state.reconnectJob?.id == jobID { state.reconnectJob = nil }
      return .done
    }
  }

  /// The route the next dial takes: the person's choice, or the clearnet with no store.
  private var currentRoute: MediatorRoute { routeStore?.route ?? .clearnet }

  /// The socket DID, created by Navia and stored on first use, or nil when it can be neither
  /// read nor generated. A stored DID that cannot be read is not replaced: that would register a
  /// second DID with the mediator.
  private func getOrGenerateMediatorDID() async -> String? {
    let stored: String?
    do {
      stored = try await readSocketDID()
    } catch {
      log.error(
        "Error reading the DID for mediator (\(errorTypeName(error)))")
      return nil
    }
    if let stored { return stored }
    let generated: String
    do {
      generated = try await navia.generateDid(uri: MediatorPlaintext.typeAuth, routingKeys: [])
    } catch {
      log.error("Error generating DID (\(errorTypeName(error)))")
      return nil
    }
    do {
      try await saveSocketDID(generated)
      log.debug("Generated new DID for mediator")
    } catch {
      log.error("Error generating DID (\(errorTypeName(error)))")
    }
    return generated
  }

  /// Reads `socket`'s events in a task of its own, in order. Every event first checks it still
  /// belongs to the current connection: a dead socket's late close must not tear down a live one.
  private func listen(
    to socket: any WebSocketTransport,
    generation: Int,
    plan: MediatorAuthenticator.AuthPlan,
    route: MediatorRoute,
    framesReceived: FrameCounter
  ) {
    // The challenge of this socket's hello, and on the onion route the proof of work it asks for.
    // The first frame of the socket that is one completes it; the frame is the handshake's and is
    // queued for no stage.
    let hello = AsyncOneShot<String>()
    let powOffer = OSAllocatedUnfairLock<PowOffer?>(initialState: nil)
    // Set once this socket's AUTH is on its way: a `closed` refusal is read only after that
    let authSent = OSAllocatedUnfairLock(initialState: false)
    readPauser.attach(socket)
    Task { [weak self] in
      var helloTaken = false
      for await event in socket.events {
        guard let self else { return }
        switch event {
        case .opened:
          onOpen(
            socket, generation: generation, plan: plan, route: route, hello: hello,
            powOffer: powOffer, authSent: authSent)
        case .text(let text):
          if isSuperseded(generation) { continue }
          // Counted on arrival, not on decode: the frame proves the mediator still serves this
          // socket even while a decode stage is still working through the frames ahead of it.
          framesReceived.increment()
          if isOversizedInbound(text) {
            log.error(
              "Inbound frame over the \(AppConstants.WebSocket.maxInboundFrameBytes) byte limit - closing the socket"
            )
            Diag.event(.wsFrameRefused, (.kind, 0), (.reason, 0))
            socket.close(code: Self.closeTooBig, reason: "Frame too big")
            continue
          }
          // The mediator speaks first. Only the first frame that is a hello counts, and it goes no
          // further than the AUTH waiting for it, so a later frame of that shape finds the decode
          // stages and fails their unpack.
          if !helloTaken, let challenge = MediatorDirectFrame.helloChallengeOf(text) {
            helloTaken = true
            log.debug("Mediator hello received")
            powOffer.withLock { $0 = MediatorDirectFrame.helloPowOf(text) }
            hello.complete(challenge)
            continue
          }
          // The mediator answers the AUTH of a closed DID with its closing, before it ACKs anything
          if authSent.withLock({ $0 }), !authenticatedOn(generation),
            let closing = MediatorDirectFrame.closingOf(text)
          {
            let refusal = closedRefusal
            Task { await refusal.take(did: plan.did, closing: closing) }
            continue
          }
          // The onion listener answers an AUTH whose proof is too cheap, or none, with this one
          // plaintext word, before it ACKs anything
          if route == .onion, text == Self.powRequired, !authenticatedOn(generation) {
            Diag.event(.wsAuthRefused, (.reason, Self.authPowRequired))
            onPowRequired(socket, generation: generation)
            continue
          }
          log.info("RECEIVED MESSAGE - Length: \(text.utf16.count)")
          if text.utf16.count > 10_000 {
            log.warning("Unusually large message received: \(text.utf16.count) bytes")
          }
          onInboundFrame(text, generation: generation)
        case .closed(let code, _):
          if isSuperseded(generation) {
            log.info("Ignoring onClosed from a superseded connection")
            continue
          }
          log.error("WEBSOCKET CLOSED - Code: \(code)")
          Diag.event(.wsClose, (.close, code), (.by, 0))
          if code == Self.closeSuperseded { onSuperseded() }
          log.error("Connection was lost! Will attempt reconnect...")
          handleDisconnection(generation: generation)
        case .failed(let reason):
          if isSuperseded(generation) {
            log.info("Ignoring onFailure from a superseded connection")
            continue
          }
          log.error("WEBSOCKET FAILURE - Error: \(reason)")
          Diag.event(.wsClose, (.close, Self.abnormalClose), (.by, 0))
          handleDisconnection(generation: generation)
        }
      }
    }
  }

  /// The counter that answers the onion hello's proof-of-work offer for `did`, at the cheaper bits
  /// once the mediator has accepted this account over the onion route and the dearer ones before
  /// that (`MediatorRouteStore.onionEstablished`); nil when the hello offers none this client
  /// answers (another algorithm, more than `AppConstants.Whistle.powMaxBits` bits), the search does
  /// not finish within `AppConstants.Whistle.powDeadline` or it fails. The attempt then ends as a
  /// failed AUTH and is redialled with the backoff.
  private func solveOnionProof(offer: PowOffer?, challenge: String, did: String) async -> UInt64? {
    guard let offer, offer.alg == Self.powAlgorithm,
      max(offer.bitsKnown, offer.bitsNew) <= AppConstants.Whistle.powMaxBits
    else {
      log.warning(
        "An onion hello asked for a proof of work this client does not give - not answered")
      return nil
    }
    guard let solver = powSolver, let nonce = Base64Url.decode(challenge) else { return nil }
    let bits = routeStore?.onionEstablished == true ? offer.bitsKnown : offer.bitsNew
    do {
      return try await withTimeoutOrNil(AppConstants.Whistle.powDeadline, clock: clock) {
        try await solver.solve(nonce: nonce, did: did, bits: bits)
      }
    } catch is CancellationError {
      return nil
    } catch {
      log.warning("The proof of work failed (\(errorTypeName(error)))")
      return nil
    }
  }

  /// The onion listener asked for a dearer proof of work than the one the AUTH of the connection
  /// of `generation` carried: the account is no longer known to it as one it has seen. The mark
  /// that it had accepted this account is cleared, and the first such answer redials at once, with
  /// the dearer proof; a second one before a connection authenticates goes through the backoff
  /// like any failure.
  private func onPowRequired(_ socket: any WebSocketTransport, generation: Int) {
    let persist = stateLock.withLock { state -> Bool in
      if state.intentionalDisconnect || state.connectionGeneration != generation { return false }
      let persist = routeStore?.markOnionEstablished(false) ?? false
      if !state.powRedialed {
        state.powRedialed = true
        forceReconnectLocked(
          &state, expectedGeneration: generation,
          reason: "The onion listener asked for a proof of work", cancelSocket: true)
      } else {
        socket.cancel()
        handleDisconnectionLocked(&state, generation: generation)
      }
      return persist
    }
    if persist { routeStore?.persistOnionEstablished() }
  }

  /// The device clock's lead over the mediator's on the connection of `generation`: it moves the
  /// `received_at` of an inbound frame onto the device clock, so a reply cannot sort above the
  /// message it answers. Created when the connection is dialled and seeded by the upgrade reply's
  /// `Date`; a generation nobody dialled, or one long gone, starts a fresh estimate.
  func clockOffset(of generation: Int) -> MediatorClockOffset {
    stateLock.withLock { state in
      if let offset = state.clockOffsets[generation] { return offset }
      let offset = MediatorClockOffset()
      state.clockOffsets[generation] = offset
      return offset
    }
  }

  /// True once a newer dial or `disconnect()` has superseded the connection of `generation`.
  func isSuperseded(_ generation: Int) -> Bool {
    stateLock.withLock { $0.connectionGeneration != generation }
  }

  private func onOpen(
    _ socket: any WebSocketTransport, generation: Int, plan: MediatorAuthenticator.AuthPlan,
    route: MediatorRoute, hello: AsyncOneShot<String>, powOffer: OSAllocatedUnfairLock<PowOffer?>,
    authSent: OSAllocatedUnfairLock<Bool>
  ) {
    // Checked and marked open under the lock, so a redial that lands in between cannot be
    // followed by this retired socket reporting itself open.
    let superseded = stateLock.withLock { state in
      let superseded = state.connectionGeneration != generation
      if !superseded { isSocketOpenState.set(true) }
      return superseded
    }
    if superseded {
      log.warning("Ignoring onOpen from a superseded connection")
      socket.close(code: 1000, reason: "Superseded by a newer connection")
      return
    }
    log.info("WEBSOCKET TRANSPORT OPEN - Waiting for the mediator's hello")
    Diag.event(.wsOpen)
    // The mediator's own clock reading, before any queued frame can mislead the estimate; a reply
    // with no readable Date leaves no estimate
    if let serverTime = socket.upgradeDateMillis {
      let now = wallClock.currentTimeMillis
      clockOffset(of: generation).seed(serverTime: serverTime, now: now)
      noteMediatorDate(serverTime, now: now)
    }
    // The listener carries on reading, as the hello and the AUTH ACK arrive on it.
    Task { [weak self] in
      await self?.authenticate(
        socket, generation: generation, plan: plan, route: route, hello: hello,
        powOffer: powOffer, authSent: authSent)
    }
  }

  /// Raises `clockFault` when the mediator's `Date` (`serverTime`) and this device's clock (`now`)
  /// are further apart than `AppConstants.WebSocket.clockFaultSkew`. A phone more than a day ahead
  /// has every frame dropped by the mediator, its AUTH included, and one more than 30 days behind
  /// has an AUTH that is already expired, so neither receives a frame that fails the time check;
  /// the header is the evidence that does not need one. A close clock changes nothing: the next
  /// frame that unpacks lowers the fault.
  private func noteMediatorDate(_ serverTime: Int64, now: Int64) {
    let skew = AppConstants.WebSocket.clockFaultSkew.wholeMilliseconds
    guard abs(now - serverTime) > skew else { return }
    if !clockFaultState.value {
      log.warning("This device's clock looks wrong: it is far from the mediator's")
      Diag.event(.clockSkew, (.bucket, Diag.bucket(Int(abs(now - serverTime) / 1_000))))
    }
    clockFaultState.set(true)
  }

  /// Waits for the mediator's hello on `socket`, writes the AUTH that echoes its challenge and
  /// waits for the mediator to ACK it (`MediatorAuthenticator.authenticate`). The connection
  /// counts as usable only once that ACK lands.
  private func authenticate(
    _ socket: any WebSocketTransport, generation: Int, plan: MediatorAuthenticator.AuthPlan,
    route: MediatorRoute, hello: AsyncOneShot<String>,
    powOffer: OSAllocatedUnfairLock<PowOffer?>, authSent: OSAllocatedUnfairLock<Bool>
  ) async {
    let authenticator = MediatorAuthenticator(
      packer: packer, lockDeadlineCheck: lockDeadlineCheck, socketDID: { nil },
      mediatorDID: endpoint.mediatorDID, build: buildNumber, clock: clock, newID: newID, log: log)
    let onion = route == .onion
    let did = plan.did
    var proof: (@Sendable (String) async -> UInt64?)?
    if onion {
      proof = { @Sendable [weak self] challenge in
        await self?.solveOnionProof(
          offer: powOffer.withLock { $0 }, challenge: challenge, did: did)
      }
    }
    let result: AckResult
    do {
      result = try await authenticator.authenticate(
        plan, on: socket, hello: hello, acks: ackTracker,
        isCurrent: { [weak self] in
          self?.stateLock.withLock { $0.connectionGeneration == generation && $0.socket === socket }
            ?? false
        },
        helloTimeout: onion
          ? AppConstants.Whistle.helloTimeout : AppConstants.Mediator.helloTimeout,
        timeout: onion
          ? AppConstants.Whistle.authAckTimeout : AppConstants.Mediator.authAckTimeout,
        onionProof: proof, onAuthSending: { authSent.withLock { $0 = true } })
    } catch {
      return
    }

    // The wait can span a full disconnect()/connect() cycle or a redial, so ownership is checked
    // again under the lock. The generation alone is not enough: a socket that drops on its own
    // keeps its generation and only loses the socket field.
    let persistEstablished = stateLock.withLock { state -> Bool in
      var persistEstablished = false
      guard state.connectionGeneration == generation, state.socket === socket else {
        log.warning("AUTH result arrived for a superseded connection - discarding")
        socket.close(code: 1000, reason: "Superseded by a newer connection")
        return false
      }
      if result == .acked {
        // The session goes on record first, so whatever reacts to isConnected reads this
        // connection's session, or none from a mediator before navia-server 1.2.8.
        let session =
          state.connectionAuth?.generation == generation ? state.connectionAuth?.session : nil
        controlCorrelator.onAuthenticated(connectionID: generation, session: session)
        // This connection's session decides: a mediator that asks for a newer build than this one
        // says so here, before the first forward is refused.
        state.updateRequiredProbedAtMillis = wallClock.currentTimeMillis
        if let minClient = session?.minClient, minClient > buildNumber {
          updateRequiredState.set(UpdateRequired(minClient: minClient))
          scheduleReleaseProbeLocked(&state, generation: generation)
        } else {
          updateRequiredState.set(nil)
        }
        softUpdateState.set(session.flatMap { SoftUpdate(session: $0, buildNumber: buildNumber) })
        state.authAnchor = AuthAnchor(
          generation: generation, wallMillis: wallClock.currentTimeMillis,
          monotonic: wallClock.monotonicNow)
        if onion {
          // The mediator took this account over the onion route: the next AUTH there offers the
          // cheaper proof, until it asks for the dearer one again
          persistEstablished = routeStore?.markOnionEstablished(true) ?? false
          state.powRedialed = false
          dialer.onAuthenticated()
        }
        isConnectedState.set(true)
        state.backoff.reset()
        log.info("WEBSOCKET AUTHENTICATED - Ready to send and receive")
        log.info(
          session.map { "Mediator session lists \($0.features.count) feature(s)" }
            ?? "No mediator session - no control frame on this connection")
        schedulePruneLocked(&state, generation: generation)
      } else {
        log.error(
          "WEBSOCKET AUTH FAILED (\(MediatorAuthenticator.caseName(of: result))) - dropping socket and retrying"
        )
        let refusal =
          switch result {
          case .timedOut: 0
          case .notConnected: 1
          case .failed: 2
          case .acked, .nacked, .unpaidAgain: 3
          }
        Diag.event(.wsAuthRefused, (.reason, refusal))
        isConnectedState.set(false)
        socket.close(code: 1000, reason: "Authentication not acknowledged")
        // Drive the reconnect here rather than waiting for the close: a socket that never finished
        // opening may never report one.
        handleDisconnectionLocked(&state, generation: generation)
      }
      return persistEstablished
    }
    if persistEstablished { routeStore?.persistOnionEstablished() }
  }

  /// While `updateRequired` is set, redials the connection of `generation` once
  /// `AppConstants.Mediator.releaseProbeInterval` has passed: the new connection's AUTH ACK carries
  /// the mediator's current `min_client`, so a release the user installed meanwhile, or a lowered
  /// value, ends the update screen without a restart. A connection that was replaced, or whose
  /// session no longer asks for an update, stands the probe down. The caller holds `stateLock`.
  func scheduleReleaseProbeLocked(_ state: inout State, generation: Int) {
    cancelLocked(&state, state.releaseProbeJob)
    state.releaseProbeJob = launchJobLocked(&state) { manager, jobID in
      do {
        try await manager.clock.sleep(for: AppConstants.Mediator.releaseProbeInterval)
      } catch {
        return
      }
      manager.stateLock.withLock { state in
        guard state.activeJobs.contains(jobID), manager.updateRequiredState.value != nil else {
          return
        }
        manager.forceReconnectLocked(
          &state, expectedGeneration: generation, reason: "Release probe", cancelSocket: false)
      }
    }
  }

  /// Replaces any pending prune with one that deletes the settled journal rows older than
  /// `AppConstants.WebSocket.inboxJournalRetention` once the connection of `generation` has
  /// stayed authenticated for `AppConstants.WebSocket.inboxJournalPruneSettle`, at most once
  /// per `AppConstants.WebSocket.inboxJournalPruneInterval`. A failed prune is logged by type;
  /// the next authenticated connection tries again.
  private func schedulePruneLocked(_ state: inout State, generation: Int) {
    cancelLocked(&state, state.pruneJob)
    state.pruneJob = launchJobLocked(&state) { manager, _ in
      await manager.prune(generation: generation)
    }
  }

  private func prune(generation: Int) async {
    do {
      try await clock.sleep(for: AppConstants.WebSocket.inboxJournalPruneSettle)
    } catch {
      return
    }
    let current = stateLock.withLock { $0.connectionGeneration == generation }
    guard current && isConnectedState.value else { return }

    let now = wallClock.currentTimeMillis
    let last = stateLock.withLock { $0.lastPruneAtMillis }
    let interval = Self.milliseconds(AppConstants.WebSocket.inboxJournalPruneInterval)
    // A clock that went backwards since the last prune does not hold the next one off.
    if last != 0 && now >= last && now - last < interval { return }

    do {
      let cutoff = now - Self.milliseconds(AppConstants.WebSocket.inboxJournalRetention)
      let pruned = try await inboxJournal().pruneSettled(before: cutoff)
      stateLock.withLock { $0.lastPruneAtMillis = now }
      log.debug("Pruned \(pruned) journal row(s)")
    } catch is CancellationError {
      return
    } catch {
      log.warning("Journal prune failed (\(errorTypeName(error)))")
    }
  }

  /// The mediator closed the connection with 4001: the account moved to a phone with a newer
  /// `device_epoch`. Records it, and stands every dial down for good: no backoff retry, no
  /// liveness redial, no network redial, and `connect()` refuses from now on. Idempotent; the
  /// disconnection that follows finds the intentional flag and schedules nothing.
  ///
  /// The flag is recorded before the state lock is taken: the write is a Keychain write.
  private func onSuperseded() {
    log.warning("Account superseded by another phone - connection stopped for good")
    supersededState?.markSuperseded()
    stateLock.withLock { state in
      state.intentionalDisconnect = true
      isDiallingState.set(false)
      cancelLocked(&state, state.reconnectJob)
      state.reconnectJob = nil
      cancelLocked(&state, state.livenessJob)
      state.livenessJob = nil
      cancelLocked(&state, state.networkRedialJob)
      state.networkRedialJob = nil
    }
  }

  /// Handles the loss of the connection of `generation` and schedules a reconnect.
  private func handleDisconnection(generation: Int) {
    stateLock.withLock { state in handleDisconnectionLocked(&state, generation: generation) }
  }

  /// The callers checked `generation` already, but a redial or a disconnect() can land between
  /// that check and the lock, so it is checked again here.
  private func handleDisconnectionLocked(_ state: inout State, generation: Int) {
    if state.connectionGeneration != generation {
      log.info("Disconnect of a superseded connection - ignored")
      return
    }
    state.socket = nil
    state.socketNetworkHandle = nil
    isConnectedState.set(false)
    isSocketOpenState.set(false)
    ackTracker.failAll(reason: "WebSocket disconnected")
    state.connectionAuth = nil
    // An answer the mediator sent just before it ended the socket is still in the control lane:
    // the waiters fail behind it
    controlCorrelator.onConnectionDropped(connectionID: generation)
    if !endConnection(generation) { controlCorrelator.onConnectionEnded(connectionID: generation) }

    // A close we asked for still reports a close. Reconnecting here would resurrect the socket
    // moments after logout.
    if state.intentionalDisconnect {
      log.info("Disconnect was intentional - not scheduling a reconnect")
      return
    }
    scheduleReconnectLocked(&state)
  }

  /// Schedules a dial after the next backoff, unless no connection is wanted or a dial is pending.
  private func scheduleReconnectLocked(_ state: inout State) {
    if state.intentionalDisconnect || state.isActive(state.reconnectJob) { return }
    let delay = state.backoff.nextDelay(random: reconnectRandom())
    log.debug("Scheduling reconnect in \(Self.milliseconds(delay))ms")
    Diag.event(.wsReconnect, (.attempt, Diag.bucket(Int(state.backoff.attempts))))
    startDialLocked(&state, initialDelay: delay)
  }

  /// Retires the socket of `expectedGeneration` and dials a new one at once, with the backoff
  /// reset; nothing happens when no connection is wanted or that connection was replaced already.
  ///
  /// - Parameter cancelSocket: true to drop the old socket at once, for one that stopped answering;
  ///   false to close it gracefully, for one that may still work but sits on a network that is no
  ///   longer the default.
  func forceReconnectLocked(
    _ state: inout State, expectedGeneration: Int, reason: String, cancelSocket: Bool
  ) {
    if state.intentionalDisconnect || state.connectionGeneration != expectedGeneration {
      log.debug("Redial skipped: the connection was replaced or is no longer wanted")
      return
    }
    log.warning("Redialling: \(reason)")
    state.connectionGeneration += 1

    let old = state.socket
    state.socket = nil
    state.socketNetworkHandle = nil
    isConnectedState.set(false)
    isSocketOpenState.set(false)
    ackTracker.failAll(reason: "WebSocket redialled: \(reason)")
    state.connectionAuth = nil
    controlCorrelator.onConnectionEnded(connectionID: expectedGeneration)

    if cancelSocket {
      old?.cancel()
    } else {
      old?.close(code: 1000, reason: reason)
    }

    state.backoff.reset()
    startDialLocked(&state, initialDelay: .zero)
  }
}
