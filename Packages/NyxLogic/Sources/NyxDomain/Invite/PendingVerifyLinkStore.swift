import NyxFoundation

/// The one verification link waiting for the user to confirm it, in memory only: the link as it
/// was opened, for `VerifyLinkCodec` to read again when the sheet is shown. nyx-android's
/// `PendingVerifyLinkStore`.
///
/// It keeps its offer as `PendingInviteStore` keeps an invite code, and so lives and dies with the
/// process: nothing of it reaches disk, a log or a saved state, and it survives the PIN, so a link
/// opened while the app is locked waits here until the sheet can be shown. An entry older than
/// `timeToLive` is forgotten, and a newer `offer(_:)` replaces it.
public final class PendingVerifyLinkStore: Sendable {
  /// One hour.
  public static let timeToLive = PendingInviteStore.timeToLive

  private let offers: PendingInviteStore

  public init(clock: any NyxClock = SystemClock()) {
    offers = PendingInviteStore(clock: clock)
  }

  /// The link waiting to be confirmed, or nil: the one now, then each change to it.
  public var awaiting: AsyncStream<String?> { offers.awaiting }

  /// Replaces whatever waited with `link`.
  public func offer(_ link: String) {
    offers.offer(link)
  }

  /// The user answered, or went away.
  public func cancel() {
    offers.cancel()
  }
}
