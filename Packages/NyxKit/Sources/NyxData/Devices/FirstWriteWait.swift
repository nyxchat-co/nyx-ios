import Foundation
import NyxDomain
import NyxFoundation
import NyxPersistence

/// The hours a linked device at Maximum lets pass before it writes first from a mailbox that the
/// main device's list has just named, so that its first frame is apart in time from the one that
/// brought the list. The chat is being set up until then. The time is drawn once and kept, and a
/// level below Maximum ends the wait. Once it is over, the sweep owes the mailbox a turn to ask our
/// root for a session.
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
      try await store.holdFirstWrite(did, until: clock.currentTimeMillis + draw(Self.wait))
    }
  }

  /// Whether nothing is to be written from `did` yet. A wait that cannot be read holds.
  public func holds(_ did: String) async -> Bool {
    guard await isolated.isIsolated(did) else { return false }
    do {
      guard let until = try await store.firstWrite(did) else { return false }
      return until != 0 && runs(until)
    } catch {
      return true
    }
  }

  /// Ends the waits that are over, so their chats show as set up, and forgets those that are no
  /// longer needed: below Maximum, or with the mailbox gone.
  /// - Returns: how long until the next one is over, in ms; nil when none runs.
  @discardableResult
  public func release() async -> Int64? {
    var next: Int64?
    do {
      for wait in try await store.firstWrites() {
        if !(await isolated.isIsolated(wait.did)) {
          try await store.dropFirstWrite(wait.did)
        } else if wait.until != 0 {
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

  /// The mailboxes whose wait is over and whose session with our root is still to be asked for.
  public func owed() async -> Set<String> {
    Set(((try? await store.firstWrites()) ?? []).filter { $0.until == 0 }.map(\.did))
  }

  /// The session with our root has been seen to for `did`.
  public func asked(_ did: String) async {
    do {
      if try await store.firstWrite(did) == 0 { try await store.dropFirstWrite(did) }
    } catch {
      NyxLog(.chat).warning("A first write was not noted: \(errorTypeName(error))")
    }
  }

  /// A time further ahead than any draw, as after a clock set back, is over.
  private func runs(_ until: Int64) -> Bool {
    (1...Self.wait.upperBound).contains(until - clock.currentTimeMillis)
  }
}
