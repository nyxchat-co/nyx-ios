import Foundation
import NyxCallProtocol
import NyxDomain
import NyxFoundation
import NyxPersistence
import NyxProtocol
import os

/// The ring keys of a group call (`docs/protocols/group-calls.md`, "Ring wake"): the key of each of
/// our group DIDs, a linked device's under its own, handed to the members in `gcall-ring-key`
/// and `gcall-ring-key-device` frames, and the keys the members
/// handed us, which the starter of a call derives each member's ring token from.
///
/// While the database is open, three watches started by `start()` keep them current:
/// - A change to a roster or a device list reconciles every group: a newcomer is owed our key, a
///   DID that held it and is gone makes a new one. The first pass is the session's own.
/// - A new ratchet session with a member owes it our key again, as the frames before it may never
///   have been read.
/// - A change to whether a chat rings (a mute set, cleared or run out, a hide, a group growing past
///   `GroupCallLimits.ringMaxMembers` or back) advertises our DID in it again, so the mediator
///   wakes the device for a ring only while the chat rings.
///
/// At Maximum our keys are taken back and each group DID is advertised once more, now as not
/// callable; the way back down makes new ones. A DID on a mailbox has none.
public final class GroupRingKeyRepository: GroupRingKeyInbox, Sendable {
  private struct State: Sendable {
    var watches: Task<Void, Never>?
    var running = false
    var expiry: Task<Void, Never>?
    var rings: [String: Bool] = [:]
    var facts: [RingFacts] = []
  }

  static let rosterSettle: Duration = .seconds(1)

  private let store: GroupRingKeyStore
  private let groupMembers: GroupMemberStore
  private let mailboxes: MailboxStore
  private let devices: DeviceDirectory?
  private let outbox: @Sendable () -> ControlOutboxRepositoryImpl
  private let sessionsReady: @Sendable () -> AsyncStream<SessionReady>
  private let readvertise: @Sendable (String) async -> Void
  private let clock: any NyxClock
  /// Whether `did` is a mailbox, or cannot be told from one.
  private let isMailbox: @Sendable (String) async -> Bool
  /// Whether the level is Maximum, nil while it is not read yet.
  private let isMaximum: @Sendable () -> Bool?
  /// A value at each change of the level.
  private let levels: @Sendable () -> AsyncStream<Bool>
  private let state = OSAllocatedUnfairLock(initialState: State())
  private let log = NyxLog(.chat)

  public init(
    store: GroupRingKeyStore, groupMembers: GroupMemberStore, mailboxes: MailboxStore,
    devices: DeviceDirectory?, outbox: @escaping @Sendable () -> ControlOutboxRepositoryImpl,
    sessionsReady: @escaping @Sendable () -> AsyncStream<SessionReady>,
    readvertise: @escaping @Sendable (String) async -> Void, clock: any NyxClock,
    isMailbox: @escaping @Sendable (String) async -> Bool = { _ in false },
    isMaximum: @escaping @Sendable () -> Bool? = { false },
    levels: @escaping @Sendable () -> AsyncStream<Bool> = { AsyncStream { _ in } }
  ) {
    self.isMailbox = isMailbox
    self.isMaximum = isMaximum
    self.levels = levels
    self.store = store
    self.groupMembers = groupMembers
    self.mailboxes = mailboxes
    self.devices = devices
    self.outbox = outbox
    self.sessionsReady = sessionsReady
    self.readvertise = readvertise
    self.clock = clock
  }

  deinit {
    let held = state.withLock { ($0.watches, $0.expiry) }
    held.0?.cancel()
    held.1?.cancel()
  }

  /// `from` is the DID the key is filed under: a member's, or that of the linked device of one.
  /// The first key of `from` has ours go to it once more (`GroupRingKeyStore.acceptPeerKey`).
  public func applyRingKey(_ body: GroupRingKeyBody, from: String) async throws -> Bool {
    let root = try await devices.rootOf(from)
    guard try await groupMembers.isMember(groupId: body.groupId, groupDid: root) else {
      return false
    }
    let taken = try await store.acceptPeerKey(
      groupId: body.groupId, did: from, key: body.key, n: body.n,
      latest: clock.currentTimeMillis + GroupCallLimits.ringKeyMaxAheadMs)
    // Apart from the frame's handling: a key made anew waits for the mediator's answer
    if taken { Task { await reconcile(body.groupId) } }
    return taken
  }

  /// Starts the watches, unless they still run. A lock closes the database, which ends them all,
  /// and the next connection starts them again.
  public func start() {
    let started = state.withLock { state in
      guard !state.running else { return false }
      state.running = true
      state.watches = Task { [weak self] in
        guard let self else { return }
        await withTaskGroup(of: Void.self) { group in
          group.addTask { await self.watchRosters() }
          group.addTask { await self.watchRings() }
          group.addTask { await self.watchSessions() }
          group.addTask { await self.watchLevel() }
          _ = await group.next()
          group.cancelAll()
        }
        self.state.withLock { $0.running = false }
      }
      return true
    }
    if started { log.debug("Ring key watches started") }
  }

  /// Reconciles our key in `groupId`, and advertises our DID there again when the key changed. A
  /// group that runs on a mailbox is left alone: its DID is not this socket's to ring. At Maximum,
  /// and before the level is read, no key is made or queued.
  func reconcile(_ groupId: String, among pass: [String]? = nil) async {
    guard isMaximum() == false else { return }
    do {
      if try await staysOffMain(groupId) { return }
      // The outbox picks the one whose number is raised among all that could be reconciled
      let among: [String]
      if let pass {
        among = pass
      } else {
        among = try await offMain(try await groupMembers.getOurGroups())
      }
      let changed = try await outbox().reconcileGroupRingKey(groupId: groupId, among: among)
      // The level may have gone up while it ran, past the withdrawal
      if isMaximum() == true {
        await withdraw()
      } else if changed {
        await readvertise(groupId)
      }
    } catch is CancellationError {
    } catch {
      log.error("Ring key not reconciled (\(errorTypeName(error)))")
    }
  }

  /// Those of `groups` that `reconcile` does not leave alone.
  private func offMain(_ groups: [String]) async throws -> [String] {
    var kept: [String] = []
    for groupId in groups {
      if try await !staysOffMain(groupId) { kept.append(groupId) }
    }
    return kept
  }

  /// Whether the group runs on a mailbox, or the DID this device speaks as there is one.
  private func staysOffMain(_ groupId: String) async throws -> Bool {
    if try await mailboxes.runsOnMailbox(conversation: groupId) { return true }
    guard let root = try await groupMembers.getOurGroupDid(groupId: groupId),
      let ours = try await devices.speakingDid(root)
    else { return false }
    return await isMailbox(ours)
  }

  private func watchLevel() async {
    var was: Bool?
    for await _ in levels() {
      guard let maximum = isMaximum(), maximum != was else { continue }
      if maximum {
        await withdraw()
      } else if was != nil {
        await reconcileAll()
      }
      was = maximum
    }
  }

  private func withdraw() async {
    do {
      guard try await store.withdraw() > 0 else { return }
      // A mailbox is skipped here too: advertising it with the others would tie them in time
      for groupId in try await groupMembers.getOurGroups() {
        if try await staysOffMain(groupId) { continue }
        await readvertise(groupId)
      }
    } catch is CancellationError {
    } catch {
      log.error("Ring keys not taken back (\(errorTypeName(error)))")
    }
  }

  private func reconcileAll() async {
    guard let groups = try? await groupMembers.getOurGroups(),
      let among = try? await offMain(groups)
    else { return }
    for groupId in among {
      if Task.isCancelled { return }
      await reconcile(groupId, among: among)
    }
  }

  private func watchRosters() async {
    let rosters = store.observeRosters()
    var settle: Task<Void, Never>?
    for await _ in rosters {
      settle?.cancel()
      settle = Task { [weak self] in
        try? await Task.sleep(for: Self.rosterSettle)
        if Task.isCancelled { return }
        await self?.reconcileAll()
      }
    }
    settle?.cancel()
  }

  private func watchSessions() async {
    for await ready in sessionsReady() {
      // A pair held since a call had its mark cleared as the session was made
      let cleared = (try? await store.clearSent(did: ready.peerDid)) == true
      // A spare's session came with a frame of the link pair: the next look tells its peer
      guard (cleared && !ready.fromSpare) || ready.wasHeld else { continue }
      await reconcileAll()
    }
  }

  private func watchRings() async {
    for await facts in store.observeRingFacts() {
      await evaluate(facts)
    }
  }

  /// Advertises again every chat whose ring changed since the last look, and wakes for the next
  /// timed mute to run out.
  private func evaluate(_ facts: [RingFacts]) async {
    let now = clock.currentTimeMillis
    let (changed, expiry) = state.withLock { state in
      let pass = Self.ringChanges(before: state.rings, facts: facts, now: now)
      state.rings = pass.rings
      state.facts = facts
      state.expiry?.cancel()
      state.expiry = nil
      return (pass.changed, pass.nextExpiry)
    }
    if let expiry {
      let task = Task { [weak self] in
        try? await Task.sleep(for: .milliseconds(max(0, expiry - now)))
        if Task.isCancelled { return }
        guard let self else { return }
        await evaluate(state.withLock { $0.facts })
      }
      state.withLock { $0.expiry = task }
    }
    for id in changed { await readvertise(id) }
  }

  /// One look at the chats' ring: `rings` is whether each chat rings now, `changed` the chats
  /// whose ring differs from `before` (a chat seen for the first time is not one), and
  /// `nextExpiry` the soonest end of a timed mute still running.
  static func ringChanges(before: [String: Bool], facts: [RingFacts], now: Int64) -> (
    rings: [String: Bool], changed: [String], nextExpiry: Int64?
  ) {
    var rings: [String: Bool] = [:]
    var changed: [String] = []
    var nextExpiry: Int64?
    for fact in facts {
      let ringing =
        !fact.blocked
        && AdvertiseAttrs.rings(mutedUntil: fact.mutedUntil, hidden: fact.hidden, now: now)
        && (!fact.isGroup || fact.members <= GroupCallLimits.ringMaxMembers)
      rings[fact.conversationId] = ringing
      if let was = before[fact.conversationId], was != ringing {
        changed.append(fact.conversationId)
      }
      if let until = fact.mutedUntil, until > now, until != .max {
        nextExpiry = min(nextExpiry ?? until, until)
      }
    }
    return (rings, changed, nextExpiry)
  }
}
