/// Whether the mediator told this phone that the account moved to another one (WebSocket close
/// code 4001 "superseded").
///
/// Persistent: once set, the phone neither connects nor receives until it is erased, which also
/// clears the flag.
public protocol AccountSupersededRepository: Sendable {
  /// True from the 4001 close on, across restarts. Android's `StateFlow` value.
  var isSuperseded: Bool { get }

  /// The flag as this process holds it, never read from the store: for a caller that holds a lock,
  /// where a read of the Keychain must not run. A flag set in an earlier process, which no read of
  /// `isSuperseded` has loaded yet, is not seen here.
  var isSupersededInMemory: Bool { get }

  /// `isSuperseded`, the current value first and then each change. Android's `StateFlow`: each
  /// call returns a new stream, which ends when its reader is cancelled.
  func observeIsSuperseded() -> AsyncStream<Bool>

  /// Records the close, before this returns. It does not throw: the flag is set in memory first,
  /// so a write the Keychain refuses still stops every dial of this process.
  func markSuperseded()
}
