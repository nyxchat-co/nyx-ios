import os

/// The mailboxes the sweep is dialling, so that the link-up which follows is known as the sweep's.
/// Any other reason to dial one takes the mark back.
final class SweepDials: Sendable {
  private let dids = OSAllocatedUnfairLock(initialState: Set<String>())

  func mark(_ did: String) { _ = dids.withLock { $0.insert(did) } }

  func drop(_ did: String) { _ = dids.withLock { $0.remove(did) } }

  /// Whether `did` was marked, which it no longer is: one link-up is the sweep's.
  func take(_ did: String) -> Bool { dids.withLock { $0.remove(did) != nil } }
}
