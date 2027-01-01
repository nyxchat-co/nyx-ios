import NyxFoundation
import NyxLogicTestSupport
import Testing
import os

@testable import NyxDomain

/// `RetryPendingGroupFramesUseCase`, the reconnect sweep over the group outboxes: nyx-android's
/// `RetryPendingGroupFramesUseCaseTest`.
///
/// The contracts pinned here mirror the message outbox sweep:
///  1. Groups replay in the order the repository hands them over, which is oldest queue first.
///  2. A group whose queue never drains is passed over once it has spent its per-process budget,
///     and gets a clean budget once its roster fully goes out or its queue drains elsewhere.
///  3. A second sweep asked for while one runs is a no-op.
///  4. An outage or a cancellation mid-pass charges nobody, so one bad connection cannot exhaust
///     every group's budget and strand members who would have heard the roster on the next connect.
///  5. Leaves replay after the rosters, on a budget of their own, and an outage during the rosters
///     leaves them for the next connect.
///  6. Removals replay between the rosters and the leaves, on a budget of their own (E4.1b).
///  7. Every sweep ends by deleting the keys of the ended memberships that ended before its grace
///     period, whatever the connection did (E4.1a).
///
/// The budget is private, so it is observed the way the sweep's caller sees it: whether a later
/// sweep still replays the group or reports it as skipped. The replays are read off the shared
/// `FakeGroupRepository`'s calls as Android's test-local fake records them (`roster:<group>`,
/// `answer:<group>`, `remove:<group>`, `leave:<group>`), and the sweep reads a fixed clock where
/// Android's reads the wall clock.
@Suite(.timeLimit(.minutes(1)))
struct RetryPendingGroupFramesUseCaseTests {
  private static let oldestGroup = "group-oldest"
  private static let middleGroup = "group-middle"
  private static let newestGroup = "group-newest"
  fileprivate static let now: Int64 = 1_760_000_000_000
  private static let maxAttempts = RetryPendingGroupFramesUseCase.maxAttemptsPerGroup

  private static let complete: AppResult<GroupFanOutResult> = .success(
    GroupFanOutResult(sent: 2, queued: 0))
  private static let stillQueued: AppResult<GroupFanOutResult> = .success(
    GroupFanOutResult(sent: 0, queued: 1))
  private static let nothingToDo = RetryPendingGroupFramesUseCase.Summary(
    attempted: 0, completed: 0, skipped: 0)

  private let groupRepository = FakeGroupRepository()
  private let webSocketRepository = FakeWebSocketRepository(connected: true)
  private let useCase: RetryPendingGroupFramesUseCase

  init() {
    // Android's test-local fake: nothing queued, every replay leaves somebody queued, and the
    // keys of ended memberships delete cleanly.
    groupRepository.stub { stubs in
      stubs.resendPendingRoster = { _ in Self.stillQueued }
      stubs.resendPendingInviteAnswer = { _ in Self.stillQueued }
      stubs.resendPendingRemove = { _ in Self.stillQueued }
      stubs.resendPendingLeave = { _ in Self.stillQueued }
      stubs.deleteKeysOfEndedMemberships = { _ in .success(0) }
    }
    useCase = RetryPendingGroupFramesUseCase(
      groupRepository: groupRepository,
      webSocketRepository: webSocketRepository,
      clock: ManualClock(wallMillis: Self.now),
      log: NyxLog(.groups, sink: RecordingLogSink(), debugLevelsEnabled: true))
  }

  @Test("sweeps when the time of a frame queued for later comes")
  func sweepsWhenDue() async throws {
    groupRepository.stub { $0.getGroupsWithPendingRoster = { [Self.oldestGroup] } }

    try await sweeping(at: Self.now + 50).sweepWhenDue()

    #expect(Self.replays(in: groupRepository.calls) == ["roster:\(Self.oldestGroup)"])
  }

  @Test("finishes a leave the app died in, then looks for the admins, before anything is replayed")
  func finishesLeavesFirst() async throws {
    groupRepository.stub { $0.getGroupsWithPendingRoster = { [Self.oldestGroup] } }

    _ = try await useCase()

    #expect(Array(groupRepository.calls.prefix(2)) == [.finishLeaves, .settleAdmins])
    #expect(replayCalls == ["roster:\(Self.oldestGroup)"])
  }

  @Test("sweeps a due frame after the sweep that is running, which may have read too early")
  func sweepsAfterARunningOne() async throws {
    let gate = TestGate()
    let reads = OSAllocatedUnfairLock(initialState: 0)
    groupRepository.stub {
      $0.getGroupsWithPendingRoster = {
        let first = reads.withLock { reads in
          reads += 1
          return reads == 1
        }
        if first { try await gate.wait() }
        return []
      }
    }
    let sweeps = sweeping(at: Self.now)
    let running = Task { try await sweeps() }
    #expect(await waitUntil { reads.withLock { $0 } == 1 })

    let waiting = Task { try await sweeps.sweepWhenDue() }
    try await Task.sleep(for: .milliseconds(50))
    gate.open()
    _ = try await running.value
    try await waiting.value

    #expect(reads.withLock { $0 } == 2)
  }

  @Test("sweeps what is due in a moment without waiting for what is held for longer")
  func aHeldFrameHoldsNothingBack() async throws {
    groupRepository.stub { $0.getGroupsWithPendingRoster = { [Self.oldestGroup] } }
    let sweeps = sweeping(at: Self.now + 600_000, Self.now + 1)

    let waiting = Task { try await sweeps.sweepWhenDue() }

    #expect(await waitUntil { replayed == [Self.oldestGroup] })
    waiting.cancel()
    await #expect(throws: CancellationError.self) { try await waiting.value }
  }

  @Test("charges nothing for a leave that only waits for its time")
  func aHeldLeaveCostsNoAttempt() async throws {
    groupRepository.stub { stubs in
      stubs.getGroupsWithPendingLeave = { [Self.oldestGroup] }
      stubs.resendPendingLeave = { _ in .success(GroupFanOutResult(sent: 0, queued: 2, held: 2)) }
    }

    let summaries = try await sweeps(Self.maxAttempts + 1)

    #expect(summaries.last == Self.nothingToDo)
    #expect(count("leave:") == Self.maxAttempts + 1)
  }

  private struct Schedule: GroupCatchUpSchedule {
    let dueAt: [Int64]

    func due() -> AsyncStream<Int64> {
      AsyncStream { stream in
        for at in dueAt { stream.yield(at) }
        stream.finish()
      }
    }

    func isJustBack() -> Bool { false }
  }

  private func sweeping(at dueAt: Int64...) -> RetryPendingGroupFramesUseCase {
    RetryPendingGroupFramesUseCase(
      groupRepository: groupRepository, webSocketRepository: webSocketRepository,
      catchUps: Schedule(dueAt: dueAt), clock: ManualClock(wallMillis: Self.now),
      log: NyxLog(.groups, sink: RecordingLogSink(), debugLevelsEnabled: true))
  }

  private func summary(_ attempted: Int, _ completed: Int, _ skipped: Int)
    -> RetryPendingGroupFramesUseCase.Summary
  {
    RetryPendingGroupFramesUseCase.Summary(
      attempted: attempted, completed: completed, skipped: skipped)
  }

  /// Every replay of any queue, in call order, as `roster:<group>`, `answer:<group>`,
  /// `remove:<group>` or `leave:<group>`.
  private static func replays(in calls: [FakeGroupRepository.Call]) -> [String] {
    calls.compactMap { call in
      switch call {
      case .resendPendingRoster(let groupId): "roster:\(groupId)"
      case .resendPendingInviteAnswer(let groupId): "answer:\(groupId)"
      case .resendPendingRemove(let groupId): "remove:\(groupId)"
      case .resendPendingLeave(let groupId): "leave:\(groupId)"
      default: nil
      }
    }
  }

  private var replayCalls: [String] { Self.replays(in: groupRepository.calls) }

  /// Every group whose roster was replayed, in call order.
  private var replayed: [String] {
    groupRepository.calls.compactMap {
      if case .resendPendingRoster(let groupId) = $0 { groupId } else { nil }
    }
  }

  /// The cutoff of every deletion of ended memberships' keys, in call order.
  private var keyCutoffs: [Int64] {
    groupRepository.calls.compactMap {
      if case .deleteKeysOfEndedMemberships(let endedBefore) = $0 { endedBefore } else { nil }
    }
  }

  /// How many replays had been made when each deletion of ended memberships' keys ran.
  private var replaysBeforeKeys: [Int] {
    var replays = 0
    var counts: [Int] = []
    for call in groupRepository.calls {
      if case .deleteKeysOfEndedMemberships = call {
        counts.append(replays)
      } else if !Self.replays(in: [call]).isEmpty {
        replays += 1
      }
    }
    return counts
  }

  private func count(_ prefix: String) -> Int {
    replayCalls.filter { $0.hasPrefix(prefix) }.count
  }

  private func sweeps(_ count: Int) async throws -> [RetryPendingGroupFramesUseCase.Summary] {
    var summaries: [RetryPendingGroupFramesUseCase.Summary] = []
    for _ in 0..<count { summaries.append(try await useCase()) }
    return summaries
  }

  @Test(
    "should replay each group with a queued roster in the order the repository hands them over")
  func replaysInOrder() async throws {
    // The repository contract is oldest queue first.
    groupRepository.stub { stubs in
      stubs.getGroupsWithPendingRoster = { [Self.oldestGroup, Self.newestGroup] }
      stubs.resendPendingRoster = { _ in Self.complete }
    }

    let result = try await useCase()

    #expect(result == summary(2, 2, 0))
    #expect(replayed == [Self.oldestGroup, Self.newestGroup])
  }

  @Test("should report nothing to do when no roster is queued")
  func nothingQueued() async throws {
    let result = try await useCase()

    #expect(result == Self.nothingToDo)
    #expect(replayed.isEmpty)
  }

  @Test("should pass over a group that has spent its retry budget")
  func spentBudget() async throws {
    // A group whose roster never gets out, on a connection that holds.
    groupRepository.stub { stubs in stubs.getGroupsWithPendingRoster = { [Self.oldestGroup] } }

    // Swept once per attempt in the budget, then once more.
    _ = try await sweeps(Self.maxAttempts)
    let afterCap = try await useCase()

    // A queue that can never drain stops costing a pass on every reconnect.
    #expect(afterCap == summary(0, 0, 1))
    #expect(replayed.count == Self.maxAttempts)
  }

  @Test("should keep charging a group whose replay fails while the connection holds")
  func failedReplayCharged() async throws {
    // The socket is up, so the failure is the group's own.
    groupRepository.stub { stubs in
      stubs.getGroupsWithPendingRoster = { [Self.oldestGroup] }
      stubs.resendPendingRoster = { _ in .error(.databaseError(message: "database locked")) }
    }

    _ = try await sweeps(Self.maxAttempts)
    let afterCap = try await useCase()

    // A failed replay spends budget just like a partial one.
    #expect(afterCap.skipped == 1)
    #expect(replayed.count == Self.maxAttempts)
  }

  @Test("should carry on to the next group when one group fails on a live connection")
  func carriesOn() async throws {
    groupRepository.stub { stubs in
      stubs.getGroupsWithPendingRoster = { [Self.oldestGroup, Self.newestGroup] }
      stubs.resendPendingRoster = { groupId in
        groupId == Self.oldestGroup ? Self.stillQueued : Self.complete
      }
    }

    let result = try await useCase()

    #expect(result == summary(2, 1, 0))
  }

  @Test("should give a group a clean budget once its roster fully goes out")
  func cleanBudgetAfterDelivery() async throws {
    // A group that fails until its last budgeted attempt goes out, then queues again.
    let groupRepository = groupRepository
    groupRepository.stub { stubs in
      stubs.getGroupsWithPendingRoster = { [Self.oldestGroup] }
      stubs.resendPendingRoster = { _ in
        // This call is recorded already.
        Self.replays(in: groupRepository.calls).count == Self.maxAttempts
          ? Self.complete : Self.stillQueued
      }
    }

    // One full budget, then a second one.
    _ = try await sweeps(Self.maxAttempts)
    let secondBudget = try await sweeps(Self.maxAttempts)

    // A roster queued again later starts over instead of inheriting a spent budget.
    #expect(
      secondBudget.allSatisfy { $0.attempted == 1 && $0.skipped == 0 },
      "Every sweep of the second budget replays the group: \(secondBudget)")
    #expect(try await useCase().skipped == 1)
  }

  @Test("should start a group over when its queue drained between sweeps")
  func drainedBetweenSweeps() async throws {
    // A failing group that drops out of the outbox once (the accept path delivered it) and is
    // queued again afterwards.
    let reads = OSAllocatedUnfairLock(initialState: 0)
    groupRepository.stub { stubs in
      stubs.getGroupsWithPendingRoster = {
        let sweep = reads.withLock { reads in
          reads += 1
          return reads
        }
        return sweep == 3 ? [] : [Self.oldestGroup]
      }
    }

    // Two charged sweeps, one with nothing queued, then a full budget.
    _ = try await sweeps(3)
    let freshBudget = try await sweeps(Self.maxAttempts)

    // The ledger forgot the group while it was not queued.
    #expect(
      freshBudget.allSatisfy { $0.attempted == 1 && $0.skipped == 0 },
      "Every sweep after the drain replays the group: \(freshBudget)")
  }

  @Test("should stop the pass and charge nobody when the connection drops mid-sweep")
  func connectionDropsMidSweep() async throws {
    // Three queued groups and a connection that dies during the first replay.
    let groups = [Self.oldestGroup, Self.middleGroup, Self.newestGroup]
    let groupRepository = groupRepository
    let webSocketRepository = webSocketRepository
    groupRepository.stub { stubs in
      stubs.getGroupsWithPendingRoster = { groups }
      stubs.resendPendingRoster = { _ in
        if Self.replays(in: groupRepository.calls).count == 1 {
          webSocketRepository.connected = false
        }
        return Self.stillQueued
      }
    }

    let duringOutage = try await useCase()

    // The other two are never replayed against a socket that is gone.
    #expect(duringOutage == summary(1, 0, 0))
    #expect(replayed == [Self.oldestGroup])

    // And nobody paid for the outage: after reconnecting, every group still has its full budget.
    webSocketRepository.connected = true
    let afterReconnect = try await sweeps(Self.maxAttempts)
    #expect(
      afterReconnect.allSatisfy { $0.attempted == groups.count && $0.skipped == 0 },
      "Every group is replayed on each sweep of a full budget: \(afterReconnect)")
    #expect(try await useCase().skipped == groups.count)
  }

  @Test("should charge nobody when the sweep is cancelled mid-group")
  func cancelledMidGroup() async throws {
    // A replay parked when the connection flaps and the caller cancels the sweep.
    let groupRepository = groupRepository
    groupRepository.stub { stubs in
      stubs.getGroupsWithPendingRoster = { [Self.oldestGroup] }
      stubs.resendPendingRoster = { _ in
        if Self.replays(in: groupRepository.calls).count == 1 {
          _ = try? await awaitCancellation()
        }
        return Self.stillQueued
      }
    }
    let useCase = useCase
    let cancelledSweep = Task { try await useCase() }
    #expect(await waitUntil { replayed.count == 1 })

    cancelledSweep.cancel()
    await #expect(throws: CancellationError.self) { _ = try await cancelledSweep.value }

    // The sweep is free again and the cancelled attempt cost the group nothing.
    let afterCancel = try await sweeps(Self.maxAttempts)
    #expect(
      afterCancel.allSatisfy { $0.attempted == 1 && $0.skipped == 0 },
      "Every sweep after the cancellation replays the group: \(afterCancel)")
    #expect(try await useCase().skipped == 1)
  }

  @Test("should refuse a second sweep while one is still running")
  func noSecondSweep() async throws {
    // A sweep parked inside the repository read.
    let gate = TestGate()
    let reads = OSAllocatedUnfairLock(initialState: 0)
    groupRepository.stub { stubs in
      stubs.getGroupsWithPendingRoster = {
        reads.withLock { $0 += 1 }
        try await gate.wait()
        return []
      }
    }
    let useCase = useCase

    // A reconnect asks for a second sweep before the first one finishes.
    let firstSweep = Task { try await useCase() }
    #expect(await waitUntil { reads.withLock { $0 } == 1 })
    let secondSweep = try await useCase()

    // The second request is a no-op, not a second pass over the same groups.
    #expect(secondSweep == Self.nothingToDo)

    gate.open()
    _ = try await firstSweep.value
    #expect(reads.withLock { $0 } == 1)
  }

  // MARK: - The leave outbox

  @Test("should replay the leaves owed after the rosters")
  func leavesAfterRosters() async throws {
    // One group with a queued roster and two groups we left with a queued leave.
    groupRepository.stub { stubs in
      stubs.getGroupsWithPendingRoster = { [Self.oldestGroup] }
      stubs.resendPendingRoster = { _ in Self.complete }
      stubs.getGroupsWithPendingLeave = { [Self.middleGroup, Self.newestGroup] }
      stubs.resendPendingLeave = { _ in Self.complete }
    }

    let result = try await useCase()

    // Every queue is counted, the roster first.
    #expect(result == summary(3, 3, 0))
    #expect(
      replayCalls == [
        "roster:\(Self.oldestGroup)", "leave:\(Self.middleGroup)", "leave:\(Self.newestGroup)",
      ])
  }

  @Test("should replay a leave when no roster is queued")
  func leaveAlone() async throws {
    groupRepository.stub { stubs in
      stubs.getGroupsWithPendingLeave = { [Self.oldestGroup] }
      stubs.resendPendingLeave = { _ in Self.complete }
    }

    let result = try await useCase()

    #expect(result == summary(1, 1, 0))
    #expect(replayCalls == ["leave:\(Self.oldestGroup)"])
  }

  @Test("should give a leave queue a budget of its own")
  func leaveBudget() async throws {
    // The same group owes a roster and a leave that never get out.
    groupRepository.stub { stubs in
      stubs.getGroupsWithPendingRoster = { [Self.oldestGroup] }
      stubs.getGroupsWithPendingLeave = { [Self.oldestGroup] }
    }

    // Swept once per attempt in the budget, then once more.
    _ = try await sweeps(Self.maxAttempts)
    let afterCap = try await useCase()

    // Each queue was replayed its full budget, neither spent the other's.
    #expect(afterCap == summary(0, 0, 2))
    #expect(count("roster:") == Self.maxAttempts)
    #expect(count("leave:") == Self.maxAttempts)
  }

  @Test("should leave the leaves for the next connect when the connection drops during the rosters")
  func leavesWaitAfterRosterOutage() async throws {
    // The connection dies during the roster replay.
    let webSocketRepository = webSocketRepository
    groupRepository.stub { stubs in
      stubs.getGroupsWithPendingRoster = { [Self.oldestGroup] }
      stubs.resendPendingRoster = { _ in
        webSocketRepository.connected = false
        return Self.stillQueued
      }
      stubs.getGroupsWithPendingLeave = { [Self.newestGroup] }
      stubs.resendPendingLeave = { _ in Self.complete }
    }

    let duringOutage = try await useCase()

    // No leave goes against a socket that is gone.
    #expect(duringOutage == summary(1, 0, 0))
    #expect(replayCalls == ["roster:\(Self.oldestGroup)"])

    // And the next connect sends it.
    webSocketRepository.connected = true
    groupRepository.stub { stubs in stubs.resendPendingRoster = { _ in Self.complete } }
    #expect(try await useCase() == summary(2, 2, 0))
  }

  @Test("should give a leave queue a clean budget once it drains")
  func leaveCleanBudget() async throws {
    // A leave that fails until its last budgeted attempt goes out.
    let groupRepository = groupRepository
    groupRepository.stub { stubs in
      stubs.getGroupsWithPendingLeave = { [Self.oldestGroup] }
      stubs.resendPendingLeave = { _ in
        Self.replays(in: groupRepository.calls).count == Self.maxAttempts
          ? Self.complete : Self.stillQueued
      }
    }
    _ = try await sweeps(Self.maxAttempts)

    // The group owes a leave again (left again under a new group DID).
    groupRepository.stub { stubs in stubs.resendPendingLeave = { _ in Self.stillQueued } }
    let secondBudget = try await sweeps(Self.maxAttempts)

    #expect(
      secondBudget.allSatisfy { $0.attempted == 1 && $0.skipped == 0 },
      "Every sweep of the second budget replays the leave: \(secondBudget)")
  }

  @Test("should survive a repository failure without taking the connection down with it")
  func survivesRepositoryFailure() async throws {
    groupRepository.stub { stubs in
      stubs.getGroupsWithPendingRoster = { throw TestFailure("database locked") }
    }

    let result = try await useCase()

    // The sweep swallows it: a broken outbox must not break reconnection.
    #expect(result == Self.nothingToDo)
  }

  // MARK: - The remove outbox

  @Test("should replay the removals owed between the rosters and the leaves")
  func removalsBetween() async throws {
    // A group owing a roster, one owing a removal, and one owing a leave.
    groupRepository.stub { stubs in
      stubs.getGroupsWithPendingRoster = { [Self.oldestGroup] }
      stubs.resendPendingRoster = { _ in Self.complete }
      stubs.getGroupsWithPendingRemove = { [Self.middleGroup] }
      stubs.resendPendingRemove = { _ in Self.complete }
      stubs.getGroupsWithPendingLeave = { [Self.newestGroup] }
      stubs.resendPendingLeave = { _ in Self.complete }
    }

    let result = try await useCase()

    // A member takes a removal before the leave of the one who sent it.
    #expect(result == summary(3, 3, 0))
    #expect(
      replayCalls == [
        "roster:\(Self.oldestGroup)", "remove:\(Self.middleGroup)", "leave:\(Self.newestGroup)",
      ])
  }

  @Test(
    "should leave the leaves for the next connect when the connection drops during the removals")
  func leavesWaitAfterRemoveOutage() async throws {
    // The connection dies during the removal replay.
    let webSocketRepository = webSocketRepository
    groupRepository.stub { stubs in
      stubs.getGroupsWithPendingRemove = { [Self.oldestGroup] }
      stubs.resendPendingRemove = { _ in
        webSocketRepository.connected = false
        return Self.stillQueued
      }
      stubs.getGroupsWithPendingLeave = { [Self.newestGroup] }
      stubs.resendPendingLeave = { _ in Self.complete }
    }

    let duringOutage = try await useCase()

    #expect(duringOutage == summary(1, 0, 0))
    #expect(replayCalls == ["remove:\(Self.oldestGroup)"])
  }

  @Test("should give a remove queue a budget of its own")
  func removeBudget() async throws {
    // The same group owes a removal and a leave that never get out.
    groupRepository.stub { stubs in
      stubs.getGroupsWithPendingRemove = { [Self.oldestGroup] }
      stubs.getGroupsWithPendingLeave = { [Self.oldestGroup] }
    }

    _ = try await sweeps(Self.maxAttempts)
    let afterCap = try await useCase()

    #expect(afterCap == summary(0, 0, 2))
    #expect(count("remove:") == Self.maxAttempts)
    #expect(count("leave:") == Self.maxAttempts)
  }

  // MARK: - The invite answer outbox

  @Test("should replay the invite answers owed after the rosters and before the removals")
  func answersBetween() async throws {
    // One group owing each of the four.
    groupRepository.stub { stubs in
      stubs.getGroupsWithPendingRoster = { [Self.oldestGroup] }
      stubs.resendPendingRoster = { _ in Self.complete }
      stubs.getGroupsWithPendingInviteAnswer = { [Self.middleGroup] }
      stubs.resendPendingInviteAnswer = { _ in Self.complete }
      stubs.getGroupsWithPendingRemove = { [Self.middleGroup] }
      stubs.resendPendingRemove = { _ in Self.complete }
      stubs.getGroupsWithPendingLeave = { [Self.newestGroup] }
      stubs.resendPendingLeave = { _ in Self.complete }
    }

    let result = try await useCase()

    #expect(result == summary(4, 4, 0))
    #expect(
      replayCalls == [
        "roster:\(Self.oldestGroup)", "answer:\(Self.middleGroup)", "remove:\(Self.middleGroup)",
        "leave:\(Self.newestGroup)",
      ])
  }

  @Test("should replay an invite answer when nothing else is queued")
  func answerAlone() async throws {
    groupRepository.stub { stubs in
      stubs.getGroupsWithPendingInviteAnswer = { [Self.oldestGroup] }
      stubs.resendPendingInviteAnswer = { _ in Self.complete }
    }

    let result = try await useCase()

    #expect(result == summary(1, 1, 0))
    #expect(replayCalls == ["answer:\(Self.oldestGroup)"])
  }

  @Test(
    "should leave the removals for the next connect when the connection drops during the answers")
  func removalsWaitAfterAnswerOutage() async throws {
    // The connection dies during the answer replay.
    let webSocketRepository = webSocketRepository
    groupRepository.stub { stubs in
      stubs.getGroupsWithPendingInviteAnswer = { [Self.oldestGroup] }
      stubs.resendPendingInviteAnswer = { _ in
        webSocketRepository.connected = false
        return Self.stillQueued
      }
      stubs.getGroupsWithPendingRemove = { [Self.newestGroup] }
      stubs.resendPendingRemove = { _ in Self.complete }
    }

    let duringOutage = try await useCase()

    #expect(duringOutage == summary(1, 0, 0))
    #expect(replayCalls == ["answer:\(Self.oldestGroup)"])
  }

  @Test("should give an invite answer queue a budget of its own")
  func answerBudget() async throws {
    // The same group owes an answer and a removal that never get out.
    groupRepository.stub { stubs in
      stubs.getGroupsWithPendingInviteAnswer = { [Self.oldestGroup] }
      stubs.getGroupsWithPendingRemove = { [Self.oldestGroup] }
    }

    _ = try await sweeps(Self.maxAttempts)
    let afterCap = try await useCase()

    #expect(afterCap == summary(0, 0, 2))
    #expect(count("answer:") == Self.maxAttempts)
    #expect(count("remove:") == Self.maxAttempts)
  }

  // MARK: - The keys of ended memberships

  @Test("should delete the keys of ended memberships after the replays, sparing the grace period")
  func deletesKeysAfterReplays() async throws {
    groupRepository.stub { stubs in
      stubs.getGroupsWithPendingLeave = { [Self.oldestGroup] }
      stubs.resendPendingLeave = { _ in Self.complete }
    }

    _ = try await useCase()

    // Once, after the leave, with a cutoff the grace period before the sweep.
    #expect(replayCalls == ["leave:\(Self.oldestGroup)"])
    #expect(replaysBeforeKeys == [1])
    #expect(keyCutoffs == [Self.now - RetryPendingGroupFramesUseCase.keyDeletionGraceMs])
    #expect(RetryPendingGroupFramesUseCase.keyDeletionGraceMs == 60_000)
  }

  @Test(
    "should delete the keys of ended memberships with nothing queued, and after a lost connection")
  func deletesKeysWhateverTheConnection() async throws {
    // One sweep with nothing queued, one whose connection drops mid-pass.
    _ = try await useCase()
    let webSocketRepository = webSocketRepository
    groupRepository.stub { stubs in
      stubs.getGroupsWithPendingRoster = { [Self.oldestGroup] }
      stubs.resendPendingRoster = { _ in
        webSocketRepository.connected = false
        return Self.stillQueued
      }
    }
    _ = try await useCase()

    // Deleting keys needs no connection, so both sweeps did it.
    #expect(keyCutoffs.count == 2)
  }

  @Test("should keep the summary of the replays when deleting keys fails")
  func keyDeletionFails() async throws {
    groupRepository.stub { stubs in
      stubs.getGroupsWithPendingRoster = { [Self.oldestGroup] }
      stubs.resendPendingRoster = { _ in Self.complete }
      stubs.deleteKeysOfEndedMemberships = { _ in
        .error(.databaseError(message: "database locked"))
      }
    }

    let result = try await useCase()

    #expect(result == summary(1, 1, 0))
  }
}
