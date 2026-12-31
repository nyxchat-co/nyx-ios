import Foundation
import NyxDomain
import NyxFoundation
import os

/// What keeps a linked device's new mailbox apart in time from its link pair, both of which speak
/// from this device. No mailbox is made soon after the pair was up or while a wake for it waits,
/// and after one is made the app does not dial the pair for a while.
public struct LinkPairQuiet: Sendable {
  private static let minute: Int64 = 60 * 1_000
  static let quiet: ClosedRange<Int64> = 10 * minute...40 * minute
  static let heldKey = "link_pair_held_until"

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

  /// Whether the link pair was up too recently, or is about to be.
  func busy() async -> Bool {
    for did in await pairs() {
      if await hitPending(did) { return true }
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
  func hold() {
    do {
      try times.keep(Self.heldKey, now() + draw(Self.quiet))
    } catch {
      NyxLog(.chat).warning("The hold of the link pair was not kept: \(errorTypeName(error))")
    }
  }

  /// The DIDs of the link pair while the app leaves it alone. A hold that cannot be read holds.
  public func held() async -> Set<String> {
    guard anonymity.isOn else { return [] }
    if let until = try? times.due(Self.heldKey),
      !(1...Self.quiet.upperBound).contains(until - now())
    {
      return []
    }
    return Set(await pairs())
  }
}
