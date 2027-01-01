import Foundation

/// What one reconcile of our ring key in a group does (`docs/protocols/group-calls.md`, "Ring
/// wake"), as a value over what the store holds, so the rules are tested as a table.
///
/// - No key yet: one is made.
/// - A DID that was sent our key and is no longer among the start's recipients (it left, was
///   removed, moved or was unlinked) makes a new key with a higher `n`: every row is owed again,
///   and the DID is advertised anew so the mediator drops the old verifier.
/// - `n` is the hour the key was made at, or one above the last, so that members of two of our
///   groups learn nothing finer of when we made theirs. The first one here goes a day past the
///   hour and one: a restore starts our numbers anew, and members may hold a raised one.
/// - Rows of DIDs that are no recipients any more are deleted.
/// - In a group of at most `GroupCallLimits.ringMaxMembers`, ourselves included, every recipient
///   that has not been queued the current key is queued it; a larger group is queued nothing.
public struct GroupRingKeyPlan: Sendable, Equatable {
  /// The key and its `n` our row holds after the reconcile.
  public let key: Data
  public let n: Int64
  /// A new key was made: our row is written, every other row's `sent_n` cleared, and the DID is
  /// advertised again, as its verifier changed.
  public let renewed: Bool
  /// The rows to delete.
  public let delete: [String]
  /// The recipients to queue the frame to, whose `sent_n` becomes `n`.
  public let queue: [String]

  /// - Parameters:
  ///   - own: our row's key and `n`, nil when we have no row. A key taken back leaves its `n`.
  ///   - sent: each peer row's DID with its `sent_n`.
  ///   - recipients: the DIDs a `gcall-start` of the group fans out to now.
  ///   - members: the group's members, ourselves included.
  ///   - raise: a member may hold another of our devices' keys under us, so our `n` goes a day past
  ///     the hour, the key staying.
  ///   - newKey: makes the bytes of a new key.
  public static func of(
    own: (key: Data?, n: Int64)?, sent: [String: Int64?], recipients: [String], members: Int,
    now: Int64, raise: Bool = false, newKey: () -> Data
  ) -> GroupRingKeyPlan {
    let wanted = Set(recipients)
    let gone = sent.keys.filter { !wanted.contains($0) }.sorted()
    let departed = gone.contains { (sent[$0] ?? nil) != nil }
    var key = own.flatMap(\.key)
    var n = own?.n ?? 0
    var renewed = false
    if key == nil || departed {
      key = newKey()
      renewed = true
    }
    if renewed || raise {
      let hour = now - now % hourMs
      n =
        renewed && n == 0
        ? hour + GroupCallLimits.ringKeyMaxAheadMs + 1
        : max(n + 1, raise ? hour + GroupCallLimits.ringKeyMaxAheadMs : hour)
    }
    let queue =
      members <= GroupCallLimits.ringMaxMembers
      ? recipients.filter { renewed || (sent[$0] ?? nil) != n } : []
    return GroupRingKeyPlan(
      key: key ?? Data(), n: n, renewed: renewed, delete: gone, queue: queue)
  }

  private static let hourMs: Int64 = 60 * 60 * 1_000
}
