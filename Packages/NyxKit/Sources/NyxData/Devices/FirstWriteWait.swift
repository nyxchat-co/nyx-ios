import Foundation
import NyxDomain
import NyxFoundation
import NyxPersistence

/// The wait of a linked device at Maximum before it writes first from a mailbox that the main
/// device's list has just named, so that its first frame is apart in time from the one that brought
/// the list. Nothing is written for a drawn number of hours, and after them until a link-up that may
/// write first: one the sweep dialled, or the one opening the chat dialled. A frame that answers a
/// wake or a redial would leave at a time the app did not draw. The chat is being set up until then.
/// The time is drawn once and kept, and a level below Maximum ends the wait. Once the hours are
/// over, the sweep owes the mailbox a turn to ask our root for a session. A mailbox the person asked
/// for waits no hours: it is owed its link as soon as a list names it.
public struct FirstWriteWait: Sendable {
  private static let hour: Int64 = 60 * 60 * 1_000
  static let wait: ClosedRange<Int64> = 2 * hour...8 * hour

  private let store: DeviceStore
  private let isolated: any IsolatedMailboxes
  private let clock: any NyxClock
  private let draw: @Sendable (ClosedRange<Int64>) -> Int64

  public init(
    store: DeviceStore, isolated: any IsolatedMailboxes, clock: any NyxClock,
    draw: @escaping @Sendable (ClosedRange<Int64>) -> Int64 = { Int64.random(in: $0) }
  ) {
    self.store = store
    self.isolated = isolated
    self.clock = clock
    self.draw = draw
  }

  /// Starts the wait of each of `dids` that is a mailbox and has none yet.
  func begin(_ dids: [String]) async throws {
    for did in dids where await isolated.isIsolated(did) {
      let until =
        try await store.isSetupAsked(did) ? 0 : clock.currentTimeMillis + draw(Self.wait)
      try await store.holdFirstWrite(did, until: until)
    }
  }

  /// Ends the hours of a wait that `did` is in: the person asked for its chat.
  func hasten(_ did: String) async throws {
    if let until = try await store.firstWrite(did), until > 0 {
      try await store.endFirstWriteWait(did)
    }
  }

  /// Whether nothing is to be written from `did` yet. Asked from a link-up of `did` that may write
  /// first, it ends a wait whose hours are over. A wait that cannot be read or ended holds.
  public func holds(_ did: String) async -> Bool {
    guard await isolated.isIsolated(did) else { return false }
    do {
      guard let until = try await store.firstWrite(did), until != DeviceStore.firstWriteOpen
      else { return false }
      if until != 0 && runs(until) { return true }
      guard mayWriteFirst(did) else { return true }
      try await store.openFirstWrite(did)
      return false
    } catch {
      return true
    }
  }

  /// Whether the work in hand is that of a link-up of `did` that may write first.
  private func mayWriteFirst(_ did: String) -> Bool {
    guard SweptLinkUp.active || OpenedLinkUp.active else { return false }
    return MailboxReach.current?.mailbox.map { $0.utf8.elementsEqual(did.utf8) } ?? false
  }

  /// Notes the hours that are over, so the sweep takes their mailboxes, and forgets the waits no
  /// longer needed: below Maximum, or with the mailbox gone.
  /// - Returns: how long until the next one is over, in ms; nil when none runs.
  @discardableResult
  public func release() async -> Int64? {
    var next: Int64?
    do {
      for wait in try await store.firstWrites() {
        if !(await isolated.isIsolated(wait.did)) {
          try await store.dropFirstWrite(wait.did)
        } else if wait.until > 0 {
          if runs(wait.until) {
            next = min(next ?? .max, wait.until - clock.currentTimeMillis)
          } else {
            try await store.endFirstWriteWait(wait.did)
          }
        }
      }
    } catch {
      NyxLog(.chat).warning("The waits of new mailboxes were not read: \(errorTypeName(error))")
    }
    return next
  }

  /// The mailboxes whose hours are over and whose session with our root is still to be asked for.
  public func owed() async -> Set<String> {
    Set(((try? await store.firstWrites()) ?? []).filter { $0.until <= 0 }.map(\.did))
  }

  /// The mailboxes whose hours are over and that no link-up that may write first has reached.
  public func awaitingLinkUp() async -> Set<String> {
    Set(((try? await store.firstWrites()) ?? []).filter { $0.until == 0 }.map(\.did))
  }

  /// The session with our root has been seen to for `did`.
  public func asked(_ did: String) async {
    do {
      if try await store.firstWrite(did) == DeviceStore.firstWriteOpen {
        try await store.dropFirstWrite(did)
      }
    } catch {
      NyxLog(.chat).warning("A first write was not noted: \(errorTypeName(error))")
    }
  }

  /// A time further ahead than any draw, as after a clock set back, is over.
  private func runs(_ until: Int64) -> Bool {
    (1...Self.wait.upperBound).contains(until - clock.currentTimeMillis)
  }
}
