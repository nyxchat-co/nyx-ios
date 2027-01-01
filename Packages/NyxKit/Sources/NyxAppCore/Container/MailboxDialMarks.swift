import NyxData
import NyxDomain
import NyxFoundation
import os

/// Which dial the next link-up of a mailbox answers: the sweep's, or the one that opening its chat
/// made. A mark is used once, so a link dialled again after its socket closed has none, and neither
/// has one a wake had dialled.
final class MailboxDialMarks: Sendable {
  private struct Marks {
    var swept: Set<String> = []
    var opened: Set<String> = []
  }

  private let marks = OSAllocatedUnfairLock(initialState: Marks())

  func sweeping(_ did: String) { _ = marks.withLock { $0.swept.insert(did) } }

  /// Something other than the sweep asks the scheduler to dial `did`, or the sweep's dial did not
  /// come up.
  func notSweeping(_ did: String) { _ = marks.withLock { $0.swept.remove(did) } }

  /// The session ended: no link-up of the next one answers a dial of this one.
  func reset() { marks.withLock { $0 = Marks() } }

  func woken(_ dids: Set<String>) {
    marks.withLock {
      $0.swept.subtract(dids)
      $0.opened.subtract(dids)
    }
  }

  /// The chat whose mailbox is `did` came on screen: its link is kept open, and a dial made for
  /// that is the opening's. A link that is up brings no link-up the mark could answer, and a dial
  /// that does not come up in time leaves none for a later one.
  func openChat(_ did: String, links: any MailboxLinkControl) {
    let dials = !links.isUp(did)
    if dials { _ = marks.withLock { $0.opened.insert(did) } }
    links.pin(did)
    guard dials else { return }
    Task { [self] in
      if await !links.awaitUp(did, timeout: AppConstants.Mailbox.bringUpTimeout) {
        _ = marks.withLock { $0.opened.remove(did) }
      }
    }
  }

  func closeChat(_ did: String, links: any MailboxLinkControl) {
    _ = marks.withLock { $0.opened.remove(did) }
    links.unpin(did)
  }

  /// Runs `work` for the link-up of `did` that just came, bound to the dial it answers. Read before
  /// the task starts: a later link-up of the same mailbox is not that dial's.
  func linkUp(of did: String, _ work: @escaping @Sendable (String) async -> Void)
    -> Task<Void, Never>
  {
    let (swept, opened) = marks.withLock {
      ($0.swept.remove(did) != nil, $0.opened.remove(did) != nil)
    }
    return Task {
      await SweptLinkUp.$active.withValue(swept) {
        await OpenedLinkUp.$active.withValue(opened) { await work(did) }
      }
    }
  }
}
