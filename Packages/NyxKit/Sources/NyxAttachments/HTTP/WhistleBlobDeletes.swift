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
/// - **When.** A pass runs on `wake()` (the fetch-status write and the PIN) and on each
///   authentication of a whistle link, one at a time, and goes over the queue once; a wake during
///   a pass makes it go once more. Each pass, and each item in it, first checks that the session
///   is usable. A request is written only on an account's link that is up; with none it
///   wakes the link, which dials only while the app is in the foreground, and the next
///   authentication asks again.
/// - **What stays.** The item's row and this device's encrypted copy of it: the source still sees
///   what it sent.
///
/// Built after a PIN only: by the fetch-status write or the PIN's reschedule. The store and the
/// lanes are reached through closures, called by a pass only, as Android's `dagger.Lazy` keeps
/// them. Its passes run in tasks of its own, from the first `wake()` until it is released. No
/// blob id reaches a log, and no error does: a storage failure is logged as such.
public final class WhistleBlobDeletes: Sendable {
  private enum Outcome {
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
  private let connections: @Sendable () -> AsyncStream<Void>
  private let log: NyxLog

  /// Asks for a pass; a request that comes during one is taken once it ends.
  private let wakeUps: AsyncStream<Void>
  private let wakeUp: AsyncStream<Void>.Continuation
  private let state = OSAllocatedUnfairLock(initialState: State())

  /// The deletes of `store`'s items on the lanes of `lanes`, while `session` is usable, run on a
  /// wake and on each authentication of a whistle link `control` announces after the first wake.
  public convenience init(
    session: any SessionUsableCheck,
    store: @escaping @Sendable () throws -> any BlobDeleteQueue,
    lanes: @escaping @Sendable () -> any WhistleBlobLanes,
    control: any WhistleControl
  ) {
    self.init(
      session: session, store: store, lanes: lanes,
      connections: {
        let authentications = control.authentications()
        return AsyncStream { continuation in
          let forwarding = Task {
            for await _ in authentications { continuation.yield() }
            continuation.finish()
          }
          continuation.onTermination = { _ in forwarding.cancel() }
        }
      },
      log: NyxLog(.attachments))
  }

  /// The deletes with `connections`, a stream made when the first wake comes, in place of the
  /// links', and `log`.
  init(
    session: any SessionUsableCheck,
    store: @escaping @Sendable () throws -> any BlobDeleteQueue,
    lanes: @escaping @Sendable () -> any WhistleBlobLanes,
    connections: @escaping @Sendable () -> AsyncStream<Void>,
    log: NyxLog
  ) {
    self.session = session
    self.store = store
    self.lanes = lanes
    self.connections = connections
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
    let wakeUp = wakeUp
    let collecting = Task {
      for await _ in connections { wakeUp.yield() }
    }
    let wakeUps = wakeUps
    let passing = Task { [weak self] in
      for await _ in wakeUps {
        guard let self else { return }
        do {
          _ = try await self.pass()
        } catch {
          if Task.isCancelled { return }
          // A storage failure: the next wake tries again. Nothing of the error, which can quote
          // the database
          self.log.error("Blob deletes not run: storage failed")
        }
        self.state.withLock { $0.passes += 1 }
      }
    }
    state.withLock { $0.tasks = [collecting, passing] }
  }

  /// One pass over every item still owed a delete; returns how many it settled.
  ///
  /// - Throws: `CancellationError`, or what the store throws.
  func pass() async throws -> Int {
    guard session.checkSessionUsable() else { return 0 }
    let store = try store()
    var settled = 0
    // The threads whose account has no connection to ask on: the pass goes on with every other
    // account's
    var waiting = Set<CodeUnitKey>()
    for item in try await store.pendingBlobDeletes() {
      guard session.checkSessionUsable() else { break }
      if waiting.contains(CodeUnitKey(item.conversationId)) { continue }
      switch try await delete(item) {
      case .done:
        if try await store.blobDeleteDone(itemId: item.id) { settled += 1 }
      case .later:
        continue
      case .nextConnection:
        waiting.insert(CodeUnitKey(item.conversationId))
      }
    }
    // A count only: blob ids are the metadata this app keeps out of logs
    if settled > 0 { log.debug("Deleted \(settled) fetched blob(s)") }
    return settled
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

  private static func outcomeOf(_ failure: BlobControlFailure) -> Outcome {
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
