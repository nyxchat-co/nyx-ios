import Foundation
import NyxDomain
import NyxFoundation
import NyxWake
import NyxWhistle

/// The scheduler's hands on the mailbox links: which mailboxes this phone has, and a dial or a hang
/// up of one. A mailbox counts as last connected and last in traffic when it last authenticated.
struct MailboxLinksDialer: MailboxDialer {
  let links: MailboxLinks
  let directory: @Sendable () -> any MailboxDirectory
  let closeDue: @Sendable () async -> Bool
  let noteWoken: @Sendable (Set<String>) async -> Void

  func mailboxes() async -> [MailboxActivity] {
    let rows = (try? await directory().activities()) ?? []
    return rows.map {
      MailboxActivity(
        did: $0.did, lastConnectedAtMs: $0.lastAuthAtMs, lastTrafficAtMs: $0.lastAuthAtMs,
        owes: $0.owes)
    }
  }

  func mailbox(of slot: String) async -> String? {
    let owners = (try? await directory().wakeKeyOwners()) ?? []
    guard let key = WakeSlot.key(of: slot, among: owners.map(\.wakeKey)) else { return nil }
    return owners.first { $0.wakeKey == key }?.did
  }

  func dial(_ did: String) async -> Bool {
    guard await links.hasRow(did) else { return false }
    links.wake(did)
    return await links.awaitUp(did, timeout: AppConstants.Mailbox.bringUpTimeout)
  }

  func woken(_ dids: Set<String>) async { await noteWoken(dids) }

  func hangUp(_ did: String) async {
    links.hangUp(did)
  }

  func closeNextDue() async -> Bool { await closeDue() }

  func isUp(_ did: String) async -> Bool { links.isUp(did) }

  func isReady() async -> Bool { links.torReady() }

  func awaitReady() async { await links.awaitTor() }

  func giveUp(_ did: String) async { links.giveUp(did) }
}
