/// Whether the app is visible to the user (`docs/protocols/attachments.md`, "On the device"): a
/// user-initiated transfer can be scheduled only then, so an outbox replay that needs one waits for
/// it.
///
/// Building it builds nothing that holds a key.
public protocol AppVisibility: Sendable {
  /// True while one of the app's scenes is in the foreground. Safe to call from any thread.
  func isVisible() -> Bool

  /// Yields each time the app becomes visible while it is iterated, and once at the start when it
  /// is visible already.
  ///
  /// Hot: each access returns a new stream that sees only the starts that happen while it is
  /// iterated, after that first element.
  var starts: AsyncStream<Void> { get }

  /// Yields each time the app leaves the foreground while it is iterated; hot like `starts`, and
  /// with no first element.
  var stops: AsyncStream<Void> { get }
}
