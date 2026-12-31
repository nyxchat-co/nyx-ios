import Foundation
import NyxDomain
import NyxFoundation
import NyxPersistence
import NyxProtocol
import os

/// Whether an item's blob is still to delete on the mediator, `attachments.peer_delete_state`
/// (`docs/protocols/attachments.md`, "Lifetimes"). The column holds the raw value, the Kotlin name,
/// or null for `none`.
public enum PeerDeleteState: String, Sendable, Hashable, CaseIterable {
  /// Nothing is owed: every item but a whistle source's fetched one.
  case none = "NONE"

  /// The thread's gateway reported the item `fetched`; its `blob-delete` has not been answered
  /// yet.
  case pending = "PENDING"

  /// The mediator deleted the blob, or answered that there is nothing to delete.
  case done = "DONE"
}

/// What `WhistleBlobDeletes` reads and writes of the `attachments` table: nyx-android's
/// `TransferStore.pendingBlobDeletes` and `blobDeleteDone`. `AttachmentStore` is the one outside
/// tests.
public protocol BlobDeleteQueue: Sendable {
  /// The items marked `PENDING`, the oldest message first, each message's items in item order.
  func pendingBlobDeletes() async throws -> [AttachmentRecord]

  /// Records that `itemId`'s blob needs no more deleting, by compare-and-set from `PENDING`; true
  /// when it moved.
  func blobDeleteDone(itemId: String) async throws -> Bool
}

extension AttachmentStore: BlobDeleteQueue {
  public func pendingBlobDeletes() async throws -> [AttachmentRecord] {
    try await getItemsInDeleteState(PeerDeleteState.pending.rawValue)
  }

  public func blobDeleteDone(itemId: String) async throws -> Bool {
    try await transitionDeleteState(
      attachmentId: itemId, from: PeerDeleteState.pending.rawValue,
      to: PeerDeleteState.done.rawValue) > 0
  }
}

/// The early deletion of a whistle source's blobs (`docs/protocols/attachments.md`, "Lifetimes"):
/// once the thread's gateway reports an item `fetched`, its blob is deleted on the mediator, so the
/// copy there lives seconds or minutes instead of R.
///
/// - **What it deletes.** Each item marked `PENDING` (`BlobDeleteQueue.pendingBlobDeletes()`),
///   which the fetch-status write marks; one `navia/1.0/blob-delete` per item, on the whistle
///   account's own link (`WhistleBlobLanes`), oldest message first. Nothing of it goes on the main
///   socket.
/// - **What an answer does.** `blob-deleted`, and the refusals that leave nothing to do (`gone`:
///   the blob is gone already; `forbidden`: this account cannot delete it; a request or an answer
/// that breaks the attachments protocol for good), make it `DONE`. Anything that may pass keeps it
/// `PENDING` for the next pass: a refusal to try again later, a request with no answer, and a
/// connection that is gone or lacks `blob/1`, which also passes over the rest of that thread's
/// items for this pass: the pass goes on with the other whistle accounts', each of which has a link
/// of its own. A whistle that is closed, or gone, has nothing asked of its link
/// (`WhistleBlobControl`) and its item is `DONE`.
/// - **When.** A pass over every account runs on `wake()`, the PIN; a wake during a pass makes it
///   go once more. A fetch report (`fetched(messageId:)`) and a link that authenticates have a
///   pass for that one account. An account that must not be seen with another (a
///   whistle account at every level, a mailbox at Maximum) is reached in its turn (`ChatTurns`, the
///   line of the transfers): after a gap, its link brought up, then its deletes. An account whose
///   link is up already is asked at once, before any turn. The requests of one account go one at a
///   time, and no account's wait on another's answer: the end of one would set off the other's. Each
///   pass, and each item in it, first checks that the session is usable. A request is
///   written only on an account's link that is up; with none it wakes the link, and the next
///   authentication asks again. A pass runs in the foreground only: leaving gives up every pass and
///   turn, and what they were for is asked at that account's next authentication or the next PIN.
/// - **What stays.** The item's row and this device's encrypted copy of it: the source still sees
///   what it sent.
///
/// Built after a PIN only: by the fetch-status write or the PIN's reschedule. The store and the
/// lanes are reached through closures, called by a pass only, as Android's `dagger.Lazy` keeps
/// them. Its passes run in tasks of its own, from the first `wake()` until it is released. No
/// blob id reaches a log, and no error does: a storage failure is logged as such.
public final class WhistleBlobDeletes: Sendable {
  enum Outcome {
    case done
    case later
    case nextConnection
  }

  private struct State {
    var tasks: [Task<Void, Never>] = []
    var started = false
    var passes = 0

    /// The turns taken or waited for, and the passes under way, which leaving the app gives up.
    var turns: [UInt64: Task<Void, Never>] = [:]
    var underWay: [UInt64: Task<Void, Never>] = [:]
    var nextID: UInt64 = 0
  }

  private let session: any SessionUsableCheck
  private let store: @Sendable () throws -> any BlobDeleteQueue
  private let lanes: @Sendable () -> any WhistleBlobLanes
  private let connections: @Sendable () -> AsyncStream<String>
  private let thread: @Sendable (String) async throws -> WhistleThread?
  private let isUp: @Sendable (String) -> Bool
  private let awaitUp: @Sendable (String) async -> Bool
  private let giveUp: @Sendable (String) -> Void
  private let maximum: @Sendable () -> Bool
  private let turns: ChatTurns
  private let visible: @Sendable () -> Bool
  private let stops: @Sendable () -> AsyncStream<Void>
  private let log: NyxLog

  /// The line of each account's requests, which a pass over every account and one over that account
  /// alone share.
  private let asking = OSAllocatedUnfairLock(initialState: [CodeUnitKey: AsyncLock]())

  /// Asks for a pass; a request that comes during one is taken once it ends.
  private let wakeUps: AsyncStream<Void>
  private let wakeUp: AsyncStream<Void>.Continuation
  /// The messages a fetch was reported for, one pass each.
  private let reports: AsyncStream<String>
  private let report: AsyncStream<String>.Continuation
  private let state = OSAllocatedUnfairLock(initialState: State())

  /// The deletes of `store`'s items on the lanes of `lanes`, while `session` is usable, run on a
  /// wake, on a fetch report and on each authentication of a link `control` announces after the
  /// first of these.
  public convenience init(
    session: any SessionUsableCheck,
    store: @escaping @Sendable () throws -> any BlobDeleteQueue,
    lanes: @escaping @Sendable () -> any WhistleBlobLanes,
    control: any WhistleControl,
    threads: any WhistleThreads,
    isUp: @escaping @Sendable (String) -> Bool,
    awaitUp: @escaping @Sendable (String) async -> Bool,
    giveUp: @escaping @Sendable (String) -> Void,
    maximum: @escaping @Sendable () -> Bool,
    turns: ChatTurns,
    visible: @escaping @Sendable () -> Bool,
    stops: @escaping @Sendable () -> AsyncStream<Void>
  ) {
    self.init(
      session: session, store: store, lanes: lanes,
      connections: { control.authentications() },
      thread: { try await threads.thread(conversationId: $0) }, isUp: isUp, awaitUp: awaitUp,
      giveUp: giveUp, maximum: maximum, turns: turns, visible: visible, stops: stops,
      log: NyxLog(.attachments))
  }

  /// The deletes with `connections`, a stream made when the first wake comes, in place of the
  /// links', and `log`.
  init(
    session: any SessionUsableCheck,
    store: @escaping @Sendable () throws -> any BlobDeleteQueue,
    lanes: @escaping @Sendable () -> any WhistleBlobLanes,
    connections: @escaping @Sendable () -> AsyncStream<String>,
    thread: @escaping @Sendable (String) async throws -> WhistleThread?,
    isUp: @escaping @Sendable (String) -> Bool,
    awaitUp: @escaping @Sendable (String) async -> Bool,
    giveUp: @escaping @Sendable (String) -> Void,
    maximum: @escaping @Sendable () -> Bool,
    turns: ChatTurns,
    visible: @escaping @Sendable () -> Bool = { true },
    stops: @escaping @Sendable () -> AsyncStream<Void> = { AsyncStream { $0.finish() } },
    log: NyxLog
  ) {
    self.session = session
    self.store = store
    self.lanes = lanes
    self.connections = connections
    self.thread = thread
    self.isUp = isUp
    self.awaitUp = awaitUp
    self.giveUp = giveUp
    self.maximum = maximum
    self.turns = turns
    self.visible = visible
    self.stops = stops
    self.log = log
    (wakeUps, wakeUp) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(1))
    (reports, report) = AsyncStream.makeStream()
  }

  deinit {
    wakeUp.finish()
    report.finish()
    let tasks = state.withLock {
      $0.tasks + Array($0.turns.values) + Array($0.underWay.values)
    }
    for task in tasks { task.cancel() }
  }

  /// How many passes have ended, for tests, which wait for one.
  var passCount: Int { state.withLock { $0.passes } }

  /// Something may be owed: a PIN made the session usable. Only asks for a pass over every
  /// account.
  public func wake() {
    start()
    wakeUp.yield()
  }

  /// A fetch was reported for an item of `messageId`. Only asks for a pass over the account of
  /// that message's thread, and no other's.
  public func fetched(messageId: String) {
    start()
    report.yield(messageId)
  }

  private func start() {
    let first = state.withLock { state in
      defer { state.started = true }
      return !state.started
    }
    guard first else { return }
    let connections = connections()
    let authenticated = Task { [weak self] in
      // Each on its own: an account that authenticates is not asked after another's answer
      for await did in connections {
        guard let self else { return }
        underWay { [weak self] in try await self?.pass(of: did) ?? 0 }
      }
    }
    let wakeUps = wakeUps
    let passing = Task { [weak self] in
      for await _ in wakeUps {
        guard let self else { return }
        await underWay { [weak self] in try await self?.pass() ?? 0 }.value
      }
    }
    let reports = reports
    let reported = Task { [weak self] in
      for await messageId in reports {
        guard let self else { return }
        underWay { [weak self] in try await self?.pass(reported: messageId) ?? 0 }
      }
    }
    let stops = stops()
    let leaving = Task { [weak self] in
      for await _ in stops { self?.pause() }
    }
    state.withLock { $0.tasks = [authenticated, passing, reported, leaving] }
  }

  /// The background or the app lock: no turn is left to dial at the return, and no pass goes on
  /// asking.
  private func pause() {
    let waiting = state.withLock { Array($0.turns.values) + Array($0.underWay.values) }
    for task in waiting { task.cancel() }
    turns.owe()
  }

  /// Runs `pass` in a task of its own, which leaving the app gives up.
  @discardableResult
  private func underWay(_ pass: @escaping @Sendable () async throws -> Int) -> Task<Void, Never> {
    state.withLock { state in
      state.nextID &+= 1
      let id = state.nextID
      let task = Task { [weak self] in
        await self?.run(pass)
        self?.state.withLock { $0.underWay[id] = nil }
      }
      state.underWay[id] = task
      return task
    }
  }

  private func run(_ pass: () async throws -> Int) async {
    // A pass given up has ended too
    defer { state.withLock { $0.passes += 1 } }
    do {
      _ = try await pass()
    } catch {
      if Task.isCancelled { return }
      // A storage failure: the next wake tries again. Nothing of the error, which can quote
      // the database
      log.error("Blob deletes not run: storage failed")
    }
  }

  /// One pass over every item still owed a delete, over those of the account `did` alone, or over
  /// those of the thread of the message `reported`; returns how many it settled. In the foreground only, as the lane's transfers.
  ///
  /// - Throws: `CancellationError`, or what the store throws.
  func pass(of did: String? = nil, reported: String? = nil) async throws -> Int {
    guard session.checkSessionUsable(), visible() else { return 0 }
    let store = try store()
    var chats: [String] = []
    var seen = Set<CodeUnitKey>()
    for item in try await store.pendingBlobDeletes()
    where reported.map({ KotlinText.equals(item.messageId, $0) }) ?? true
      && seen.insert(CodeUnitKey(item.conversationId)).inserted
    {
      chats.append(item.conversationId)
    }
    // Each with its account: the one asked at once, and the one that waits its turn
    var atOnce: [(chat: String, account: String)] = []
    var held: [(chat: String, account: String)] = []
    for chat in chats {
      let thread = try await thread(chat)
      let entry = (chat: chat, account: thread?.whistleDid ?? chat)
      if let did {
        // The link of this account is up: its own deletes, and no other's
        guard let thread, KotlinText.equals(thread.whistleDid, did) else { continue }
        atOnce.append(entry)
      } else if let thread, thread.isOpen, !thread.isMailbox || maximum(),
        !isUp(thread.whistleDid)
      {
        held.append(entry)
      } else {
        // A link that is up already is asked at once: nothing is dialled
        atOnce.append(entry)
      }
    }
    let settled = try await ask(atOnce, inTurns: held, store)
    // A count only: blob ids are the metadata this app keeps out of logs
    if settled > 0 { log.debug("Deleted \(settled) fetched blob(s)") }
    return settled
  }

  /// Asks every chat of `atOnce` now, each on the line of its own account, and those of `held` one
  /// turn after another, none of which waits for an answer asked at once. Returns how many items
  /// were settled.
  private func ask(
    _ atOnce: [(chat: String, account: String)], inTurns held: [(chat: String, account: String)],
    _ store: any BlobDeleteQueue
  ) async throws -> Int {
    try await withThrowingTaskGroup(of: Int.self) { group in
      for entry in atOnce {
        group.addTask { try await self.ask(entry.chat, account: entry.account, store).settled }
      }
      group.addTask {
        var settled = 0
        for entry in held {
          guard self.session.checkSessionUsable(), self.visible() else { break }
          settled += try await self.inTurn(entry.chat, entry.account, store)
        }
        return settled
      }
      return try await group.reduce(0, +)
    }
  }

  /// The deletes of `chat`, in the turn of its account `did`: after a gap, on the link brought up.
  private func inTurn(_ chat: String, _ did: String, _ store: any BlobDeleteQueue) async throws
    -> Int
  {
    let result = OSAllocatedUnfairLock<Result<Int, any Error>>(initialState: .success(0))
    let turn = turns.take(
      ready: { [weak self] in await self?.stillOwes(chat, store) ?? false },
      { [weak self] in
        guard let self, visible(), !Task.isCancelled else { return .idle }
        // A link that does not come up is asked at its next authentication
        guard await awaitUp(did) else {
          if Task.isCancelled { return .idle }
          giveUp(did)
          return .stalled
        }
        guard visible(), !Task.isCancelled else { return .idle }
        do {
          let asked = try await ask(chat, account: did, store)
          result.withLock { $0 = .success(asked.settled) }
          if !asked.left { return .moved }
          return asked.settled > 0 ? .partly : .stalled
        } catch {
          result.withLock { $0 = .failure(error) }
          return Task.isCancelled ? .idle : .stalled
        }
      })
    let id = state.withLock { state in
      state.nextID &+= 1
      state.turns[state.nextID] = turn
      return state.nextID
    }
    defer { state.withLock { $0.turns[id] = nil } }
    await withTaskCancellationHandler {
      await turn.value
    } onCancel: {
      turn.cancel()
    }
    try Task.checkCancellation()
    do {
      return try result.withLock { $0 }.get()
    } catch is CancellationError {
      // The turn was given up, not the pass
      return 0
    }
  }

  /// Whether a turn for `chat` still has something to ask: the app on screen, and a delete owed.
  private func stillOwes(_ chat: String, _ store: any BlobDeleteQueue) async -> Bool {
    guard session.checkSessionUsable(), visible(),
      let items = try? await store.pendingBlobDeletes()
    else { return false }
    return items.contains { KotlinText.equals($0.conversationId, chat) }
  }

  /// Asks the deletes of `chat`, oldest message first, until its connection is gone or the app
  /// leaves.
  private func ask(_ chat: String, account: String, _ store: any BlobDeleteQueue) async throws
    -> (settled: Int, left: Bool)
  {
    let line = asking.withLock { lines in
      let key = CodeUnitKey(account)
      let line = lines[key] ?? AsyncLock()
      lines[key] = line
      return line
    }
    return try await line.withLock {
      var settled = 0
      var left = false
      // Read here: the pass before may have settled some
      for item in try await store.pendingBlobDeletes()
      where KotlinText.equals(item.conversationId, chat) {
        try Task.checkCancellation()
        guard session.checkSessionUsable(), visible() else { break }
        switch try await delete(item) {
        case .done:
          if try await store.blobDeleteDone(itemId: item.id) { settled += 1 }
        case .later:
          left = true
        case .nextConnection:
          return (settled, true)
        }
      }
      return (settled, left)
    }
  }

  private func delete(_ item: AttachmentRecord) async throws -> Outcome {
    // A row that never got a blob has nothing to delete
    guard let blobId = item.blobId else { return .done }
    // The blob is the whistle account's own: its delete goes on that account's link, never the
    // main socket
    guard let lane = try await lanes().laneOf(conversationId: item.conversationId) else {
      return .done
    }
    let result: BlobControlResult<Void>
    do {
      result = try await lane.grants.delete(blobId: blobId)
    } catch {
      try Task.checkCancellation()
      if error is CancellationError { throw error }
      log.warning("Blob delete failed")
      return .later
    }
    switch result {
    case .success: return .done
    case .failed(let failure): return Self.outcomeOf(failure)
    }
  }

  static func outcomeOf(_ failure: BlobControlFailure) -> Outcome {
    switch failure {
    case .refused(code: .gone, _), .refused(code: .forbidden, _), .refused(code: .invalid, _):
      return .done
    case .invalidRequest:
      return .done
    case .featureMissing:
      // A connection that lacks blob/1, even on the second in a row: a rollback can bring it back
      return .nextConnection
    default:
      return failure.retry == .nextConnection ? .nextConnection : .later
    }
  }
}
