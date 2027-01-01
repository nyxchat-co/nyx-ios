import NyxFoundation
import os

/// What a long absence of a member of a group means for the frames sent and taken here
/// (`docs/protocols/groups.md`, "A member who was away").
public protocol GroupCatchUpSchedule: Sendable {
  /// The times at which group frames that were queued for later are due: those that wait already,
  /// then each new one.
  func due() async throws -> AsyncStream<Int64>

  /// A frame that waits until `at` was queued by somebody else: `due` brings that time too.
  func wakeAt(_ at: Int64)

  /// Whether this device itself is back from an absence in which it may have missed frames.
  func isJustBack() -> Bool
}

extension GroupCatchUpSchedule {
  public func wakeAt(_ at: Int64) {}
}

/// Replays the group control frames queued in the database: nyx-android's
/// `RetryPendingGroupFramesUseCase`. The `group-members` roster first, then the
/// `group-invite-accept` that answers an invite to a group we are already in
/// (`docs/protocols/groups.md`, E5b), then the `group-remove` we sent as a group's creator (E4.1b),
/// then our own `group-leave` (E4.1a). Last, it deletes the Navia keys of the group DIDs whose
/// membership ended and from which nothing is owed any more.
///
/// Runs when the socket comes back authenticated, next to the message outbox. It finishes the
/// leaves that were cut off and looks again for the admins that left, and then walks the groups
/// with a queued roster oldest queue first, each replay sending the group's current roster to every
/// member still waiting for it, then the groups with an invite answer still owed, each replay
/// answering every inviter still waiting, then the groups with a removal still owed, each replay
/// sending it to every member still waiting for it, and then the groups we left whose leave is
/// still owed, the same way. A removal goes before a leave because a member who has applied our
/// leave takes no removal from us.
///
/// ## Keys of ended memberships
/// Once the queues have had their pass, the keys of every group DID we left from, or were removed
/// from, are deleted when no leave or removal is queued from it any more
/// (`GroupRepository.deleteKeysOfEndedMemberships`). That runs whether or not the connection held:
/// it needs none. It spares the memberships that ended in the last `keyDeletionGraceMs`, so the one
/// closing advertise each end launches, packed from the DID, has had its whole wait first.
///
/// ## Budget and stop-early
/// The semantics match `RetryFailedMessagesUseCase`:
/// - every group gets `maxAttemptsPerGroup` automatic replays per process for each of the four
///   queues, counted apart. A recipient that can never be packed for keeps its group's queue alive,
///   and the budget keeps that from costing a pass on every reconnect for the life of the install;
/// - a group whose queue fully drains gets a clean budget;
/// - a connection lost mid-pass stops the pass, leaves included, and charges nobody: every group
///   left would have failed for that one reason rather than its own. A sweep cancelled mid-group
///   charges nobody for the same reason. A replay answers a result rather than throwing, so a
///   cancellation is seen once the replay returns, and the group it interrupted is not charged.
///
/// ## Why one instance
/// A flapping connection can ask for a sweep several times in a few seconds. A second request while
/// a sweep is running is a no-op (Android's `Mutex.tryLock`, because a queued duplicate sweep has
/// nothing left to do by the time it gets its turn), and the budget is shared for the same reason.
public final class RetryPendingGroupFramesUseCase: Sendable {
  /// Automatic replays a single group's queue gets per process before the sweep leaves it alone.
  public static let maxAttemptsPerGroup = 5

  /// How long the keys of a group DID outlive the end of its membership at least: twice the wait of
  /// an advertise (`AppConstants.Mediator.authAckTimeout`), so the closing advertise launched when
  /// the membership ended, which may first wait for another advertise of the same DID, has packed
  /// from it by then.
  public static let keyDeletionGraceMs: Int64 =
    2 * AppConstants.Mediator.authAckTimeout.milliseconds

  /// What one sweep did, over the four queues: a group with a queued roster and a queued leave
  /// counts once in each.
  public struct Summary: Sendable, Hashable {
    /// Queues that still had budget left and were replayed.
    public var attempted: Int
    /// How many of those left nobody queued.
    public var completed: Int
    /// Queues passed over because they had spent their budget.
    public var skipped: Int

    public init(attempted: Int, completed: Int, skipped: Int) {
      self.attempted = attempted
      self.completed = completed
      self.skipped = skipped
    }
  }

  /// The four queues, each with a ledger of its own.
  private enum Queue: CaseIterable {
    case roster
    case answer
    case remove
    case leave
  }

  /// The automatic replays already spent in this process on each group's queue, by group id.
  private struct Ledgers: Sendable {
    var roster: [CodeUnitKey: Int] = [:]
    var answer: [CodeUnitKey: Int] = [:]
    var remove: [CodeUnitKey: Int] = [:]
    var leave: [CodeUnitKey: Int] = [:]

    subscript(queue: Queue) -> [CodeUnitKey: Int] {
      get {
        switch queue {
        case .roster: roster
        case .answer: answer
        case .remove: remove
        case .leave: leave
        }
      }
      set {
        switch queue {
        case .roster: roster = newValue
        case .answer: answer = newValue
        case .remove: remove = newValue
        case .leave: leave = newValue
        }
      }
    }
  }

  /// The counts of one sweep, over the four queues.
  private struct Tally {
    var attempted = 0
    var completed = 0
    var skipped = 0
  }

  private let groupRepository: any GroupRepository
  private let webSocketRepository: any WebSocketRepository
  private let catchUps: (any GroupCatchUpSchedule)?
  private let clock: any NyxClock
  private let log: NyxLog

  /// Held by the running sweep.
  private let sweepLock = AsyncLock()

  private let ledgers = OSAllocatedUnfairLock(initialState: Ledgers())

  public convenience init(
    groupRepository: any GroupRepository, webSocketRepository: any WebSocketRepository,
    catchUps: (any GroupCatchUpSchedule)? = nil
  ) {
    self.init(
      groupRepository: groupRepository,
      webSocketRepository: webSocketRepository,
      catchUps: catchUps,
      clock: SystemClock(),
      log: NyxLog(.groups))
  }

  init(
    groupRepository: any GroupRepository,
    webSocketRepository: any WebSocketRepository,
    catchUps: (any GroupCatchUpSchedule)? = nil,
    clock: any NyxClock,
    log: NyxLog
  ) {
    self.groupRepository = groupRepository
    self.webSocketRepository = webSocketRepository
    self.catchUps = catchUps
    self.clock = clock
    self.log = log
  }

  /// One sweep of the group outbox, or nothing when a sweep is running already.
  ///
  /// - Returns: what the sweep did; all zero when it was skipped or failed.
  /// - Throws: `CancellationError` only.
  public func callAsFunction() async throws -> Summary {
    guard sweepLock.tryLock() else {
      log.debug("Group outbox sweep already in flight - skipping this request")
      return Summary(attempted: 0, completed: 0, skipped: 0)
    }
    defer { sweepLock.unlock() }
    return try await sweepOrNothing()
  }

  private func sweepOrNothing() async throws -> Summary {
    do {
      return try await sweep()
    } catch let cancellation as CancellationError {
      throw cancellation
    } catch {
      // The type only: an error's message can carry identifiers.
      log.warning("Group outbox sweep failed: \(errorTypeName(error))")
      return Summary(attempted: 0, completed: 0, skipped: 0)
    }
  }

  /// Sweeps when the time of each frame queued for later comes, until cancelled with the
  /// connection. Waits for a sweep that is running, which may have read the queues before that time.
  ///
  /// - Throws: `CancellationError` only.
  public func sweepWhenDue() async throws {
    guard let catchUps else { return }
    do {
      try await withThrowingDiscardingTaskGroup { group in
        for await dueAt in try await catchUps.due() {
          // Each waits by itself: a leave held for minutes does not hold back what is due in seconds
          group.addTask { [self] in
            try await Task.sleep(for: .milliseconds(max(0, dueAt - clock.currentTimeMillis + 1)))
            _ = try await sweepLock.withLock { try await self.sweepOrNothing() }
          }
        }
      }
    } catch let cancellation as CancellationError {
      throw cancellation
    } catch {
      log.warning("Group catch-up ended: \(errorTypeName(error))")
    }
  }

  private func sweep() async throws -> Summary {
    await groupRepository.finishLeaves(from: nil)
    try Task.checkCancellation()
    await groupRepository.settleAdmins()
    try Task.checkCancellation()
    await groupRepository.sendQueuedInvites(from: nil)
    try Task.checkCancellation()
    let summary = try await replayQueues()
    try await deleteKeysOfEndedMemberships()
    return summary
  }

  private func replayQueues() async throws -> Summary {
    let rosterGroups = try await groupRepository.getGroupsWithPendingRoster()
    let answerGroups = try await groupRepository.getGroupsWithPendingInviteAnswer()
    let removeGroups = try await groupRepository.getGroupsWithPendingRemove()
    let leaveGroups = try await groupRepository.getGroupsWithPendingLeave()

    // A group whose queue drained since, or went with its conversation, leaves the ledger, so the
    // ledger stays small and a group that queues again much later starts clean.
    let queued: [Queue: Set<CodeUnitKey>] = [
      .roster: Set(rosterGroups.map(CodeUnitKey.init)),
      .answer: Set(answerGroups.map(CodeUnitKey.init)),
      .remove: Set(removeGroups.map(CodeUnitKey.init)),
      .leave: Set(leaveGroups.map(CodeUnitKey.init)),
    ]
    ledgers.withLock { ledgers in
      for queue in Queue.allCases {
        let groups = queued[queue] ?? []
        ledgers[queue] = ledgers[queue].filter { groups.contains($0.key) }
      }
    }

    if rosterGroups.isEmpty && answerGroups.isEmpty && removeGroups.isEmpty && leaveGroups.isEmpty {
      return Summary(attempted: 0, completed: 0, skipped: 0)
    }

    let groupRepository = groupRepository
    var tally = Tally()
    var connected = try await replay(rosterGroups, .roster, &tally) {
      await groupRepository.resendPendingRoster(groupId: $0)
    }
    if connected {
      connected = try await replay(answerGroups, .answer, &tally) {
        await groupRepository.resendPendingInviteAnswer(groupId: $0)
      }
    }
    if connected {
      connected = try await replay(removeGroups, .remove, &tally) {
        await groupRepository.resendPendingRemove(groupId: $0)
      }
    }
    if connected {
      _ = try await replay(leaveGroups, .leave, &tally) {
        await groupRepository.resendPendingLeave(groupId: $0)
      }
    }

    // Counts only: group ids and member DIDs are the metadata this app protects.
    log.info(
      "Group outbox sweep: \(tally.completed) of \(tally.attempted) queue(s) fully delivered, "
        + "\(tally.skipped) past the retry limit")
    return Summary(attempted: tally.attempted, completed: tally.completed, skipped: tally.skipped)
  }

  /// Deletes the keys of the ended memberships nothing is owed from any more, sparing those that
  /// ended in the last `keyDeletionGraceMs`. A failure here does not undo the replays: their
  /// summary still stands, and the next sweep tries again.
  private func deleteKeysOfEndedMemberships() async throws {
    let endedBefore = clock.currentTimeMillis - Self.keyDeletionGraceMs
    let result = await groupRepository.deleteKeysOfEndedMemberships(endedBefore: endedBefore)
    try Task.checkCancellation()
    if let failure = result.failure {
      log.warning("Deleting the keys of ended memberships failed: \(errorTypeName(failure))")
    }
  }

  /// Replays once what is owed from the mailbox `did`, whose link has just come up, and nothing owed
  /// from another DID of ours. It charges no budget: a mailbox link comes up a few times a day.
  ///
  /// - Throws: `CancellationError` only.
  public func fromMailbox(_ did: String) async throws {
    do {
      await groupRepository.finishLeaves(from: did)
      await groupRepository.sendQueuedInvites(from: did)
      for groupId in try await groupRepository.getGroupsWithPendingRoster() {
        _ = await groupRepository.resendPendingRoster(groupId: groupId, from: did)
      }
      for groupId in try await groupRepository.getGroupsWithPendingInviteAnswer() {
        _ = await groupRepository.resendPendingInviteAnswer(groupId: groupId, from: did)
      }
      for groupId in try await groupRepository.getGroupsWithPendingRemove() {
        _ = await groupRepository.resendPendingRemove(groupId: groupId, from: did)
      }
      for groupId in try await groupRepository.getGroupsWithPendingLeave() {
        _ = await groupRepository.resendPendingLeave(groupId: groupId, from: did)
      }
    } catch let cancellation as CancellationError {
      throw cancellation
    } catch {
      log.warning("The group outbox of a mailbox was not replayed: \(errorTypeName(error))")
    }
  }

  /// Replays one queue of every group in `groups`, charging that queue's ledger.
  ///
  /// - Returns: false when the connection went away mid-pass, which stops the whole sweep.
  private func replay(
    _ groups: [String],
    _ queue: Queue,
    _ tally: inout Tally,
    resend: (String) async -> AppResult<GroupFanOutResult>
  ) async throws -> Bool {
    for groupId in groups {
      let key = CodeUnitKey(groupId)
      let spent = ledgers.withLock { $0[queue][key] ?? 0 }
      if spent >= Self.maxAttemptsPerGroup {
        tally.skipped += 1
        continue
      }
      ledgers.withLock { $0[queue][key] = spent + 1 }
      tally.attempted += 1

      let outcome = await resend(groupId).value
      if Task.isCancelled {
        // The connection changed under the sweep; that says nothing about this group.
        restoreBudget(queue, key, spent: spent)
        throw CancellationError()
      }

      // All that is left waits for its time, which `sweepWhenDue` comes back for: that is no failed
      // attempt
      if let outcome, outcome.held > 0, outcome.queued == outcome.held {
        restoreBudget(queue, key, spent: spent)
        tally.attempted -= 1
        continue
      }

      if outcome?.isComplete == true {
        tally.completed += 1
        _ = ledgers.withLock { $0[queue].removeValue(forKey: key) }
        continue
      }

      if !webSocketRepository.isConnected {
        // The connection went away underneath this pass. This group and every one after it failed
        // for that reason rather than their own, so the charge is rolled back and the rest wait
        // for the next reconnect.
        restoreBudget(queue, key, spent: spent)
        log.info("Group outbox sweep stopped early - connection lost mid-pass")
        return false
      }
    }
    return true
  }

  private func restoreBudget(_ queue: Queue, _ key: CodeUnitKey, spent: Int) {
    ledgers.withLock { ledgers in
      ledgers[queue][key] = spent == 0 ? nil : spent
    }
  }
}
