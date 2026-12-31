import Foundation

/// What dismisses a ring that was declined before its call was read (`docs/protocols/calls.md`,
/// "Ring dismiss"): the ring id and the secret of its wake, 16 bytes. It is held in memory only,
/// its bytes are in no description, and it is wiped once used or once no Decline can use it.
public final class DismissToken: @unchecked Sendable, Equatable, CustomStringConvertible,
  CustomDebugStringConvertible, CustomReflectable
{
  /// The bytes of a token.
  public static let length = 16

  private let lock = NSLock()
  private let storage: UnsafeMutableBufferPointer<UInt8>
  private var wiped = false

  /// The token that is `bytes`, or nil when they are not `length`.
  public init?(_ bytes: some Collection<UInt8>) {
    guard bytes.count == Self.length else { return nil }
    storage = .allocate(capacity: Self.length)
    _ = storage.initialize(from: bytes)
  }

  deinit {
    storage.initialize(repeating: 0)
    storage.deallocate()
  }

  /// What `body` makes of the bytes, or nil once they are wiped.
  public func withBytes<Result>(_ body: (UnsafeRawBufferPointer) throws -> Result) rethrows
    -> Result?
  {
    lock.lock()
    defer { lock.unlock() }
    guard !wiped else { return nil }
    return try body(UnsafeRawBufferPointer(storage))
  }

  public func wipe() {
    lock.lock()
    defer { lock.unlock() }
    storage.initialize(repeating: 0)
    wiped = true
  }

  public var isWiped: Bool {
    lock.lock()
    defer { lock.unlock() }
    return wiped
  }

  /// Two tokens of the same bytes, while neither is wiped.
  public static func == (lhs: DismissToken, rhs: DismissToken) -> Bool {
    if lhs === rhs { return true }
    let theirs = rhs.withBytes { Array($0) }
    return theirs != nil && lhs.withBytes { Array($0) } == theirs
  }

  public var description: String { "DismissToken" }
  public var debugDescription: String { "DismissToken" }
  public var customMirror: Mirror { Mirror(self, children: [:]) }
}

/// Tells the mediator that a ring was declined, so the caller's ringing ends.
public protocol RingDismisser: Sendable {
  /// Posts `token`, when this phone may post one now, and wipes it either way. It opens no key,
  /// database or socket, and never reports how it went.
  func dismiss(_ token: DismissToken) async
}
