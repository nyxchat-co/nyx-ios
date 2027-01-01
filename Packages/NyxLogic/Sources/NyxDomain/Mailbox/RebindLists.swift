import Foundation

/// The device lists of a root that moves to a new DID with `did-rebind` (navia's
/// `docs/protocol.md`, 7.6): the old root's list ends with it, and the contacts get a list signed
/// under the new root in the same frame.
public protocol RebindLists: Sendable {
  /// The list signed under `new` for the linked devices of `old`, the same one on every call; nil
  /// when the account has no linked device there.
  func listFor(old: String, new: String) async throws -> Data?

  /// The chat moved from `old` to `new`: the devices follow, the old list is retired and the
  /// linked devices are owed the new one. It only writes: it is part of the move's transaction.
  func moved(old: String, new: String) async throws

  /// After that transaction, and outside any, since it waits for the network: what `moved` queued
  /// goes out, and the reports kept until a move are taken.
  func sendMoved() async throws

  /// After the move to `new` is stored: a list under `new` that does not name every device filed
  /// there, one reported while the answer was awaited, is signed anew.
  func settle(new: String) async throws

  /// `settle` for every move a run ended before it had settled.
  func settleLeft() async throws

  /// The rebind to `new` was given up: the list signed for it goes.
  func dropped(new: String) async throws

  /// Takes the reports of linked devices that were kept until their chat had moved, where they may
  /// be taken now.
  func takeHeld() async throws
}

/// An account with no linked devices.
public struct NoRebindLists: RebindLists {
  public init() {}

  public func listFor(old: String, new: String) async throws -> Data? { nil }

  public func moved(old: String, new: String) async throws {}

  public func sendMoved() async throws {}

  public func settle(new: String) async throws {}

  public func settleLeft() async throws {}

  public func dropped(new: String) async throws {}

  public func takeHeld() async throws {}
}
