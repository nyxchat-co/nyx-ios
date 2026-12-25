/// Whether the session is open, or how it was closed.
public enum SessionLock: Sendable {
  case open
  /// Closed before a suspension, or about to be, with the lock deadline not reached: a return asks
  /// no PIN.
  case parked
  case locked
}
