import CryptoKit
import NyxData
import NyxDomain
import NyxPersistence
import NyxProtocol
import NyxTestSupport
import Testing
import os

@testable import NyxAttachments

// The fakes of the transfer jobs, the passes, the tasks and the background time they run in.

// MARK: - Transfer jobs

/// The automatic downloads as the transfer layer drives them, each call recorded: what
/// `TransferManagerTest`'s mock of `AutoDownloads` is verified against.
final class FakeAutoDownloads: AutoDownloadsControl {
  private struct State {
    var enqueued: [String] = []
    var resumed = 0
    var stopped = 0
    var leftToTap: [String] = []
    var retried = 0
  }

  private let state = OSAllocatedUnfairLock(initialState: State())

  var enqueued: [String] { state.withLock { $0.enqueued } }
  var resumed: Int { state.withLock { $0.resumed } }
  var stopped: Int { state.withLock { $0.stopped } }
  var leftToTap: [String] { state.withLock { $0.leftToTap } }
  var retried: Int { state.withLock { $0.retried } }

  func enqueue(_ messageId: String) {
    state.withLock { $0.enqueued.append(messageId) }
  }

  func resumeAfterPin() async throws {
    state.withLock { $0.resumed += 1 }
  }

  func stop() {
    state.withLock { $0.stopped += 1 }
  }

  func leaveToTap(_ itemId: String) {
    state.withLock { $0.leftToTap.append(itemId) }
  }

  func retryWaiting() {
    state.withLock { $0.retried += 1 }
  }
}

/// The deletes of fetched whistle blobs, counting each wake: `TransferManagerTest`'s mock of
/// `WhistleBlobDeletes`.
final class FakeBlobDeletes: BlobDeletesWaking {
  private let count = OSAllocatedUnfairLock(initialState: 0)

  var wakes: Int { count.withLock { $0 } }

  func wake() {
    count.withLock { $0 += 1 }
  }
}

/// The players of voice notes and videos, one playing until the lock releases them: what
/// `TransferManagerTest` reads of nyx-android's `AttachmentPlayers`.
final class FakeAttachmentPlayers: AttachmentPlayersCleanup {
  private let state = OSAllocatedUnfairLock(initialState: (playing: true, releases: 0))

  var playing: Bool { state.withLock { $0.playing } }
  var releases: Int { state.withLock { $0.releases } }

  @MainActor func releaseAll() {
    state.withLock {
      $0.playing = false
      $0.releases += 1
    }
  }
}

/// The system player of a video's "Open with", up until the lock takes it down: `onClose` runs
/// then, to read what the lock has done so far.
final class FakeExportPlayer: ExportPlayerCleanup {
  private let state = OSAllocatedUnfairLock(initialState: (closes: 0, onClose: { @Sendable in }))

  var closes: Int { state.withLock { $0.closes } }

  func onClose(_ body: @escaping @Sendable () -> Void) { state.withLock { $0.onClose = body } }

  @MainActor func closeForLock() {
    let body = state.withLock { state in
      state.closes += 1
      return state.onClose
    }
    body()
  }
}

/// The decoded images in memory, holding one until the lock clears them: what
/// `TransferManagerTest` reads of nyx-android's `AttachmentMemoryCache`.
final class FakeAttachmentImageCache: AttachmentImageCacheCleanup {
  private let state = OSAllocatedUnfairLock(initialState: 1)

  var size: Int { state.withLock { $0 } }

  @MainActor func clear() {
    state.withLock { $0 = 0 }
  }
}

/// The system's task scheduler: each request submitted and each identifier cancelled recorded, the
/// pending ones kept by identifier as `BGTaskScheduler` keeps them. `refuse` decides which
/// requests are refused, as a continued task outside the foreground is.
final class FakeTransferTasks: TransferTaskSubmitting {
  private struct State {
    var submitted: [TransferTaskRequest] = []
    var cancelled: [String] = []
    var pending: [String: TransferTaskRequest] = [:]
    var refuse: @Sendable (TransferTaskRequest) -> Bool = { _ in false }
    var unregistered: Set<String> = []
    var refusal: any Error = TestFailure("submit refused")
  }

  private let state = OSAllocatedUnfairLock(initialState: State())

  var submitted: [TransferTaskRequest] { state.withLock { $0.submitted } }
  var cancelled: [String] { state.withLock { $0.cancelled } }

  /// The requests pending, by identifier, sorted.
  var pending: [TransferTaskRequest] {
    state.withLock { state in
      state.pending.keys.sorted().compactMap { state.pending[$0] }
    }
  }

  var pendingIdentifiers: [String] { pending.map(Self.identifier) }

  func refuse(
    with refusal: (any Error)? = nil,
    _ refuse: @escaping @Sendable (TransferTaskRequest) -> Bool
  ) {
    state.withLock {
      $0.refuse = refuse
      if let refusal { $0.refusal = refusal }
    }
  }

  /// Leaves `identifiers` with no launch handler.
  func unregister(_ identifiers: Set<String>) {
    state.withLock { $0.unregistered = identifiers }
  }

  func isRegistered(_ identifier: String) -> Bool {
    state.withLock { !$0.unregistered.contains(identifier) }
  }

  func submit(_ request: TransferTaskRequest) throws {
    try state.withLock { state in
      if state.refuse(request) { throw state.refusal }
      state.submitted.append(request)
      state.pending[Self.identifier(request)] = request
    }
  }

  func cancel(_ identifier: String) {
    state.withLock { state in
      state.cancelled.append(identifier)
      state.pending.removeValue(forKey: identifier)
    }
  }

  static func identifier(_ request: TransferTaskRequest) -> String {
    switch request {
    case .queued(let identifier, _), .continued(let identifier, _): identifier
    }
  }
}

/// Background task time the test grants or refuses, and runs out of on `expire()`.
final class FakeBackgroundTime: BackgroundTimeGranting {
  private struct Held {
    let grant: BackgroundTimeGrant
    let onExpiry: @Sendable () -> Void
  }

  private struct State {
    var granting = true
    var begins = 0
    var ended = 0
    var expired = 0
    var held: [Held] = []
  }

  private let state = OSAllocatedUnfairLock(initialState: State())

  /// Whether a request gets time; true until a test says otherwise.
  var granting: Bool {
    get { state.withLock { $0.granting } }
    set { state.withLock { $0.granting = newValue } }
  }

  /// How often time was asked for.
  var begins: Int { state.withLock { $0.begins } }

  /// How many grants their holder ended.
  var ended: Int { state.withLock { $0.ended } }

  /// How many grants ran out.
  var expired: Int { state.withLock { $0.expired } }

  /// The grants neither ended nor run out.
  var holding: Int { state.withLock { $0.held.count } }

  func begin(onExpiry: @escaping @Sendable () -> Void) async -> BackgroundTimeGrant? {
    state.withLock { state in
      state.begins += 1
      guard state.granting else { return nil }
      let grant = BackgroundTimeGrant(id: state.begins)
      state.held.append(Held(grant: grant, onExpiry: onExpiry))
      return grant
    }
  }

  func end(_ grant: BackgroundTimeGrant) async {
    state.withLock { state in
      guard grant.markEnded() else { return }
      state.ended += 1
      state.held.removeAll { $0.grant === grant }
    }
  }

  /// The time of every grant held runs out: its handler runs, then the grant ends, as
  /// `UIApplication`'s expiration handler and its end do.
  func expire() {
    let held = state.withLock { state in
      defer { state.held.removeAll() }
      return state.held
    }
    for held in held {
      held.onExpiry()
      if held.grant.markEnded() { state.withLock { $0.expired += 1 } }
    }
  }
}

/// A task the system launched under `identifier`: what it was shown under, the progress it showed,
/// how it was completed, and its expiration handler, which `expire()` runs.
final class FakeBackgroundTask: TransferBackgroundTask {
  let identifier: String

  private struct State {
    var titles: [String] = []
    var progress: [Int64] = []
    var completions: [Bool] = []
    var onExpiry: (@Sendable () -> Void)?
  }

  private let state = OSAllocatedUnfairLock(initialState: State())

  init(_ identifier: String) {
    self.identifier = identifier
  }

  var titles: [String] { state.withLock { $0.titles } }

  /// The units done each time the progress was shown, in order.
  var progress: [Int64] { state.withLock { $0.progress } }

  /// The `success` of each completion, in order.
  var completions: [Bool] { state.withLock { $0.completions } }

  func onExpiry(_ handler: @escaping @Sendable () -> Void) {
    state.withLock { $0.onExpiry = handler }
  }

  func show(title: String) {
    state.withLock { $0.titles.append(title) }
  }

  func show(completedUnits: Int64) {
    state.withLock { $0.progress.append(completedUnits) }
  }

  func complete(success: Bool) {
    state.withLock { $0.completions.append(success) }
  }

  /// The system is about to end the task.
  func expire() {
    state.withLock { $0.onExpiry }?()
  }
}

/// A transfer job whose runs `answer` answers, each run's phases recorded: what
/// `UserTransferJobServiceTest`'s mock of `TransferJob` stands for.
final class FakeTransferJob: TransferJobRunning {
  typealias Answer =
    @Sendable (
      _ phases: Set<TransferPhase>,
      _ startForeground: @escaping @Sendable (TransferPhase) async throws -> Void
    ) async throws -> TransferJobOutcome

  private let answer: Answer
  private let recorded = OSAllocatedUnfairLock(initialState: [Set<TransferPhase>]())

  init(_ answer: @escaping Answer = { _, _ in .done }) {
    self.answer = answer
  }

  /// The phases of each run, in the order the runs started.
  var runs: [Set<TransferPhase>] { recorded.withLock { $0 } }

  func run(
    _ phases: Set<TransferPhase>,
    startForeground: @escaping @Sendable (TransferPhase) async throws -> Void
  ) async throws -> TransferJobOutcome {
    recorded.withLock { $0.append(phases) }
    return try await answer(phases, startForeground)
  }
}

/// What a transfer job told the transfer layer: `TransferJobTest`'s mock of `TransferManager`.
final class FakeJobHandOff: TransferJobHandOff {
  private let counts = OSAllocatedUnfairLock(
    initialState: (rescheduled: 0, rescheduledOnEvent: 0, handedOff: 0))

  /// How often `rescheduleLater()` was called.
  var rescheduled: Int { counts.withLock { $0.rescheduled } }

  /// How often `rescheduleOnNextEvent()` was called.
  var rescheduledOnEvent: Int { counts.withLock { $0.rescheduledOnEvent } }

  /// How often `afterPreparation()` was called.
  var handedOff: Int { counts.withLock { $0.handedOff } }

  func rescheduleLater() {
    counts.withLock { $0.rescheduled += 1 }
  }

  func rescheduleOnNextEvent() {
    counts.withLock { $0.rescheduledOnEvent += 1 }
  }

  func afterPreparation() async throws {
    counts.withLock { $0.handedOff += 1 }
  }
}

/// A pass that comes to `result`, whatever it is asked: `TransferJobTest`'s mock of
/// `TransferRunner`. It counts the preparations withdrawn from it and the phases it was asked to
/// run.
final class FakePassRunner: TransferPassRunning {
  private let result: TransferPassResult
  private let counts = OSAllocatedUnfairLock(initialState: (withdrawn: 0, passes: 0))

  init(_ result: TransferPassResult) {
    self.result = result
  }

  /// How often `preparationNotStarted()` was called.
  var withdrawn: Int { counts.withLock { $0.withdrawn } }

  /// How many passes ran.
  var passes: Int { counts.withLock { $0.passes } }

  func run(
    _ phases: Set<TransferPhase>,
    onPhase: @escaping @Sendable (TransferPhase) async throws -> Void
  ) async throws -> TransferPassResult {
    counts.withLock { $0.passes += 1 }
    return result
  }

  func preparationNotStarted() {
    counts.withLock { $0.withdrawn += 1 }
  }
}

/// What a transfer job reads of the stored queue, as `TransferJobTest`'s mock of `TransferStore`
/// gives it: `unfinished()` answers `work`, or throws `failure`.
final class FakeWorkReading: TransferWorkReading {
  private struct State {
    var work: TransferStore.UnfinishedWork?
    var failure: (any Error)?
    var reads = 0
  }

  private let state = OSAllocatedUnfairLock(uncheckedState: State())

  /// A store with nothing left.
  init() {}

  /// An item is still to upload from now on.
  func leaveUploadable() {
    state.withLock {
      $0.work = TransferStore.UnfinishedWork(preparing: false, uploadable: true, uploadBytes: 1)
    }
  }

  /// Every item is uploaded and a descriptor is still to send from now on.
  func leaveDescriptor() {
    state.withLock {
      $0.work = TransferStore.UnfinishedWork(
        preparing: false, uploadable: true, itemsLeft: false, uploadBytes: 0)
    }
  }

  /// Every read throws `failure` from now on.
  func fail(with failure: any Error) {
    state.withLock { $0.failure = failure }
  }

  /// How often `unfinished()` was called.
  var reads: Int { state.withLock { $0.reads } }

  func unfinished() async throws -> TransferStore.UnfinishedWork? {
    let (work, failure) = state.withLock { state -> (TransferStore.UnfinishedWork?, (any Error)?) in
      state.reads += 1
      return (state.work, state.failure)
    }
    if let failure { throw failure }
    return work
  }
}

/// The chat send path's dispatch of an uploaded message: each message recorded, then `onDispatch`
/// run; the answer is nil, as Android's `object : AttachmentDispatch` of each test answers.
final class FakeAttachmentDispatch: AttachmentDispatch {
  private struct State {
    var dispatched: [String] = []
    var onDispatch: @Sendable (String) async throws -> Void = { _ in }
    var waiting: Set<String> = []
  }

  private let state = OSAllocatedUnfairLock(initialState: State())

  /// The messages dispatched, in order.
  var dispatched: [String] { state.withLock { $0.dispatched } }

  /// What each dispatch does once it is recorded, such as settle the message.
  func onDispatch(_ onDispatch: @escaping @Sendable (String) async throws -> Void) {
    state.withLock { $0.onDispatch = onDispatch }
  }

  /// The messages that wait for the other side, as the repository answers.
  func waits(_ messageId: String) {
    state.withLock { _ = $0.waiting.insert(messageId) }
  }

  func waitsForPeer(_ messageId: String) async throws -> Bool {
    state.withLock { $0.waiting.contains(messageId) }
  }

  func dispatchUploaded(_ messageId: String) async throws -> Message? {
    let onDispatch = state.withLock { state in
      state.dispatched.append(messageId)
      return state.onDispatch
    }
    try await onDispatch(messageId)
    return nil
  }
}

/// What the preparation told the runner: each preparation released unrun.
final class FakePreparationControl: PreparationControl {
  private let count = OSAllocatedUnfairLock(initialState: 0)

  /// How often `preparationNotStarted()` was called.
  var notStarted: Int { count.withLock { $0 } }

  func preparationNotStarted() {
    count.withLock { $0 += 1 }
  }
}

/// The whistle lane's transfers, each call of the manager counted: nyx-android's mock of
/// `WhistleTransferDriver`.
final class FakeWhistleTransfers: WhistleTransferDriver {
  private struct State {
    var kicked: [String] = []
    var cancelled: [String?] = []
    var stops = 0
    var resumes = 0
  }

  private let state = OSAllocatedUnfairLock(initialState: State())

  /// The chats the lane was told of, each as `<conversation>:<why>`.
  var kicked: [String] { state.withLock { $0.kicked } }
  var cancelled: [String?] { state.withLock { $0.cancelled } }
  var stops: Int { state.withLock { $0.stops } }
  var resumes: Int { state.withLock { $0.resumes } }

  func kick(conversationId: String, for work: WhistleWork) {
    state.withLock { $0.kicked.append("\(conversationId):\(work)") }
  }
  func cancelRunning(messageId: String?) { state.withLock { $0.cancelled.append(messageId) } }
  func stop() { state.withLock { $0.stops += 1 } }
  func resume() { state.withLock { $0.resumes += 1 } }
}

extension BlobLane {
  /// A lane whose test only asks for grants: any byte it moves fails the test.
  init(grantsOnly grants: any BlobGrants) {
    self.init(grants: grants, uploads: UnusedBlobTransfers(), downloads: UnusedBlobTransfers())
  }
}

/// The lane of each whistle thread, by conversation id; a thread with none has no lane.
final class FakeLanesByConversation: WhistleBlobLanes {
  private let lanes = OSAllocatedUnfairLock(initialState: [String: BlobLane]())

  func set(_ lane: BlobLane?, for conversationId: String) {
    lanes.withLock { $0[conversationId] = lane }
  }

  func laneOf(conversationId: String) async -> BlobLane? {
    lanes.withLock { $0[conversationId] }
  }
}
