import Foundation
import NyxDomain
import NyxFoundation
import NyxWake
import NyxWhistle

/// What the dialer and a chat on screen ask of the mailbox links (`MailboxLinks`).
protocol MailboxLinkControl: Sendable {
  func isUp(_ mailboxDid: String) -> Bool
  func hasRow(_ mailboxDid: String) async -> Bool
  func wake(_ mailboxDid: String)
  func awaitUp(_ mailboxDid: String, timeout: Duration) async -> Bool
  func pin(_ mailboxDid: String)
  func unpin(_ mailboxDid: String)
  func hangUp(_ mailboxDid: String)
  func isHeldForCall(_ mailboxDid: String) -> Bool
  func torReady() -> Bool
  func awaitTor() async
  func giveUp(_ mailboxDid: String)
}

extension MailboxLinks: MailboxLinkControl {}

/// The scheduler's hands on the mailbox links: which mailboxes this phone has, and a dial or a hang
/// up of one. A mailbox counts as last connected and last in traffic when it last authenticated.
struct MailboxLinksDialer: MailboxDialer {
  let links: any MailboxLinkControl
  let directory: @Sendable () -> any MailboxDirectory
  let closeDue: @Sendable () async -> Bool
  let marks: MailboxDialMarks
  let report: @Sendable (_ openFor: Duration) async -> String?
  let leftAlone: @Sendable () async -> Set<String>
  let askOwed: @Sendable () async -> Set<String>
  /// The mailboxes whose first-write hours are over and that no link-up has written from.
  let awaitingLinkUp: @Sendable () async -> Set<String>
  /// The mailboxes whose chat has a transfer running.
  let transferring: @Sendable () async -> Set<String>

  func mailboxes() async -> [MailboxActivity] {
    let rows = (try? await directory().activities()) ?? []
    let asks = await askOwed()
    return rows.map {
      MailboxActivity(
        did: $0.did, lastConnectedAtMs: $0.lastAuthAtMs, lastTrafficAtMs: $0.lastAuthAtMs,
        owes: $0.owes || asks.contains($0.did))
    }
  }

  func mailbox(of slot: String) async -> String? {
    let owners = (try? await directory().wakeKeyOwners()) ?? []
    guard let key = WakeSlot.key(of: slot, among: owners.map(\.wakeKey)) else { return nil }
    return owners.first { $0.wakeKey == key }?.did
  }

  func dial(_ did: String) async -> Bool {
    marks.notSweeping(did)
    return await bring(did)
  }

  func dialForSweep(_ did: String) async -> Bool {
    // The link-up of a link that is up already was not the sweep's
    if links.isUp(did) { return true }
    marks.sweeping(did)
    let up = await bring(did)
    if !up { marks.notSweeping(did) }
    return up
  }

  private func bring(_ did: String) async -> Bool {
    guard await links.hasRow(did) else { return false }
    links.wake(did)
    return await links.awaitUp(did, timeout: AppConstants.Mailbox.bringUpTimeout)
  }

  func woken(_ dids: Set<String>) async { marks.woken(dids) }

  func reportDue(openFor age: Duration) async -> String? { await report(age) }

  func held() async -> Set<String> { await leftAlone() }

  func awaitingFirstWrite() async -> Set<String> {
    let waiting = await awaitingLinkUp()
    if waiting.isEmpty { return [] }
    return await waiting.subtracting(transferring()).filter { !links.isHeldForCall($0) }
  }

  func hangUp(_ did: String) async {
    links.hangUp(did)
  }

  func closeNextDue() async -> Bool { await closeDue() }

  func isUp(_ did: String) async -> Bool { links.isUp(did) }

  func isReady() async -> Bool { links.torReady() }

  func awaitReady() async { await links.awaitTor() }

  func giveUp(_ did: String) async { links.giveUp(did) }
}
