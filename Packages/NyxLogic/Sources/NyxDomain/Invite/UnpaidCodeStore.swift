import Foundation
import NyxFoundation
import os

/// What the attempts at one code keep between retries, in memory only: the claim the mediator
/// stores with the slot and the receive DID that claim was made from. A retry with the same
/// claim gets the same blob back, so a failure after the take costs nothing; a new claim would
/// find the slot gone and burn the code.
public struct CodeAttempt: Sendable {
  public var code: Data
  public var claim: Data
  public let did: String
  /// The invite the slot held, for an attempt that waits longer than the ten minutes the mediator
  /// serves a taken slot.
  public var invite: CodeTake?

  public init(code: Data, claim: Data, did: String, invite: CodeTake? = nil) {
    self.code = code
    self.claim = claim
    self.did = did
    self.invite = invite
  }
}

/// The attempts whose INVITE was refused for payment. Their code is used up by then, so they wait
/// here while the person subscribes, past the sheet's closing and a lock.
///
/// It lives and dies with the process, and nothing of it reaches disk or a log. An attempt older
/// than `timeToLive` is forgotten; its receive DID, which no chat holds, needs no withdrawal: the
/// next connection does not advertise it, and a mailbox is closed as an orphan.
public final class UnpaidCodeStore: Sendable {
  /// As long as a code lives.
  public static let timeToLive: Duration = .seconds(86_400)

  private struct Waiting {
    var attempt: CodeAttempt
    let since: ContinuousClock.Instant
  }

  private let clock: any NyxClock
  private let waiting = OSAllocatedUnfairLock(initialState: [Waiting]())

  public init(clock: any NyxClock = SystemClock()) {
    self.clock = clock
  }

  /// Keeps `attempt`; one that waits already keeps its time.
  public func keep(_ attempt: CodeAttempt) {
    waiting.withLock { waiting in
      prune(&waiting)
      guard !waiting.contains(where: { $0.attempt.code == attempt.code }) else { return }
      waiting.append(Waiting(attempt: attempt, since: clock.monotonicNow))
    }
  }

  public func attempt(for code: Data) -> CodeAttempt? {
    waiting.withLock { waiting in
      prune(&waiting)
      return waiting.first { $0.attempt.code == code }?.attempt
    }
  }

  public func forget(_ code: Data) {
    waiting.withLock { waiting in remove(from: &waiting) { $0.attempt.code == code } }
  }

  public func clear() {
    waiting.withLock { waiting in remove(from: &waiting) { _ in true } }
  }

  private func prune(_ waiting: inout [Waiting]) {
    let now = clock.monotonicNow
    remove(from: &waiting) { now - $0.since > Self.timeToLive }
  }

  private func remove(from waiting: inout [Waiting], where matches: (Waiting) -> Bool) {
    for index in waiting.indices where matches(waiting[index]) {
      waiting[index].attempt.code.wipeBytes()
      waiting[index].attempt.claim.wipeBytes()
    }
    waiting.removeAll(where: matches)
  }
}
