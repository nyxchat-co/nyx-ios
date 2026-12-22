import Foundation
import NyxDomain
import NyxFoundation
import NyxPersistence
import os

/// Ends the mailbox of a deleted chat, a group we are out of or an expired invite.
///
/// The end is local at once: the row is closed, which unregisters its wake key and lets the main
/// socket go, and the pay marks of both DIDs are forgotten. The `mailbox-close` frame is not sent
/// then: it waits for a random due time some hours ahead, and the scheduler's sweep sends at most
/// one per gap (`closeNextDue`). Closes that went out together or on a rhythm would tie those
/// mailboxes to one phone, and the mediator's own sweep takes any mailbox that is never closed.
public struct MailboxCloser: MailboxClosing {
  private let store: MailboxStore
  private let channel: any MailboxChannel
  private let funding: (any PayFunding)?
  private let removeKeys: @Sendable (String) async -> Void
  private let delay: @Sendable () -> Int64
  private let gap: @Sendable () -> Int64
  private let now: @Sendable () -> Int64
  private let log: NyxLog

  /// What the closer keeps for the length of the process.
  private struct Session {
    /// The mailboxes whose close was scheduled here, or found due and given a new spread.
    var seen: Set<String> = []
    /// No close goes out before this moment.
    var nextCloseAt: Int64 = 0
  }
  private let session = OSAllocatedUnfairLock(initialState: Session())

  /// `delay` is how long a close waits, in milliseconds: 2 to 10 hours at random. `gap` is the
  /// wait between two closes that go out: 20 to 60 minutes. A mailbox that was never seen in this
  /// session and is overdue (it came due while the app was closed) gets a new `delay` first, so a
  /// run of them never goes out together after an unlock.
  public init(
    store: MailboxStore, channel: any MailboxChannel, funding: (any PayFunding)?,
    removeKeys: @escaping @Sendable (String) async -> Void = { _ in },
    delay: @escaping @Sendable () -> Int64 = {
      Int64.random(in: 2 * 3_600_000...10 * 3_600_000)
    },
    gap: @escaping @Sendable () -> Int64 = {
      Int64.random(in: 20 * 60_000...60 * 60_000)
    },
    now: @escaping @Sendable () -> Int64 = { SystemClock().currentTimeMillis }
  ) {
    self.store = store
    self.channel = channel
    self.funding = funding
    self.removeKeys = removeKeys
    self.delay = delay
    self.gap = gap
    self.now = now
    log = NyxLog(.whistles)
  }

  public func isOpenMailbox(_ did: String) async -> Bool {
    guard let row = try? await store.get(did: did) else { return false }
    return row.state != .closed
  }

  public func closeMailbox(ourDid: String, peerDids: [String]) async {
    if let row = try? await store.get(did: ourDid), row.state != .closed {
      do {
        try await store.scheduleClose(did: ourDid, at: now() + delay())
        session.withLock { _ = $0.seen.insert(ourDid) }
      } catch {
        log.error("A mailbox row was not closed (\(errorTypeName(error)))")
      }
    }
    await funding?.forgetMarks(of: [ourDid] + peerDids)
  }

  /// Sends the `mailbox-close` of the earliest closed mailbox that owes one, is due and has no
  /// frame still queued from its DID. At most one goes out per gap. An unconfirmed close is asked
  /// again after a new wait; a confirmed one ends the mailbox, which nothing dials again. True when
  /// one was due.
  public func closeNextDue() async -> Bool {
    let moment = now()
    guard moment >= session.withLock({ $0.nextCloseAt }),
      let row = try? await store.closeDue(now: moment)
    else { return false }
    if session.withLock({ $0.seen.insert(row.did).inserted }) {
      try? await store.setCloseAt(did: row.did, at: moment + delay())
      return true
    }
    let confirmed = await channel.close(row.did)
    if !confirmed { log.warning("A mailbox close was not confirmed; it is asked again later") }
    try? await store.setCloseAt(did: row.did, at: confirmed ? 0 : now() + delay())
    // The mailbox is over for good: its keys go with it
    if confirmed { await removeKeys(row.did) }
    session.withLock { $0.nextCloseAt = now() + gap() }
    return true
  }

  /// Closes the mailboxes that nothing names, once each has been seen so on two passes a day
  /// apart: a mailbox that was just minted, or whose chat is mid-save, is named by the next one.
  /// A mailbox is named by `named` (our DID of a chat, a group or a live invite), a rotation's new
  /// mailbox by its chat, which is in `chatIds`, and a mailbox its chat is moving back from by the
  /// move itself.
  public func collectOrphans(named: Set<String>, chatIds: Set<String>) async {
    guard let rows = try? await store.all() else { return }
    let moment = now()
    for row in rows where row.state != .closed {
      let isNamed =
        named.contains(row.did)
        || (row.oldDid != nil && row.conversation.map(chatIds.contains) == true)
        || row.movesTo != nil
      if isNamed {
        if row.orphanSeenAt != 0 { try? await store.setOrphanSeen(did: row.did, at: 0) }
      } else if row.orphanSeenAt == 0 {
        try? await store.setOrphanSeen(did: row.did, at: moment)
      } else if moment - row.orphanSeenAt >= Self.day {
        await closeMailbox(ourDid: row.did, peerDids: [])
      }
    }
  }

  static let day: Int64 = 86_400_000
}
