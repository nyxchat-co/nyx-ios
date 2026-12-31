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
/// - **When.** A pass over every account runs on `wake()` (the fetch-status write and the PIN);
///   a wake during a pass makes it go once more. An account that must not be seen with another (a
///   whistle account at every level, a mailbox at Maximum) is reached in its turn (`ChatTurns`, the
///   line of the transfers): after a gap, its link brought up, then its deletes. An authentication
///   of a link asks that account alone, at once, on the link that is up. Requests go one at a
///   time. Each pass, and each item in it, first checks that the session is usable. A request is
///   written only on an account's link that is up; with none it wakes the link, which dials only
///   while the app is in the foreground, and the next authentication asks again.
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
  }

  private let session: any SessionUsableCheck
  private let store: @Sendable () throws -> any BlobDeleteQueue
  private let lanes: @Sendable () -> any WhistleBlobLanes
  private let connections: @Sendable () -> AsyncStream<String>
  private let thread: @Sendable (String) async throws -> WhistleThread?
  private let awaitUp: @Sendable (String) async -> Bool
  private let giveUp: @Sendable (String) -> Void
  private let maximum: @Sendable () -> Bool
  private let turns: ChatTurns
  private let log: NyxLog

  /// The requests of a pass over every account and of an authentication's go one at a time.
  private let asking = AsyncLock()

  /// Asks for a pass; a request that comes during one is taken once it ends.
  private let wakeUps: AsyncStream<Void>
  private let wakeUp: AsyncStream<Void>.Continuation
  private let state = OSAllocatedUnfairLock(initialState: State())

  /// The deletes of `store`'s items on the lanes of `lanes`, while `session` is usable, run on a
  /// wake and on each authentication of a link `control` announces after the first wake.
  public convenience init(
    session: any SessionUsableCheck,
    store: @escaping @Sendable () throws -> any BlobDeleteQueue,
    lanes: @escaping @Sendable () -> any WhistleBlobLanes,
    control: any WhistleControl,
    threads: any WhistleThreads,
    awaitUp: @escaping @Sendable (String) async -> Bool,
    giveUp: @escaping @Sendable (String) -> Void,
    maximum: @escaping @Sendable () -> Bool,
    turns: ChatTurns
  ) {
    self.init(
      session: session, store: store, lanes: lanes,
      connections: { control.authentications() },
      thread: { try await threads.thread(conversationId: $0) }, awaitUp: awaitUp, giveUp: giveUp,
      maximum: maximum, turns: turns, log: NyxLog(.attachments))
  }

  /// The deletes with `connections`, a stream made when the first wake comes, in place of the
  /// links', and `log`.
  init(
    session: any SessionUsableCheck,
    store: @escaping @Sendable () throws -> any BlobDeleteQueue,
    lanes: @escaping @Sendable () -> any WhistleBlobLanes,
    connections: @escaping @Sendable () -> AsyncStream<String>,
    thread: @escaping @Sendable (String) async throws -> WhistleThread?,
    awaitUp: @escaping @Sendable (String) async -> Bool,
    giveUp: @escaping @Sendable (String) -> Void,
    maximum: @escaping @Sendable () -> Bool,
    turns: ChatTurns,
    log: NyxLog
  ) {
    self.session = session
    self.store = store
    self.lanes = lanes
    self.connections = connections
    self.thread = thread
    self.awaitUp = awaitUp
    self.giveUp = giveUp
    self.maximum = maximum
    self.turns = turns
    self.log = log
    (wakeUps, wakeUp) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(1))
  }

  deinit {
    wakeUp.finish()
    for task in state.withLock({ $0.tasks }) { task.cancel() }
  }

  /// How many passes have ended, for tests, which wait for one.
  var passCount: Int { state.withLock { $0.passes } }

  /// Something may be owed: an item was marked, or a PIN made the session usable. Only asks for a
  /// pass.
  public func wake() {
    start()
    wakeUp.yield()
  }

  private func start() {
    let first = state.withLock { state in
      defer { state.started = true }
      return !state.started
    }
    guard first else { return }
    let connections = connections()
    let authenticated = Task { [weak self] in
      for await did in connections {
        guard let self else { return }
        await run { try await self.pass(of: did) }
      }
    }
    let wakeUps = wakeUps
    let passing = Task { [weak self] in
      for await _ in wakeUps {
        guard let self else { return }
        await run { try await self.pass() }
      }
    }
    state.withLock { $0.tasks = [authenticated, passing] }
  }

  private func run(_ pass: () async throws -> Int) async {
    do {
      _ = try await pass()
    } catch {
      if Task.isCancelled { return }
      // A storage failure: the next wake tries again. Nothing of the error, which can quote
      // the database
      log.error("Blob deletes not run: storage failed")
    }
    state.withLock { $0.passes += 1 }
  }

  /// One pass over every item still owed a delete, or over those of the account `did` alone;
  /// returns how many it settled.
  ///
  /// - Throws: `CancellationError`, or what the store throws.
  func pass(of did: String? = nil) async throws -> Int {
    guard session.checkSessionUsable() else { return 0 }
    let store = try store()
    var chats: [String] = []
    var seen = Set<CodeUnitKey>()
    for item in try await store.pendingBlobDeletes()
    where seen.insert(CodeUnitKey(item.conversationId)).inserted {
      chats.append(item.conversationId)
    }
    var settled = 0
    for chat in chats {
      guard session.checkSessionUsable() else { break }
      let thread = try await thread(chat)
      if let did {
        // The link of this account is up: its own deletes, and no other's
        guard let thread, KotlinText.equals(thread.whistleDid, did) else { continue }
        settled += try await ask(chat, store)
      } else if let thread, thread.isOpen, !thread.isMailbox || maximum() {
        settled += try await inTurn(chat, thread.whistleDid, store)
      } else {
        settled += try await ask(chat, store)
      }
    }
    // A count only: blob ids are the metadata this app keeps out of logs
    if settled > 0 { log.debug("Deleted \(settled) fetched blob(s)") }
    return settled
  }

  /// The deletes of `chat`, in the turn of its account `did`: after a gap, on the link brought up.
  private func inTurn(_ chat: String, _ did: String, _ store: any BlobDeleteQueue) async throws
    -> Int
  {
    let result = OSAllocatedUnfairLock<Result<Int, any Error>>(initialState: .success(0))
    let turn = turns.take(
      ready: { [session] in session.checkSessionUsable() },
      { [weak self] in
        guard let self else { return false }
        // A link that does not come up is asked at its next authentication
        if await awaitUp(did) {
          do {
            let settled = try await ask(chat, store)
            result.withLock { $0 = .success(settled) }
          } catch {
            result.withLock { $0 = .failure(error) }
          }
        } else {
          giveUp(did)
        }
        return true
      })
    await withTaskCancellationHandler {
      await turn.value
    } onCancel: {
      turn.cancel()
    }
    try Task.checkCancellation()
    return try result.withLock { $0 }.get()
  }

  /// Asks the deletes of `chat`, oldest message first, until its connection is gone.
  private func ask(_ chat: String, _ store: any BlobDeleteQueue) async throws -> Int {
    try await asking.withLock {
      var settled = 0
      // Read here: the pass before may have settled some
      for item in try await store.pendingBlobDeletes()
      where KotlinText.equals(item.conversationId, chat) {
        guard session.checkSessionUsable() else { break }
        switch try await delete(item) {
        case .done:
          if try await store.blobDeleteDone(itemId: item.id) { settled += 1 }
        case .later:
          continue
        case .nextConnection:
          return settled
        }
      }
      return settled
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
