import NyxDomain
import NyxFoundation
import NyxProtocol

/// What `InviteLinkIntake.accept(_:)` made of a link.
public enum InviteLinkOutcome: Sendable, Equatable {
  /// Not an invite link, or not a whole one: say "invalid".
  case refused

  /// Parked in a store, to be confirmed on the scan screen (an invite) or in a sheet (a
  /// verification link).
  case accepted
}

/// What an invite link opened from outside becomes: nyx-android's `InviteLinkIntake`, the logic of
/// its `InviteLinkActivity` apart from the activity. It decodes the link and parks what it
/// carried: an invite in the `PendingInviteStore`, for the scan screen, or a verification link
/// (`https://<invite host>/v#<payload>`) in the `PendingVerifyLinkStore`, for its sheet.
///
/// It checks nothing about setup. A link is opened before anything else of the app has run, and
/// the main screen, which exists only past setup and the PIN, shows the confirmation. Nothing
/// about the link is logged.
public struct InviteLinkIntake: Sendable {
  private let store: PendingInviteStore
  private let verifyLinks: PendingVerifyLinkStore
  private let log = NyxLog(.contacts)

  public init(store: PendingInviteStore, verifyLinks: PendingVerifyLinkStore) {
    self.store = store
    self.verifyLinks = verifyLinks
  }

  /// Offers what `link` carries and says so, or refuses it: a nil link, one that is neither
  /// `https://invite.nyxchat.co/i#<payload>` with an invite in it nor `…/v#<payload>` with a
  /// verification link.
  public func accept(_ link: String?) -> InviteLinkOutcome {
    guard let link else {
      log.debug("[INVITE_LINK] Refused: no link")
      return .refused
    }
    if let code = InviteLinkCodec.decode(link) {
      store.offer(code)
      log.debug("[INVITE_LINK] Accepted: kind=invite, stored")
      return .accepted
    }
    guard VerifyLinkCodec.decode(link) != nil else {
      log.debug("[INVITE_LINK] Refused: not an invite, not a verification link")
      return .refused
    }
    // Parked as it came: the sheet reads it again, and shows it only past the PIN
    verifyLinks.offer(link)
    log.debug("[INVITE_LINK] Accepted: kind=verify, stored")
    return .accepted
  }
}
