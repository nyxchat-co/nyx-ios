import Foundation

/// Where the people of a group sit in its call (`docs/protocols/group-calls.md`, "Seats"): the main
/// device under its account's root DID in that group, every other device under its own device DID.
/// Only the signed device lists say which DID is whose.
public protocol GroupCallSeats: Sendable {
  /// The DID this device sits under in a call of a group where our root is `root`; nil on a linked
  /// device that has none under it yet, or none a call is taken from.
  func ours(root: String) async -> String?

  /// The DID of this device under `root`, whether or not a call is taken from it now: the seat a
  /// call that is on was joined from.
  func standing(root: String) async -> String?

  /// The seats the members `roots` may take, as seat DID to root.
  func of(roots: [String]) async -> [String: String]

  /// The seats our own account may take under `root`, other than `ours`.
  func siblings(root: String, ours: String) async -> Set<String>

  /// The identity keys pinned for our seat `ours`, by peer DID, the current ones first; emitted
  /// again when one of them or a device list changes.
  func changes(ours: String) -> AsyncStream<[String: Data]>
}
