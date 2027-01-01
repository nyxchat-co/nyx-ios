import Foundation
import NyxDomain
import NyxFoundation
import NyxNavia
import NyxProtocol
import os

/// `RatchetSessions` over `RatchetService`, the message outbox and the peer directory.
///
/// A resend of history is sent to a peer at most once in `AppConstants.Ratchet.resendMinInterval`:
/// an `init` is taken whenever it is newer than the last, and each one that asks for a resend would
/// otherwise cost the device the whole of it again. The debt stays in the database
/// (`RatchetService.owedWork()`) and is served when the time is up, so nothing is dropped, only
/// spread out. The last resend of each pair is kept in memory: a new process starts over.
public final class RatchetSessionsImpl: RatchetSessions, Sendable {
  private let service: @Sendable () -> RatchetService
  private let messages: @Sendable () -> any MessageRepository
  private let directory: any RatchetPeerDirectory
  private let initSender: @Sendable () -> any RatchetHelloSending
  private let control: @Sendable () -> any ControlOutboxRepository
  private let parkSpare: @Sendable (_ ourDid: String, _ peerDid: String) async -> Void
  private let isMain: @Sendable () async -> Bool
  private let isolated: any IsolatedMailboxes
  private let ownRootNaming: @Sendable (_ did: String) async -> String?
  private let firstWriteHeld: @Sendable (_ ourDid: String) async -> Bool
  private let firstWriteAsked: @Sendable (_ ourDid: String) async -> Void
  private let movedBack: @Sendable (_ ourDid: String) -> Void
  private let forgetMarks: @Sendable (_ did: String) async -> Void
  private let backupOutdated: @Sendable () -> Void
  private let introductions: (@Sendable () -> Introductions)?
  private let clock: any NyxClock
  private let sleeper: any Clock<Duration>
  private let log = NyxLog(.navia)

  /// A pair younger than this is asked again every `initFailedMinInterval`; an older one waits
  /// `oldPairInterval`, so a restored device does not wake every old peer on each connect.
  static let youngPairAge: Duration = .seconds(24 * 60 * 60)
  static let oldPairInterval: Duration = .seconds(7 * 24 * 60 * 60)

  /// When the last resend of history to each pair started and was done.
  private let resentAt = OSAllocatedUnfairLock(initialState: [RatchetPair: Int64]())

  /// Held while a pair is served, so the connection's pass and a deferred one never send the same
  /// debt twice.
  private let serving = AsyncLock()

  /// - Parameters:
  ///   - control: owes a peer the chat's timer after a resend of history.
  ///   - isMain: false on a linked device, which announces nothing as restored.
  ///   - ownRootNaming: the root a linked device asks for a session from one of its DIDs.
  ///   - firstWriteHeld: whether nothing is to be written from our DID yet (`FirstWriteWait`).
  ///   - firstWriteAsked: the session with our root has been seen to for our DID.
  ///   - movedBack: the contact of our DID is back on the DID it had before its last move.
  ///   - backupOutdated: the same, inside the transaction that moves the chat.
  ///   - forgetMarks: the DID the contact left in that move takes no more marks.
  ///   - clock: the time the last resend of a pair is measured on.
  ///   - sleeper: what a resend put off waits on.
  ///   - introductions: nil where this device is never a linked one, as in a test.
  public init(
    service: @escaping @Sendable () -> RatchetService,
    messages: @escaping @Sendable () -> any MessageRepository,
    directory: any RatchetPeerDirectory,
    initSender: @escaping @Sendable () -> any RatchetHelloSending,
    control: @escaping @Sendable () -> any ControlOutboxRepository,
    parkSpare: @escaping @Sendable (String, String) async -> Void = { _, _ in },
    isMain: @escaping @Sendable () async -> Bool = { true },
    isolated: any IsolatedMailboxes = NoIsolatedMailboxes(),
    movedBack: @escaping @Sendable (String) -> Void = { _ in },
    backupOutdated: @escaping @Sendable () -> Void = {},
    forgetMarks: @escaping @Sendable (String) async -> Void = { _ in },
    clock: any NyxClock = SystemClock(),
    sleeper: any Clock<Duration> = ContinuousClock(),
    ownRootNaming: @escaping @Sendable (String) async -> String?,
    firstWriteHeld: @escaping @Sendable (String) async -> Bool,
    firstWriteAsked: @escaping @Sendable (String) async -> Void,
    introductions: (@Sendable () -> Introductions)?
  ) {
    self.introductions = introductions
    self.firstWriteHeld = firstWriteHeld
    self.firstWriteAsked = firstWriteAsked
    self.service = service
    self.messages = messages
    self.directory = directory
    self.initSender = initSender
    self.control = control
    self.parkSpare = parkSpare
    self.isMain = isMain
    self.isolated = isolated
    self.ownRootNaming = ownRootNaming
    self.movedBack = movedBack
    self.backupOutdated = backupOutdated
    self.forgetMarks = forgetMarks
    self.clock = clock
    self.sleeper = sleeper
  }

  public func handleInit(_ message: String) async {
    guard let json = try? JSONObject(parsing: message) else {
      log.debug("Unreadable init ignored")
      return
    }
    if json.optString("type") != RatchetWire.typeInit { return }
    // The init is a bare type: one inside a ratchet frame is not the frame the protocol defines
    if InboundChannel.isRatchet(json) { return }
    let from = json.optString("from")
    guard !from.isEmpty, let ourDid = json.optJSONArray("to")?.optString(0),
      !ourDid.isEmpty
    else { return }
    do {
      let left = OSAllocatedUnfairLock<String?>(initialState: nil)
      let outcome = try await service().acceptInit(
        ourDid: ourDid, peerDid: from, createdTimeSeconds: InboundChannel.createdTime(of: json),
        body: json.optJSONObject("body"),
        onMovedBack: { [backupOutdated] did in
          left.withLock { $0 = did }
          backupOutdated()
        })
      // After the commit, as for a rebind: no renewal puts a mark on the DID the contact left
      if outcome == .acceptedFormerDid, let did = left.withLock({ $0 }) {
        await forgetMarks(did)
        movedBack(ourDid)
      }
      log.debug("Init settled: \(outcome.rawValue)")
    } catch is CancellationError {
      return
    } catch {
      log.error("Init not applied (\(errorTypeName(error)))")
    }
  }

  public func flushUntilCancelled(
    onSessionReady: @escaping @Sendable () async -> Void
  ) async {
    let ratchet = service()
    let later = Deferrals(owner: self, ratchet: ratchet, onSessionReady: onSessionReady)
    // What a connection that ends first leaves owed is served by the next connect's sweep
    defer { later.cancelAll() }
    // The stream is registered before the sweep runs, so a session made while it works is nudged
    // to this reader rather than lost, and one made before it is in the database
    let ready = ratchet.sessionReady
    await sweep(ratchet, onSessionReady: onSessionReady, later: later)
    for await next in ready {
      if Task.isCancelled { return }
      do {
        let pair = RatchetPair(ourDid: next.ourDid, peerDid: next.peerDid)
        // A mailbox of its own serves its sessions itself, with or without this connection
        if await isolated.isIsolated(pair.ourDid) { continue }
        let wait = try await serve(ratchet, ourDid: pair.ourDid, peerDid: pair.peerDid)
        later.after(pair, wait)
        // A device of ours linked later starts its session to the peer from this spare
        if !ratchet.isHeld(ourDid: pair.ourDid, peerDid: pair.peerDid) {
          await parkSpare(pair.ourDid, pair.peerDid)
        }
        await onSessionReady()
      } catch is CancellationError {
        return
      } catch {
        // The type only; what stays owed is in the database and the next connect's sweep sends it
        log.error("Flush after a session failed (\(errorTypeName(error)))")
      }
    }
  }

  public func mailboxSessions(
    onSessionReady: @escaping @Sendable (RatchetPair) async -> Void
  ) -> @Sendable () async -> Void {
    let ratchet = service()
    let ready = ratchet.sessionReady
    return { [self] in
      for await next in ready {
        if Task.isCancelled { return }
        let pair = RatchetPair(ourDid: next.ourDid, peerDid: next.peerDid)
        if !(await isolated.isIsolated(pair.ourDid)) { continue }
        // What it owes waits for the mailbox's own link, or for the person writing there
        if next.fromSpare { continue }
        do {
          // The session of a mailbox of its own is something of that mailbox: it writes no other.
          // No timer writes it either: a resend put off waits for its next link-up
          try await MailboxReach.$current.withValue(MailboxReach(mailbox: pair.ourDid)) {
            _ = try await serve(ratchet, ourDid: pair.ourDid, peerDid: pair.peerDid)
            if !ratchet.isHeld(ourDid: pair.ourDid, peerDid: pair.peerDid) {
              await parkSpare(pair.ourDid, pair.peerDid)
            }
            await onSessionReady(pair)
          }
        } catch is CancellationError {
          return
        } catch {
          log.error("Flush after a mailbox's session failed (\(errorTypeName(error)))")
        }
      }
    }
  }

  /// The resends `serve` put off, each served once its time is up, in the life of the connection:
  /// one per pair at a time, so a flood of `init`s schedules one wait, not one each.
  private final class Deferrals: Sendable {
    private struct State: Sendable {
      var waiting: [RatchetPair: Task<Void, Never>] = [:]
      var closed = false
    }

    private let owner: RatchetSessionsImpl
    private let ratchet: RatchetService
    private let onSessionReady: @Sendable () async -> Void
    private let state = OSAllocatedUnfairLock(initialState: State())

    init(
      owner: RatchetSessionsImpl, ratchet: RatchetService,
      onSessionReady: @escaping @Sendable () async -> Void
    ) {
      self.owner = owner
      self.ratchet = ratchet
      self.onSessionReady = onSessionReady
    }

    /// Waits `waitMs` to serve `pair` again, when `waitMs` is not zero.
    func after(_ pair: RatchetPair, _ waitMs: Int64) {
      if waitMs <= 0 { return }
      state.withLock { held in
        if held.closed || held.waiting[pair] != nil { return }
        held.waiting[pair] = Task { [self] in
          do {
            try await owner.sleeper.sleep(for: .milliseconds(waitMs))
            state.withLock { _ = $0.waiting.removeValue(forKey: pair) }
            _ = try await owner.serve(
              ratchet, ourDid: pair.ourDid, peerDid: pair.peerDid, due: true)
            await onSessionReady()
          } catch is CancellationError {
            return
          } catch {
            owner.log.error("Deferred resend failed (\(errorTypeName(error)))")
          }
        }
      }
    }

    func cancelAll() {
      let tasks = state.withLock { state in
        state.closed = true
        defer { state.waiting = [:] }
        return Array(state.waiting.values)
      }
      for task in tasks { task.cancel() }
    }
  }

  /// Serves every pair that a session already exists for and something waits on: what the
  /// sessions owe (`RatchetService.owedWork()`) and what the outbox holds for a session that has
  /// arrived since (`MessageRepository.pairsAwaitingSession()`). A nudge that nobody collected, a
  /// flush that threw and a process that died between the commit of a session and its flush all
  /// end up here.
  /// On a linked device a waiting pair with no session asks for one again (`Introductions.resume`):
  /// what waited for the main device to announce it was held in memory only.
  private func sweep(
    _ ratchet: RatchetService, onSessionReady: @Sendable () async -> Void,
    later: Deferrals
  ) async {
    do {
      let owed = try await owedPairs(ratchet)
      var pairs: [RatchetPair] = []
      // A connect writes no isolated mailbox: theirs waits for their own link
      for pair in owed.ready where !(await isolated.isIsolated(pair.ourDid)) {
        pairs.append(pair)
      }
      for pair in pairs {
        do {
          let wait = try await serve(ratchet, ourDid: pair.ourDid, peerDid: pair.peerDid)
          later.after(pair, wait)
        } catch is CancellationError {
          return
        } catch {
          log.error("Sweep of a session failed (\(errorTypeName(error)))")
        }
      }
      // A session made while nothing collected `sessionReady` still parks its spare
      let peers = try await directory.allPeers()
      for peer in peers {
        if !ratchet.isHeld(ourDid: peer.pair.ourDid, peerDid: peer.pair.peerDid),
          try await ratchet.hasSession(ourDid: peer.pair.ourDid, peerDid: peer.pair.peerDid)
        {
          await parkSpare(peer.pair.ourDid, peer.pair.peerDid)
        }
      }
      if !pairs.isEmpty { await onSessionReady() }
      if let introductions, !owed.unmet.isEmpty {
        let since = Dictionary(peers.map { ($0.pair, $0.since) }) { first, _ in first }
        for (asked, stored) in owed.unmet where !(await isolated.isIsolated(asked.ourDid)) {
          await askAgain(ratchet, introductions(), asked, since: since[stored] ?? 0)
        }
      }
    } catch is CancellationError {
      return
    } catch {
      log.error("Session sweep failed (\(errorTypeName(error)))")
    }
  }

  /// Asks a session for a pair that holds an unsent message. Each `init` wakes the contact, so one
  /// that does not answer is asked no sooner than a day later while the pair is young and a week
  /// later after that, whatever the number of connects.
  func askAgain(
    _ ratchet: RatchetService, _ introductions: Introductions, _ pair: RatchetPair, since: Int64
  ) async {
    let young = clock.currentTimeMillis - since < Self.youngPairAge.wholeMilliseconds
    let interval = young ? Self.youngPairAge : Self.oldPairInterval
    do {
      try await introductions.resume(ourDid: pair.ourDid, peerDid: pair.peerDid) {
        if try await ratchet.needsSession(
          ourDid: pair.ourDid, peerDid: pair.peerDid, minInterval: interval)
        {
          await ratchet.requestReset(ourDid: pair.ourDid, peerDid: pair.peerDid, reason: .new)
        }
      }
    } catch {
      log.error("A waiting pair was not asked for (\(errorTypeName(error)))")
    }
  }

  /// What something waits on. `ready` are the pairs with a session: what the sessions owe and what
  /// the outbox holds for a session that has arrived since. `unmet` are the pairs the outbox holds
  /// something for and that have none, as they are asked for and as the outbox names them.
  private func owedPairs(_ ratchet: RatchetService) async throws -> (
    ready: [RatchetPair], unmet: [(asked: RatchetPair, stored: RatchetPair)]
  ) {
    var pairs: [RatchetPair] = []
    var seen: Set<RatchetPair> = []
    func add(_ pair: RatchetPair) {
      if seen.insert(pair).inserted { pairs.append(pair) }
    }
    for work in try await ratchet.owedWork() {
      add(RatchetPair(ourDid: work.ourDid, peerDid: work.peerDid))
    }
    var unmet: [(asked: RatchetPair, stored: RatchetPair)] = []
    let linked = introductions?()
    for pair in try await messages().pairsAwaitingSession() {
      // The outbox names our root, and a linked device holds the session under its own DID
      let wire = try await linked?.wireOf(pair.ourDid)
      let asked = RatchetPair(ourDid: wire ?? pair.ourDid, peerDid: pair.peerDid)
      if try await ratchet.hasSession(ourDid: asked.ourDid, peerDid: asked.peerDid) {
        add(asked)
      } else if wire != nil {
        unmet.append((asked, pair))
      }
    }
    return (pairs, unmet)
  }

  public func serveMailbox(_ did: String) async -> [RatchetPair] {
    guard await isolated.isIsolated(did) else { return [] }
    return await MailboxReach.$current.withValue(MailboxReach(mailbox: did)) {
      let ratchet = service()
      var served: [RatchetPair] = []
      do {
        for pair in try await owedPairs(ratchet).ready
        where pair.ourDid.utf8.elementsEqual(did.utf8) {
          do {
            // A resend put off stays owed until a later link-up
            _ = try await serve(ratchet, ourDid: pair.ourDid, peerDid: pair.peerDid)
            served.append(pair)
          } catch is CancellationError {
            return served
          } catch {
            log.error("Serving the session of a mailbox failed (\(errorTypeName(error)))")
          }
        }
      } catch {
        log.error("What a mailbox owes was not read (\(errorTypeName(error)))")
      }
      await announce { $0.utf8.elementsEqual(did.utf8) }
      await askOwnRoot(from: did)
      return served
    }
  }

  /// A linked device starts the session between its DID of a chat and our root once that root's
  /// list names the DID: the main device asks none of a device, and what it keeps of the chat for
  /// this one waits for it. Asked again after a day when no answer made the session. Only on a
  /// link-up the sweep dialled or the one opening the chat dialled, and only once the DID may be
  /// written from.
  private func askOwnRoot(from did: String) async {
    guard SweptLinkUp.active || OpenedLinkUp.active, !(await firstWriteHeld(did)),
      let root = await ownRootNaming(did)
    else { return }
    do {
      let ratchet = service()
      if try await ratchet.needsSession(
        ourDid: did, peerDid: root, minInterval: Self.youngPairAge)
      {
        await ratchet.requestReset(ourDid: did, peerDid: root, reason: .new)
      }
      await firstWriteAsked(did)
    } catch is CancellationError {
      return
    } catch {
      log.error("The session with our root was not asked for (\(errorTypeName(error)))")
    }
  }

  /// What the session of (`ourDid`, `peerDid`) owes, then what waited for it: the first frame of
  /// an accepted `init`, the outbox of the pair, and the resend of what the peer may have lost.
  /// Each debt is cleared once it is done, so a failure leaves the rest owed. A resend that the
  /// last one is too close to is not done and stays owed: the time left in milliseconds is
  /// returned, `0` when nothing waits. `due` serves it whatever the last one was, for the wait that
  /// has run out.
  ///
  /// One pair is served at a time, whichever pass asks.
  private func serve(
    _ ratchet: RatchetService, ourDid: String, peerDid: String, due: Bool = false
  ) async throws -> Int64 {
    // What it owes stays owed until the DID may be written from
    if await firstWriteHeld(ourDid) { return 0 }
    return try await serving.withLock {
      // Served when the hold is released, which nudges again
      if ratchet.isHeld(ourDid: ourDid, peerDid: peerDid) { return 0 }
      let owed = try await ratchet.owedOf(ourDid: ourDid, peerDid: peerDid)
      if owed?.hello == true, try await initSender().sendHello(ourDid: ourDid, peerDid: peerDid) {
        try await ratchet.helloDone(ourDid: ourDid, peerDid: peerDid)
      }
      try await messages().flushAwaitingSession(ourDid: ourDid, peerDid: peerDid)
      guard let owed, owed.resend else { return 0 }
      let pair = RatchetPair(ourDid: ourDid, peerDid: peerDid)
      let now = clock.currentTimeMillis
      let last = resentAt.withLock { $0[pair] }
      var remaining: Int64 = 0
      if !due, let last {
        remaining = last + AppConstants.Ratchet.resendMinInterval.wholeMilliseconds - now
      }
      if remaining > 0 { return remaining }
      // Before the resend, not after: one that does not finish stays owed, and the next pass has
      // to wait `resendMinInterval` for it like any other
      resentAt.withLock { $0[pair] = now }
      try await messages().resendUndelivered(
        ourDid: ourDid, peerDid: peerDid, haveUntil: owed.haveUntil)
      // Each older message went out under its own lifetime: the chat's setting is owed on its own
      try await control().owePeerTimer(ourDid: ourDid, peerDid: peerDid)
      // The same for our name, in each chat and group we share with the peer
      try await control().owePeerProfile(ourDid: ourDid, peerDid: peerDid)
      try await ratchet.resendDone(ourDid: ourDid, peerDid: peerDid)
      return 0
    }
  }

  public func announceRestored() async {
    await announce { [isolated] in !(await isolated.isIsolated($0)) }
  }

  /// The restore announcement of the pairs whose DID of ours `includes` takes.
  private func announce(_ includes: @Sendable (String) async -> Bool) async {
    // A linked device keeps its sessions under its device DIDs and holds no root ratchet account: an init minted for a root would replace the peer's sessions with ones it cannot open
    guard await isMain() else { return }
    do {
      let ratchet = service()
      for entry in try await directory.allPeers() {
        let pair = entry.pair
        guard await includes(pair.ourDid) else { continue }
        let young = clock.currentTimeMillis - entry.since < Self.youngPairAge.wholeMilliseconds
        let interval = young ? AppConstants.Ratchet.initFailedMinInterval : Self.oldPairInterval
        if try await ratchet.needsSession(
          ourDid: pair.ourDid, peerDid: pair.peerDid, minInterval: interval)
        {
          await ratchet.requestReset(ourDid: pair.ourDid, peerDid: pair.peerDid, reason: .restored)
        }
        // Each listed device of the peer starts its own new generation from the same `init`
        for device in try await ratchet.listedDevices(of: pair.peerDid)
        where try await ratchet.needsSession(
          ourDid: pair.ourDid, peerDid: device, minInterval: interval)
        {
          await ratchet.requestReset(ourDid: pair.ourDid, peerDid: device, reason: .restored)
        }
      }
    } catch is CancellationError {
      return
    } catch {
      log.error("Restore announcement ended (\(errorTypeName(error)))")
    }
  }
}
