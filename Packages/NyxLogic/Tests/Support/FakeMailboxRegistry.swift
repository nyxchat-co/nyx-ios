import NyxDomain
import os

/// A `MailboxRegistry` over a list of mailbox DIDs a test sets; a read can be made to fail, and the
/// link-ups it was told of are kept.
public final class FakeMailboxRegistry: MailboxRegistry {
  private struct State: Sendable {
    var dids: [String] = []
    var restoreCounts: [String: Int] = [:]
    var readFailure: (any Error)?
    var linkedUp: [String] = []
    var rotating: [String] = []
    var movingBack: [String] = []
    var callPeers: [String: [String?]] = [:]
    var openCallPeers: Set<String> = []
    var callPeerStreams: [String: [AsyncStream<String?>.Continuation]] = [:]
  }

  private let state = OSAllocatedUnfairLock(initialState: State())

  public init(dids: [String] = []) {
    state.withLock { $0.dids = dids }
  }

  /// What `mailboxDids()` answers.
  public var dids: [String] {
    get { state.withLock { $0.dids } }
    set { state.withLock { $0.dids = newValue } }
  }

  /// Every `mailboxDids()` throws `error` while it is set.
  public func failReads(with error: (any Error)?) {
    state.withLock { $0.readFailure = error }
  }

  public func setRestoreCount(_ count: Int, of did: String) {
    state.withLock { $0.restoreCounts[did] = count }
  }

  /// The DIDs `onLinkUp` was called for, in order.
  public var linkedUp: [String] { state.withLock { $0.linkedUp } }

  public func mailboxDids() async throws -> [String] {
    let (dids, failure) = state.withLock { ($0.dids, $0.readFailure) }
    if let failure { throw failure }
    return dids
  }

  /// What `rotatingOldDids()` answers.
  public var rotating: [String] {
    get { state.withLock { $0.rotating } }
    set { state.withLock { $0.rotating = newValue } }
  }

  public func rotatingOldDids() async throws -> [String] { rotating }

  /// What `movingBackDids()` answers.
  public var movingBack: [String] {
    get { state.withLock { $0.movingBack } }
    set { state.withLock { $0.movingBack = newValue } }
  }

  public func movingBackDids() async throws -> [String] { movingBack }

  public func restoreCount(of mailboxDid: String) async throws -> Int? {
    state.withLock { $0.restoreCounts[mailboxDid] }
  }

  /// What `callPeers(mailboxDid:)` yields for `did`, in order, before it ends; with `staysOpen`
  /// the stream waits for `emitCallPeer` instead of ending.
  public func setCallPeers(_ peers: [String?], of did: String, staysOpen: Bool = false) {
    state.withLock {
      $0.callPeers[did] = peers
      if staysOpen { $0.openCallPeers.insert(did) } else { $0.openCallPeers.remove(did) }
    }
  }

  /// Yields `peer` on every open stream of `did`.
  public func emitCallPeer(_ peer: String?, of did: String) {
    let streams = state.withLock { $0.callPeerStreams[did] ?? [] }
    for stream in streams { stream.yield(peer) }
  }

  public func callPeers(mailboxDid: String) -> AsyncStream<String?> {
    let (peers, open) = state.withLock {
      ($0.callPeers[mailboxDid] ?? [], $0.openCallPeers.contains(mailboxDid))
    }
    return AsyncStream { continuation in
      for peer in peers { continuation.yield(peer) }
      if open {
        state.withLock { $0.callPeerStreams[mailboxDid, default: []].append(continuation) }
      } else {
        continuation.finish()
      }
    }
  }

  public func onLinkUp(mailboxDid: String) async throws {
    state.withLock { $0.linkedUp.append(mailboxDid) }
  }
}
