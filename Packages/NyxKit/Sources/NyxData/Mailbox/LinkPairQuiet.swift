import Foundation
import NyxDomain
import NyxFoundation
import os

/// What keeps a linked device's new mailbox apart in time from its link pair, both of which speak
/// from this device. No mailbox is made soon after the pair was up or while a wake for it is about
/// to dial it. While one is ready and waits for that, and for a while after one is made, the app
/// does not dial the pair by itself.
public struct LinkPairQuiet: Sendable {
  private static let minute: Int64 = 60 * 1_000
  static let quiet: ClosedRange<Int64> = 10 * minute...40 * minute
  static let heldKey = "link_pair_held_until"
  /// The sessions in which a ready mailbox may keep the app off the pair, and where the count of
  /// them is kept.
  static let heldSessions: Int64 = 3
  static let sessionsKey = "link_pair_held_sessions"

  private let pairs: @Sendable () async -> [String]
  private let lastUp: @Sendable (_ did: String) async -> Int64
  private let hitPending: @Sendable (_ did: String) async -> Bool
  private let times: MailboxMoveTimes
  private let anonymity: any MaximumAnonymityRepository
  private let now: @Sendable () -> Int64
  private let draw: @Sendable (ClosedRange<Int64>) -> Int64
  /// The window drawn for one link-up, so that looking again does not draw a shorter one.
  private let window = OSAllocatedUnfairLock<(up: Int64, length: Int64)?>(initialState: nil)

  /// - Parameters:
  ///   - pairs: our DIDs of the link pairs that are mailboxes.
  ///   - lastUp: when the link of one last authenticated, in epoch ms; 0 when never.
  ///   - hitPending: whether a wake for one has not been answered by a link-up yet.
  public init(
    pairs: @escaping @Sendable () async -> [String],
    lastUp: @escaping @Sendable (String) async -> Int64,
    hitPending: @escaping @Sendable (String) async -> Bool, times: MailboxMoveTimes,
    anonymity: any MaximumAnonymityRepository,
    now: @escaping @Sendable () -> Int64 = { SystemClock().currentTimeMillis },
    draw: @escaping @Sendable (ClosedRange<Int64>) -> Int64 = { Int64.random(in: $0) }
  ) {
    self.pairs = pairs
    self.lastUp = lastUp
    self.hitPending = hitPending
    self.times = times
    self.anonymity = anonymity
    self.now = now
    self.draw = draw
  }

  /// Whether the link pair was up too recently, or is about to be. A wake for a pair the app leaves
  /// alone dials nothing.
  func busy() async -> Bool {
    let left = holds()
    for did in await pairs() {
      if !left, await hitPending(did) { return true }
      let up = await lastUp(did)
      if up == 0 { continue }
      let length = window.withLock { kept in
        if let kept, kept.up == up { return kept.length }
        let length = draw(Self.quiet)
        kept = (up, length)
        return length
      }
      if abs(now() - up) < length { return true }
    }
    return false
  }

  /// A mailbox is being made: the pair is not dialled by the app itself for a while.
  func hold() { keep(Self.heldKey, now() + draw(Self.quiet)) }

  /// The DIDs of the link pair while the app leaves it alone.
  public func held() async -> Set<String> {
    guard anonymity.isOn, holds() else { return [] }
    return Set(await pairs())
  }

  /// A mailbox is ready and the pair is busy: the app leaves it alone, so that a quiet time comes.
  func mintWaits() {
    guard (try? times.due(Self.sessionsKey)) == 0 else { return }
    keep(Self.sessionsKey, 1)
  }

  /// Nothing waits for the pair any more.
  func release() {
    guard let sessions = try? times.due(Self.sessionsKey), sessions != 0 else { return }
    keep(Self.sessionsKey, 0)
  }

  /// A session opened. After `heldSessions` of them the app dials the pair again.
  func sessionStarted() {
    guard let sessions = try? times.due(Self.sessionsKey), sessions != 0 else { return }
    keep(Self.sessionsKey, sessions < Self.heldSessions ? sessions + 1 : 0)
  }

  /// A count or a time that cannot be read holds.
  private func holds() -> Bool {
    guard let sessions = try? times.due(Self.sessionsKey), let until = try? times.due(Self.heldKey)
    else { return true }
    return sessions != 0 || (1...Self.quiet.upperBound).contains(until - now())
  }

  private func keep(_ key: String, _ value: Int64) {
    do {
      try times.keep(key, value)
    } catch {
      NyxLog(.chat).warning("The hold of the link pair was not kept: \(errorTypeName(error))")
    }
  }
}
