import Foundation

/// The device lists of a root that moves to a new DID with `did-rebind` (navia's
/// `docs/protocol.md`, 7.6): the old root's list ends with it, and the contacts get a list signed
/// under the new root in the same frame.
public protocol RebindLists: Sendable {
  /// The list signed under `new` for the linked devices of `old`, the same one on every call; nil
  /// when the account has no linked device there.
  func listFor(old: String, new: String) async throws -> Data?

  /// The chat moved from `old` to `new`: the devices follow, the old list is retired and the
  /// linked devices are owed the new one.
  func moved(old: String, new: String) async throws

  /// The rebind to `new` was given up: the list signed for it goes.
  func dropped(new: String) async throws
}

/// An account with no linked devices.
public struct NoRebindLists: RebindLists {
  public init() {}

  public func listFor(old: String, new: String) async throws -> Data? { nil }

  public func moved(old: String, new: String) async throws {}

  public func dropped(new: String) async throws {}
}
