import Foundation
import NyxProtocol
import os

/// The control plane's state: the authenticated connection with its session, and the control
/// requests waiting for their answer (`docs/protocols/whistles.md`, "Transport: one socket over Tor
/// per whistle").
///
/// The socket manager feeds it: it publishes a connection as it authenticates, ends it with the
/// socket, and hands over the mediator's direct ACKs, NACKs and content replies, each tagged with
/// the connection it arrived on. `MediatorControlClient` registers a waiter per request and reads
/// the connection. It has no dependencies, so both can hold it.
///
/// A waiter belongs to the connection its request was written on, and only an answer that arrived
/// on that connection completes it: an ACK or a NACK naming its id in `body.ids`, or a content
/// reply naming it as `body.request_id`. A waiter completes once, so a request has one answer, and
/// an answer that names nothing pending changes nothing.
///
/// Ids are matched code unit for code unit, as Kotlin's `ConcurrentHashMap<String, …>` matches
/// them, so two ids that differ only in Unicode normalisation stay two ids.
public final class ControlCorrelator: Sendable {
  /// One request waiting for its answer, on the connection `connectionID`.
  private struct Waiter: Sendable {
    var connectionID: Int
    var answer: AsyncOneShot<ControlResult>
  }

  private let connectionState = StateBroadcast<MediatorConnection?>(nil)
  private let waiters = OSAllocatedUnfairLock(initialState: [WireID: Waiter]())

  public init() {}

  /// The authenticated connection, or nil while there is none.
  public var connection: MediatorConnection? { connectionState.value }

  /// `connection` and every change to it, the current one first.
  public func observeConnection() -> AsyncStream<MediatorConnection?> {
    connectionState.stream()
  }

  /// The number of requests waiting for their answer. For diagnostics and tests.
  public var pendingCount: Int { waiters.withLock { $0.count } }

  /// The connection `connectionID` has authenticated, with the `session` its AUTH ACK carried, or
  /// none from a mediator before navia-server 1.2.8. Replaces the connection on record.
  public func onAuthenticated(connectionID: Int, session: MediatorSession?) {
    connectionState.set(MediatorConnection(id: connectionID, session: session))
  }

  /// Registers a waiter for the request `id` about to be written on the connection
  /// `connectionID`. Called before the write, as an answer can land before the write returns.
  ///
  /// - Returns: the waiter, which completes with `.acked`, `.nacked`, `.replied` or
  ///   `.connectionLost`; or nil when a request with the same id is still waiting, which then
  ///   keeps its waiter.
  public func register(connectionID: Int, id: String) -> AsyncOneShot<ControlResult>? {
    let waiter = Waiter(connectionID: connectionID, answer: AsyncOneShot())
    return waiters.withLock { waiters in
      let key = WireID(id)
      guard waiters[key] == nil else { return nil }
      waiters[key] = waiter
      return waiter.answer
    }
  }

  /// Drops `answer`, the waiter registered for `id`, without completing it. A later registration
  /// of the same id keeps its own.
  public func unregister(_ id: String, _ answer: AsyncOneShot<ControlResult>) {
    waiters.withLock { waiters in
      let key = WireID(id)
      if waiters[key]?.answer === answer { waiters[key] = nil }
    }
  }

  /// The mediator ACKed `ids` on the connection `connectionID`.
  ///
  /// - Returns: how many waiters it completed.
  @discardableResult
  public func onAck(connectionID: Int, ids: [String]) -> Int {
    ids.count { complete(connectionID: connectionID, id: $0, with: .acked) }
  }

  /// The mediator NACKed `ids` on the connection `connectionID` with `code`.
  ///
  /// - Returns: how many waiters it completed.
  @discardableResult
  public func onNack(
    connectionID: Int,
    ids: [String],
    code: NackCode,
    retryAfterSeconds: Int64?
  ) -> Int {
    let nacked = ControlResult.nacked(code: code, retryAfterSeconds: retryAfterSeconds)
    return ids.count { complete(connectionID: connectionID, id: $0, with: nacked) }
  }

  /// The mediator answered `requestID` on the connection `connectionID` with a content reply of
  /// `type` whose body is `body`.
  ///
  /// - Returns: how many waiters it completed: one or none.
  @discardableResult
  public func onReply(connectionID: Int, requestID: String, type: String, body: String) -> Int {
    complete(connectionID: connectionID, id: requestID, with: .replied(type: type, body: body))
      ? 1 : 0
  }

  /// The connection `connectionID` has ended: it is cleared when it is the one on record, and
  /// every request written on it, or on an earlier connection, completes as `.connectionLost`. A
  /// later connection and its requests are left alone.
  public func onConnectionEnded(connectionID: Int) {
    onConnectionDropped(connectionID: connectionID)
    let lost: [AsyncOneShot<ControlResult>] = waiters.withLock { waiters in
      let ended = waiters.filter { $0.value.connectionID <= connectionID }
      for key in ended.keys { waiters[key] = nil }
      return ended.values.map(\.answer)
    }
    for answer in lost { answer.complete(.connectionLost) }
  }

  /// The connection `connectionID` has ended, but answers it received may still be decoding: it
  /// is cleared when it is the one on record, so no new request goes out on it, and its waiters
  /// are left for those answers and for `onConnectionEnded(connectionID:)`.
  public func onConnectionDropped(connectionID: Int) {
    connectionState.update { current in
      guard let current, current.id <= connectionID else { return current }
      return nil
    }
  }

  /// Completes the waiter of `id` with `result` when it was registered on `connectionID`.
  ///
  /// - Returns: true when it did.
  private func complete(connectionID: Int, id: String, with result: ControlResult) -> Bool {
    let answer: AsyncOneShot<ControlResult>? = waiters.withLock { waiters in
      let key = WireID(id)
      guard let waiter = waiters[key], waiter.connectionID == connectionID else { return nil }
      waiters[key] = nil
      return waiter.answer
    }
    return answer?.complete(result) ?? false
  }
}

/// A frame id as the wire carries it, compared and hashed by its UTF-8 code units, as Kotlin's
/// `String.equals` compares them, and not by Swift's canonical equivalence.
struct WireID: Hashable, Sendable {
  let utf8: [UInt8]

  init(_ id: String) {
    utf8 = Array(id.utf8)
  }
}
