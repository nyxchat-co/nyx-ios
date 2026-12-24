import Foundation
import NyxDomain
import NyxFoundation
import os

/// A wall clock that reads `now` milliseconds, set by the test: nyx-android's `FixedClock` of
/// `StorageFakes`.
public final class FixedClock: NyxClock {
  private let millis: OSAllocatedUnfairLock<Int64>
  private let monotonicStart = ContinuousClock.now

  public init(now: Int64) {
    millis = OSAllocatedUnfairLock(initialState: now)
  }

  /// The wall clock in milliseconds since 1970.
  public var now: Int64 {
    get { millis.withLock { $0 } }
    set { millis.withLock { $0 = newValue } }
  }

  public var monotonicNow: ContinuousClock.Instant { monotonicStart }

  public var wallNow: Date { Date(timeIntervalSince1970: Double(now) / 1_000) }
}

/// The free and the total space of the phone, as the test sets them: nyx-android's
/// `FakeFreeSpace`.
public final class FakeFreeSpace: FreeSpaceSource {
  private let state: OSAllocatedUnfairLock<(total: Int64, free: Int64)>

  public init(total: Int64, free: Int64) {
    state = OSAllocatedUnfairLock(initialState: (total, free))
  }

  public var total: Int64 {
    get { state.withLock { $0.total } }
    set { state.withLock { $0.total = newValue } }
  }

  public var free: Int64 {
    get { state.withLock { $0.free } }
    set { state.withLock { $0.free = newValue } }
  }

  public func totalBytes() -> Int64 { total }

  public func freeBytes() -> Int64 { free }
}

/// The storage settings and the backup reminder's in memory: nyx-android's
/// `InMemoryStorageSettings`.
public final class InMemoryStorageSettings: StorageSettings, BackupReminderSettings {
  private struct State {
    var autoDelete = AutoDeletePeriod.off
    var dismissedAt: Int64?
    var lastAutoDelete: Int64?
    var reminderInterval = BackupReminderInterval.monthly
    var lastBackup: Int64?
    var started: Int64?
    var lastReminded: Int64?
    var pendingReminded: Int64?
    var outdated: Int64?
  }

  private let state = OSAllocatedUnfairLock(initialState: State())

  public init() {}

  public var autoDelete: AutoDeletePeriod {
    get { state.withLock { $0.autoDelete } }
    set { state.withLock { $0.autoDelete = newValue } }
  }

  public var dismissedAt: Int64? {
    get { state.withLock { $0.dismissedAt } }
    set { state.withLock { $0.dismissedAt = newValue } }
  }

  public var lastAutoDelete: Int64? {
    get { state.withLock { $0.lastAutoDelete } }
    set { state.withLock { $0.lastAutoDelete = newValue } }
  }

  public var reminderInterval: BackupReminderInterval {
    get { state.withLock { $0.reminderInterval } }
    set { state.withLock { $0.reminderInterval = newValue } }
  }

  public var lastBackup: Int64? {
    get { state.withLock { $0.lastBackup } }
    set { state.withLock { $0.lastBackup = newValue } }
  }

  public var started: Int64? {
    get { state.withLock { $0.started } }
    set { state.withLock { $0.started = newValue } }
  }

  public var lastReminded: Int64? {
    get { state.withLock { $0.lastReminded } }
    set { state.withLock { $0.lastReminded = newValue } }
  }

  public var pendingReminded: Int64? {
    get { state.withLock { $0.pendingReminded } }
    set { state.withLock { $0.pendingReminded = newValue } }
  }

  public func outdatedAt() -> Int64? { state.withLock { $0.outdated } }

  public func setOutdatedAt(_ at: Int64?) { state.withLock { $0.outdated = at } }

  public func interval() -> BackupReminderInterval { reminderInterval }

  public func setInterval(_ interval: BackupReminderInterval) { reminderInterval = interval }

  public func lastBackupAt() -> Int64? { lastBackup }

  public func setLastBackupAt(_ at: Int64) { lastBackup = at }

  public func startedAt() -> Int64? { started }

  public func setStartedAt(_ at: Int64) { started = at }

  public func lastRemindedAt() -> Int64? { lastReminded }

  public func setLastRemindedAt(_ at: Int64) { lastReminded = at }

  public func pendingRemindedAt() -> Int64? { pendingReminded }

  public func setPendingRemindedAt(_ at: Int64) { pendingReminded = at }

  public func clearPendingRemindedAt() { pendingReminded = nil }

  public func autoDeletePeriod() -> AutoDeletePeriod { autoDelete }

  public func setAutoDeletePeriod(_ period: AutoDeletePeriod) { autoDelete = period }

  public func lowSpaceDismissedAt() -> Int64? { dismissedAt }

  public func setLowSpaceDismissedAt(_ at: Int64) { dismissedAt = at }

  public func lastAutoDeleteAt() -> Int64? { lastAutoDelete }

  public func setLastAutoDeleteAt(_ at: Int64) { lastAutoDelete = at }
}

/// Counts the refreshes: nyx-android's `CountingScheduler`.
public final class CountingScheduler: StorageWorkScheduler {
  private let count = OSAllocatedUnfairLock(initialState: 0)

  public init() {}

  public var refreshes: Int { count.withLock { $0 } }

  public func refresh() { count.withLock { $0 += 1 } }
}

/// Records what the reminder asks to show, and answers whether it was set: nyx-android's
/// `RecordingReminderNotifier`, which records the posts; here also what it is told to set it for,
/// and each cancel.
public final class RecordingReminderNotifier: BackupReminderNotifier {
  /// One `schedule(_:at:)` call.
  public struct Scheduled: Sendable, Hashable {
    public var decision: ReminderDecision
    public var showAt: Int64

    public init(decision: ReminderDecision, showAt: Int64) {
      self.decision = decision
      self.showAt = showAt
    }
  }

  private struct State {
    var shown: [Scheduled] = []
    var cancels = 0
    var posts = true
  }

  private let state = OSAllocatedUnfairLock(initialState: State())

  public init() {}

  /// Every reminder it was asked to set, in order.
  public var shown: [Scheduled] { state.withLock { $0.shown } }

  /// The decision of each, in order: Android's `shown`.
  public var decisions: [ReminderDecision] { shown.map(\.decision) }

  /// How many times it was told to take the reminder back.
  public var cancels: Int { state.withLock { $0.cancels } }

  /// Whether `schedule(_:at:)` answers that the reminder is set.
  public var posts: Bool {
    get { state.withLock { $0.posts } }
    set { state.withLock { $0.posts = newValue } }
  }

  public func schedule(_ decision: ReminderDecision, at showAt: Int64) async -> Bool {
    state.withLock { state in
      state.shown.append(Scheduled(decision: decision, showAt: showAt))
      return state.posts
    }
  }

  public func cancel() async {
    state.withLock { $0.cancels += 1 }
  }
}

/// Counts the plans asked for: what the storage work scheduler tells the reminder.
public final class CountingReminderPlanner: BackupReminderPlanning {
  private let count = OSAllocatedUnfairLock(initialState: 0)

  public init() {}

  public var replans: Int { count.withLock { $0 } }

  public func replan() { count.withLock { $0 += 1 } }
}

/// A storage repository that answers what the test sets and records what it is asked.
public final class FakeStorageRepository: StorageRepository {
  private struct State {
    var totals = StorageTotals(messagesBytes: 0, mediaBytes: 0, cacheBytes: 0)
    var chats: [ChatStorageUsage] = []
    var failure: (any Error)?
    var removal = MediaRemoval(items: 0, bytes: 0)
    var cleared = ClearChatResult(messages: 0, mediaBytes: 0)
    var autoDeleteCutoffs: [Int64] = []
    var removals: [Removal] = []
    var clears: [String] = []
    var totalsReads = 0
    var holdsAutoDelete = false
    var autoDeleteStarted = false
  }

  /// One `removeMedia` call.
  public struct Removal: Sendable, Hashable {
    public var olderThan: Int64
    public var conversationId: String?
  }

  private let state = OSAllocatedUnfairLock(uncheckedState: State())

  public init() {}

  /// What `totals()` answers.
  public var totalsAnswer: StorageTotals {
    get { state.withLock { $0.totals } }
    set { state.withLock { $0.totals = newValue } }
  }

  /// The chats `chatUsages()` and `chatUsage(conversationId:)` answer from.
  public var chats: [ChatStorageUsage] {
    get { state.withLock { $0.chats } }
    set { state.withLock { $0.chats = newValue } }
  }

  /// Every call throws this when set.
  public var failure: (any Error)? {
    get { state.withLock { $0.failure } }
    set { state.withLock { $0.failure = newValue } }
  }

  /// What `removeMedia(olderThan:conversationId:)` answers.
  public var removal: MediaRemoval {
    get { state.withLock { $0.removal } }
    set { state.withLock { $0.removal = newValue } }
  }

  /// What `clearChat(conversationId:)` answers.
  public var cleared: ClearChatResult {
    get { state.withLock { $0.cleared } }
    set { state.withLock { $0.cleared = newValue } }
  }

  /// The cutoff of each `autoDelete(olderThan:)` that came to its end.
  public var autoDeleteCutoffs: [Int64] { state.withLock { $0.autoDeleteCutoffs } }

  /// Each `removeMedia(olderThan:conversationId:)` call.
  public var removals: [Removal] { state.withLock { $0.removals } }

  /// The conversation of each `clearChat(conversationId:)` call.
  public var clears: [String] { state.withLock { $0.clears } }

  /// How often `totals()` was read.
  public var totalsReads: Int { state.withLock { $0.totalsReads } }

  private func check() throws {
    if let failure { throw failure }
  }

  public func totals() async throws -> StorageTotals {
    try check()
    return state.withLock { state in
      state.totalsReads += 1
      return state.totals
    }
  }

  public func chatUsages() async throws -> [ChatStorageUsage] {
    try check()
    return chats
  }

  public func chatUsage(conversationId: String) async throws -> ChatStorageUsage? {
    try check()
    return chats.first { $0.conversationId == conversationId }
  }

  public func removeMedia(olderThan: Int64, conversationId: String?) async throws -> MediaRemoval {
    try check()
    return state.withLock { state in
      state.removals.append(Removal(olderThan: olderThan, conversationId: conversationId))
      return state.removal
    }
  }

  public func clearChat(conversationId: String) async throws -> ClearChatResult {
    try check()
    return state.withLock { state in
      state.clears.append(conversationId)
      return state.cleared
    }
  }

  /// Makes `autoDelete(olderThan:)` wait until its task is cancelled, as a long pass does.
  public func holdAutoDelete() {
    state.withLock { $0.holdsAutoDelete = true }
  }

  /// Whether an `autoDelete(olderThan:)` started.
  public var autoDeleteStarted: Bool { state.withLock { $0.autoDeleteStarted } }

  public func autoDelete(olderThan: Int64) async throws -> AutoDeleteResult {
    try check()
    let holds = state.withLock { state in
      state.autoDeleteStarted = true
      return state.holdsAutoDelete
    }
    if holds { try await awaitCancellation() }
    state.withLock { $0.autoDeleteCutoffs.append(olderThan) }
    return AutoDeleteResult(media: MediaRemoval(items: 0, bytes: 0), messages: 0)
  }
}

/// Whether something was built, for the cases where nothing may be: the job of an auto-delete
/// that finds no session builds no use case.
public final class BuiltFlag: Sendable {
  private let flag = OSAllocatedUnfairLock(initialState: false)

  public init() {}

  public var isSet: Bool { flag.withLock { $0 } }

  public func set() { flag.withLock { $0 = true } }
}

/// A session that is open from the start, or opens when the test says so: what the storage work
/// waits on (`SessionOpenWaiting`).
public final class FakeSessionOpening: SessionOpenWaiting {
  private struct State {
    var isOpen: Bool
    var waiters: [CheckedContinuation<Void, Error>] = []
    var waits = 0
  }

  private let state: OSAllocatedUnfairLock<State>

  public init(open: Bool = true) {
    state = OSAllocatedUnfairLock(initialState: State(isOpen: open))
  }

  /// How many times the work asked.
  public var waits: Int { state.withLock { $0.waits } }

  /// Opens the session and lets every waiter go.
  public func open() {
    let waiters = state.withLock { state -> [CheckedContinuation<Void, Error>] in
      state.isOpen = true
      defer { state.waiters = [] }
      return state.waiters
    }
    for waiter in waiters { waiter.resume() }
  }

  public func waitUntilSessionOpen() async throws {
    try await withCheckedThrowingContinuation { continuation in
      let ready = state.withLock { state -> Bool in
        state.waits += 1
        if !state.isOpen { state.waiters.append(continuation) }
        return state.isOpen
      }
      if ready { continuation.resume() }
    }
  }
}
