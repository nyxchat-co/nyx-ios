import Foundation
import NyxData
import NyxDomain
import NyxFoundation
import NyxNetwork
import NyxPushCore
import NyxWake
import NyxWhistle
import os

/// The maximum anonymity mode: the choice, the wake keys of its mailboxes and what runs for them
/// while a session is open.
extension AppContainer {
  public var maximumAnonymity: MediatorRouteStore { mediatorRouteStore }

  var wakeKeyRegistry: WakeTagRegistry {
    WakeTagRegistry(store: wakeTagStore, registered: { [unowned self] in scheduleWakeRefresh() })
  }

  /// Which dials the next link-ups of the mailboxes answer.
  var mailboxDialMarks: MailboxDialMarks {
    single { MailboxDialMarks() }
  }

  /// The scheduler that opens the mailbox links for a wake, a send and the sweep.
  var mailboxScheduler: MailboxScheduler {
    single {
      let scheduler = MailboxScheduler(
        dialer: MailboxLinksDialer(
          links: mailboxLinks, directory: { [unowned self] in session().mailboxRepository },
          closeDue: { [unowned self] in await session().mailboxCloser.closeNextDue() },
          marks: mailboxDialMarks,
          report: { [unowned self] in await session().linkReportSweep.due(openFor: $0) },
          leftAlone: { [unowned self] in await session().linkPairQuiet.held() },
          // A closing of a removed device that is due is owed on its mailbox too
          askOwed: { [unowned self] in
            let closing = try? await session().owedCloses.dueMailboxes()
            return await session().firstWriteWait.owed().union(closing ?? [])
          },
          awaitingLinkUp: { [unowned self] in await session().firstWriteWait.awaitingLinkUp() },
          transferring: { [unowned self] in await mailboxesInTransfer() }))
      mailboxLinks.observe(SchedulerActivity(scheduler: scheduler))
      return scheduler
    }
  }

  /// The mailboxes whose chat a transfer of this process is working on, in either lane.
  func mailboxesInTransfer() async -> Set<String> {
    let running = transferRunner.runningConversations()
      .union(whistleTransferRunner.runningConversations())
    var dids: Set<String> = []
    for conversationId in running {
      // The registry's DID, which on a linked device is not the chat's
      if let did = try? await session().mailboxRepository.mailboxDid(conversationId: conversationId)
      {
        dids.insert(did)
      }
    }
    return dids
  }

  var dailyMainDial: DailyMainDial {
    single {
      DailyMainDial(
        store: wakeTagStore,
        isMaximum: { [unowned self] in maximumAnonymity.isLevelChosen && maximumAnonymity.isOn },
        isWanted: { [unowned self] in await session().mainSocketWantedUseCase() },
        settle: { [unowned self] in try? await webSocketInitializer.mainSocketDemandChanged() },
        isUp: { [unowned self] in
          (try? await webSocketRepository.awaitConnected(timeoutMs: $0.wholeMilliseconds)) ?? false
        },
        scansEndAt: { [unowned self] in
          (try? await session().mediatorRoutingRepository.scansEndAt()) ?? []
        })
    }
  }

  /// Follows the session: the scheduler and the chat mover run while it is open.
  var mailboxMaintenance: MailboxMaintenance {
    single {
      MailboxMaintenance(
        links: accountLinks, scheduler: mailboxScheduler,
        migrator: { [unowned self] in session().mailboxMigrator },
        opened: { [unowned self] in
          scheduleWakeRefresh()
          Task { await session().linkedPairSecrets.forget() }
        },
        issuePayTokens: { [unowned self] in await session().pay.engine.sessionOpened() },
        followMonths: { [unowned self] turned in
          await session().pay.engine.followMonths(turned: turned)
        },
        closeOrphans: { [unowned self] in await session().closeOrphanMailboxes() },
        renewMarks: { [unowned self] did in await session().pay.engine.renewMailbox(did) },
        retryUnlinks: { [unowned self] did in await session().linkPairUpkeep.run(onLink: did) },
        replayOutbox: { [unowned self] did in
          // A link that came up is something of this mailbox: nothing here writes another
          await MailboxReach.$current.withValue(MailboxReach(mailbox: did)) {
            // Read first: what is queued by now was queued as the link authenticated
            let authenticatedAt = systemClock.currentTimeMillis
            let session = session()
            let served = await session.ratchetSessions.serveMailbox(did)
            try? await session.resumeUnconfirmedInviteAcceptsUseCase(from: did)
            try? await session.retryPendingGroupFramesUseCase.fromMailbox(did)
            try? await session.retryFailedMessagesUseCase.fromMailbox(did)
            _ = try? await session.flushControlOutboxUseCase.fromMailbox(
              did, authenticatedAt: authenticatedAt)
            // What serving its sessions queued waited for no more than them
            for pair in served {
              _ = try? await session.flushControlOutboxUseCase.sessionReady(pair)
            }
          }
        },
        dialMarks: mailboxDialMarks,
        askedFor: { [unowned self] in session().deviceStore.observeAskedFirstWrites() },
        dropUnanswered: { [unowned self] mailbox in
          _ = try? await session().inviteRepository.dropUnansweredInvites(since: mailbox.since) {
            $0 == mailbox.did
          }
        },
        wake: WakeSync(
          store: wakeTagStore,
          keys: { [unowned self] in session().mailboxStore.observeWakeKeys() },
          chats: { [unowned self] in session().conversationStore.observeWakingChats() },
          pushState: platform.pushStateStore,
          padSeed: { [unowned self] in try await session().accountStore.wakePadSeed() },
          refresh: { [unowned self] in scheduleWakeRefresh() },
          mirrorBridges: { [unowned self] in try? torBridgeStore.mirror() }),
        follower: WakeGate(
          visibility: whistleVisibility,
          follower: WakeFollower(
            tor: torController, bridges: torBridgeStore.current, streamer: wakeLogClient,
            hits: wakeHits, store: wakeTagStore,
            onHits: { [scheduler = mailboxScheduler] in await scheduler.hits($0) }),
          dial: dailyMainDial),
        demand: MainSocketDemand(
          signal: { [unowned self] in session().mailboxStore.observeSocketDemand() },
          modes: { [unowned self] in maximumAnonymity.observe() },
          changed: { [unowned self] in try? await webSocketInitializer.mainSocketDemandChanged() }))
    }
  }
}

/// Hands the frames and the sends of the mailbox links to the scheduler, which keeps the hot set by
/// them. Neither call waits.
struct SchedulerActivity: MailboxLinkActivity {
  let scheduler: MailboxScheduler

  func frame(_ mailboxDid: String) {
    Task { await scheduler.touch(mailboxDid) }
  }

  func sending(_ mailboxDid: String) {
    Task { _ = await scheduler.send(mailboxDid) }
  }
}

/// Follows the wake log and makes the daily main connection while the app is on screen: both run from each return to the
/// foreground until the app leaves it, and no longer than the session.
final class WakeGate: Sendable {
  private let visibility: any WhistleVisibility
  private let follower: WakeFollower
  private let dial: DailyMainDial
  private let running = OSAllocatedUnfairLock<Task<Void, Never>?>(initialState: nil)

  init(visibility: any WhistleVisibility, follower: WakeFollower, dial: DailyMainDial) {
    self.visibility = visibility
    self.follower = follower
    self.dial = dial
  }

  /// Runs until cancelled.
  func run() async {
    await withTaskGroup(of: Void.self) { group in
      group.addTask {
        let starts = self.visibility.starts
        if self.visibility.isVisible() { self.start() }
        for await _ in starts { self.start() }
      }
      group.addTask {
        for await _ in self.visibility.stops { self.stop() }
      }
      await group.waitForAll()
    }
    stop()
  }

  private func start() {
    running.withLock { task in
      guard task == nil else { return }
      task = Task { [follower, dial] in
        async let dialling: Void = dial.run()
        await follower.run()
        await dialling
      }
    }
  }

  private func stop() {
    running.withLock { task in
      task?.cancel()
      task = nil
    }
  }
}

/// Asks the main socket to follow its demand again whenever what decides it moves: a chat is
/// deleted, a mailbox is closed, a rotation ends, or the mode is turned on or off. The session's
/// opening has dialled or skipped the socket already, so the first value of each source is only the
/// state it starts from.
struct MainSocketDemand: Sendable {
  let signal: @Sendable () -> AsyncThrowingStream<[Int], any Error>
  let modes: @Sendable () -> AsyncStream<Bool>
  let changed: @Sendable () async -> Void

  func run() async {
    await withTaskGroup(of: Void.self) { group in
      group.addTask {
        var last: [Int]?
        do {
          for try await value in signal() {
            if let last, last != value { await changed() }
            last = value
          }
        } catch {}
      }
      group.addTask {
        var first = true
        for await _ in modes() {
          if first {
            first = false
          } else {
            await changed()
          }
        }
      }
    }
  }
}

/// Hands the wake key of a new mailbox to the store for the closed app and asks the system for a refresh.
struct WakeTagRegistry: WakeKeyRegistry {
  let store: WakeTagStore
  let registered: @Sendable () -> Void

  func register(wakeKey: Data) throws {
    try store.register(Base64Url.encode(wakeKey))
    registered()
  }
}

/// Keeps the wake store (`WakeTagStore`) equal to the mailbox table: the keys and the
/// mute of their chats, from the moment a session opens, after a restore and on every change. The
/// closed app reads only the store.
struct WakeSync: Sendable {
  let store: WakeTagStore
  let keys: @Sendable () -> AsyncThrowingStream<[(key: Data, mutedUntilMs: Int64)], any Error>
  let chats:
    @Sendable () -> AsyncThrowingStream<
      [(id: String, mutedUntilMs: Int64?, isHidden: Bool, isDirect: Bool)], any Error
    >
  let pushState: PushStateStore
  let padSeed: @Sendable () async throws -> Data
  let refresh: @Sendable () -> Void
  let mirrorBridges: @Sendable () -> Void

  func run() async {
    async let hints: Void = keepWakeHints()
    await keepWakeKeys()
    await hints
  }

  /// Keeps the push state's hints (`WakeHint`) equal to the chats while a session is open, so the
  /// extension can leave a muted chat's wake quiet and open the one chat there is.
  private func keepWakeHints() async {
    do {
      for try await rows in chats() {
        let hint = WakeHint.of(
          rows.map {
            WakeChat(
              id: $0.id, mutedUntilMs: $0.mutedUntilMs, isHidden: $0.isHidden,
              isDirect: $0.isDirect)
          },
          nowMs: Int64(Date().timeIntervalSince1970 * 1000))
        try pushState.update {
          var next = $0
          next.quietUntilMs = hint.quietUntilMs
          next.soleChat = hint.soleChat
          return next
        }
      }
    } catch {}
  }

  private func keepWakeKeys() async {
    // The closed app starts Tor with the bridge choice it finds in the store, so the store holds
    // the current one from the moment a session opens
    mirrorBridges()
    // The keys are in memory only while a session is open
    defer { store.forgetKeys() }
    do {
      for try await rows in keys() {
        let wakeKeys = rows.map {
          WakeKey(key: Base64Url.encode($0.key), muteUntilMs: $0.mutedUntilMs)
        }
        try store.sync(wakeKeys, padSeed: try await padSeed())
        refresh()
      }
    } catch {}
  }
}

/// The links of both kinds as the session's, with the mailbox work that follows it.
final class MailboxMaintenance: WhistleSession {
  private let links: AccountLinks
  private let scheduler: MailboxScheduler
  private let migrator: @Sendable () -> MailboxMigrator
  private let opened: @Sendable () -> Void
  private let issuePayTokens: @Sendable () async -> Void
  private let followMonths: @Sendable (_ turned: @Sendable () -> Void) async -> Void
  private let closeOrphans: @Sendable () async -> Void
  private let renewMarks: @Sendable (String) async -> Void
  private let retryUnlinks: @Sendable (String) async -> Void
  private let replayOutbox: @Sendable (String) async -> Void
  private let dialMarks: MailboxDialMarks
  /// The mailboxes of the chats the person asked for that are owed their first link-up.
  private let askedFor: @Sendable () -> AsyncThrowingStream<Set<String>, any Error>
  private let askedWatch = OSAllocatedUnfairLock<Task<Void, Never>?>(initialState: nil)
  private let dropUnanswered: @Sendable (QuietMailbox) async -> Void
  private let renewals = OSAllocatedUnfairLock<[String: Task<Void, Never>]>(initialState: [:])
  private let replays = OSAllocatedUnfairLock<[String: Task<Void, Never>]>(initialState: [:])
  private let wake: WakeSync
  private let follower: WakeGate
  private let demand: MainSocketDemand
  private let demandWatch = OSAllocatedUnfairLock<Task<Void, Never>?>(initialState: nil)
  private let followWatch = OSAllocatedUnfairLock<Task<Void, Never>?>(initialState: nil)
  private let wakeWatch = OSAllocatedUnfairLock<Task<Void, Never>?>(initialState: nil)
  private let monthWatch = OSAllocatedUnfairLock<Task<Void, Never>?>(initialState: nil)
  private let watch = OSAllocatedUnfairLock<Task<Void, Never>?>(initialState: nil)
  private let quietWatch = OSAllocatedUnfairLock<Task<Void, Never>?>(initialState: nil)

  init(
    links: AccountLinks, scheduler: MailboxScheduler,
    migrator: @escaping @Sendable () -> MailboxMigrator, opened: @escaping @Sendable () -> Void,
    issuePayTokens: @escaping @Sendable () async -> Void,
    followMonths: @escaping @Sendable (_ turned: @Sendable () -> Void) async -> Void,
    closeOrphans: @escaping @Sendable () async -> Void,
    renewMarks: @escaping @Sendable (String) async -> Void,
    retryUnlinks: @escaping @Sendable (String) async -> Void,
    replayOutbox: @escaping @Sendable (String) async -> Void, dialMarks: MailboxDialMarks,
    askedFor: @escaping @Sendable () -> AsyncThrowingStream<Set<String>, any Error> = {
      AsyncThrowingStream { $0.finish() }
    },
    dropUnanswered: @escaping @Sendable (QuietMailbox) async -> Void, wake: WakeSync,
    follower: WakeGate, demand: MainSocketDemand
  ) {
    self.retryUnlinks = retryUnlinks
    self.replayOutbox = replayOutbox
    self.dialMarks = dialMarks
    self.askedFor = askedFor
    self.dropUnanswered = dropUnanswered
    self.wake = wake
    self.follower = follower
    self.demand = demand
    self.renewMarks = renewMarks
    self.issuePayTokens = issuePayTokens
    self.followMonths = followMonths
    self.closeOrphans = closeOrphans
    self.links = links
    self.scheduler = scheduler
    self.migrator = migrator
    self.opened = opened
  }

  func onSessionOpen() {
    links.onSessionOpen()
    opened()
    // A phone with only mailboxes has no main socket to open the pay session on: it opens on
    // each mailbox link that authenticates, and once now for a link already up
    let authentications = links.authentications()
    let task = Task { [issuePayTokens, weak self] in
      await issuePayTokens()
      // One pass a session, a few minutes after the first link authenticates: a request to the
      // issuer right beside a mailbox's connect would tie the two
      var firstAuthentication = true
      for await did in authentications {
        if firstAuthentication {
          self?.payPassLater(issuePayTokens)
        }
        firstAuthentication = false
        self?.renewMarksLater(of: did)
        self?.replayOutboxLater(of: did)
        if let retry = self?.retryUnlinks { Task { await retry(did) } }
      }
    }
    watch.withLock {
      $0?.cancel()
      $0 = task
    }
    let monthTask = Task { [followMonths, links, weak self] in
      // The mailbox links that are open may not authenticate again soon
      await followMonths { [weak self] in
        for did in links.openMailboxes() { self?.renewMarksLater(of: did) }
      }
    }
    monthWatch.withLock {
      $0?.cancel()
      $0 = monthTask
    }
    let askedTask = Task { [askedFor, scheduler] in
      var served: Set<String> = []
      do {
        for try await dids in askedFor() {
          for did in dids.subtracting(served) { Task { await scheduler.serve(did) } }
          served = dids
        }
      } catch {
        NyxLog(.chat).warning("The asked mailboxes were not followed: \(errorTypeName(error))")
      }
    }
    askedWatch.withLock {
      $0?.cancel()
      $0 = askedTask
    }
    let quiet = links.quietMailboxes()
    let quietTask = Task { [dropUnanswered] in
      for await mailbox in quiet { await dropUnanswered(mailbox) }
    }
    quietWatch.withLock {
      $0?.cancel()
      $0 = quietTask
    }
    let wakeTask = Task { [wake] in await wake.run() }
    wakeWatch.withLock {
      $0?.cancel()
      $0 = wakeTask
    }
    let followTask = Task { [follower] in await follower.run() }
    followWatch.withLock {
      $0?.cancel()
      $0 = followTask
    }
    let demandTask = Task { [demand] in await demand.run() }
    demandWatch.withLock {
      $0?.cancel()
      $0 = demandTask
    }
    Task {
      // Before the hits: what this session holds back is counted first
      await migrator().sessionOpened()
      await scheduler.start()
      // Picked before the migrator makes any mailbox, so a new one is never taken for a leftover
      await closeOrphans()
      // The mailboxes the wake log hit while the app was closed are caught up now; what the
      // catch-up does not reach stays pending
      await wake.store.catchUpPending { await scheduler.hits($0) }
      await migrator().start()
    }
  }

  /// The session's one pay pass, 2 to 6 minutes from now.
  private func payPassLater(_ pass: @escaping @Sendable () async -> Void) {
    let wait = Duration.milliseconds(Int64.random(in: 120_000...360_000))
    let task = Task {
      try? await Task.sleep(for: wait)
      if !Task.isCancelled { await pass() }
    }
    renewals.withLock { tasks in
      tasks[""]?.cancel()
      tasks[""] = task
    }
  }

  /// The marks of a mailbox that is up renew on a due time of its own, which may be hours away, so
  /// each waits in a task of its own and none holds the others back.
  private func renewMarksLater(of did: String) {
    let task = Task { [renewMarks] in await renewMarks(did) }
    renewals.withLock { tasks in
      tasks[did]?.cancel()
      tasks[did] = task
    }
  }

  /// What the mailbox owes besides its messages goes on its link, in a task of its own, so no mailbox
  /// waits for another.
  private func replayOutboxLater(of did: String) {
    let task = dialMarks.linkUp(of: did, replayOutbox)
    replays.withLock { $0.updateValue(task, forKey: did) }?.cancel()
  }

  func onSessionClosed() async {
    dialMarks.reset()
    replays.withLock { tasks in
      for task in tasks.values { task.cancel() }
      tasks.removeAll()
    }
    renewals.withLock { tasks in
      for task in tasks.values { task.cancel() }
      tasks.removeAll()
    }
    watch.withLock {
      $0?.cancel()
      $0 = nil
    }
    monthWatch.withLock {
      $0?.cancel()
      $0 = nil
    }
    quietWatch.withLock {
      $0?.cancel()
      $0 = nil
    }
    askedWatch.withLock {
      $0?.cancel()
      $0 = nil
    }
    wakeWatch.withLock {
      $0?.cancel()
      $0 = nil
    }
    followWatch.withLock {
      $0?.cancel()
      $0 = nil
    }
    demandWatch.withLock {
      $0?.cancel()
      $0 = nil
    }
    await migrator().stop()
    await scheduler.stop()
    await links.onSessionClosed()
  }
}
