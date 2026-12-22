import Foundation

/// What one reconcile of our ring key in a group does (`docs/protocols/group-calls.md`, "Ring
/// wake"), as a value over what the store holds, so the rules are tested as a table.
///
/// - No key yet: one is made.
/// - A DID that was sent our key and is no longer among the start's recipients (it left, was
///   removed, moved or was unlinked) makes a new key with a higher `n`: every row is owed again,
///   and the DID is advertised anew so the mediator drops the old verifier.
/// - Rows of DIDs that are no recipients any more are deleted.
/// - In a group of at most `GroupCallLimits.ringMaxMembers`, ourselves included, every recipient
///   that has not been queued the current key is queued it; a larger group is queued nothing.
public struct GroupRingKeyPlan: Sendable, Equatable {
  /// The key and its `n` our row holds after the reconcile.
  public let key: Data
  public let n: Int64
  /// A new key was made: our row is written, every other row's `sent_n` cleared.
  public let renewed: Bool
  /// The DID's verifier changed, so it is advertised again.
  public let advertise: Bool
  /// The rows to delete.
  public let delete: [String]
  /// The recipients to queue the frame to, whose `sent_n` becomes `n`.
  public let queue: [String]

  /// - Parameters:
  ///   - own: our row's key and `n`, nil when we have none.
  ///   - sent: each peer row's DID with its `sent_n`.
  ///   - recipients: the DIDs a `gcall-start` of the group fans out to now.
  ///   - members: the group's members, ourselves included.
  ///   - newKey: makes the bytes of a new key.
  public static func of(
    own: (key: Data, n: Int64)?, sent: [String: Int64?], recipients: [String], members: Int,
    now: Int64, newKey: () -> Data
  ) -> GroupRingKeyPlan {
    let wanted = Set(recipients)
    let gone = sent.keys.filter { !wanted.contains($0) }.sorted()
    let departed = gone.contains { (sent[$0] ?? nil) != nil }
    var key = own?.key
    var n = own?.n ?? 0
    var renewed = false
    if key == nil || departed {
      key = newKey()
      n = max(now, n + 1)
      renewed = true
    }
    let queue =
      members <= GroupCallLimits.ringMaxMembers
      ? recipients.filter { renewed || (sent[$0] ?? nil) != n } : []
    return GroupRingKeyPlan(
      key: key ?? Data(), n: n, renewed: renewed, advertise: renewed, delete: gone, queue: queue)
  }
}
