import FeatureContacts
import Foundation
import NyxDomain
import NyxL10n
import NyxProtocol
import NyxShareCore

/// Where an invite link opened from outside enters the app: the Universal Link of
/// `https://invite.nyxchat.co/i#<payload>`, and of a verification link, `…/v#<payload>`. What
/// nyx-android's `InviteLinkActivity` does with the intent of an App Link. Neither platform has a paste action for a link.
///
/// The link goes through `InviteLinkIntake`, which parks what it carries in the
/// `PendingInviteStore` or the `PendingVerifyLinkStore`; the main screen, which exists only past setup and the PIN, shows the
/// confirmation, so a link that arrives before onboarding or under the lock waits in memory
/// until then. A link that is no invite says "invalid" on the app's banner, where Android shows a
/// toast. Nothing about the link is logged.
///
/// iOS can hand the same link to the app twice (`onOpenURL` and `onContinueUserActivity`), so a
/// link equal to the last one inside `duplicateWindow` is dropped.
@MainActor
public final class InviteLinkEntry {
  /// How long a repeat of the last link counts as the same delivery.
  static let duplicateWindow = Duration.seconds(1)

  private let intake: InviteLinkIntake
  private let qrErrorProvider: any QrErrorProvider
  private let now: @MainActor () -> ContinuousClock.Instant
  /// The share extension opened the app: a share is staged.
  var onShareLink: () -> Void = {}
  private var last: (link: String, at: ContinuousClock.Instant)?

  public init(
    store: PendingInviteStore,
    verifyLinks: PendingVerifyLinkStore,
    qrErrorProvider: any QrErrorProvider,
    now: @escaping @MainActor () -> ContinuousClock.Instant = { .now }
  ) {
    intake = InviteLinkIntake(store: store, verifyLinks: verifyLinks)
    self.qrErrorProvider = qrErrorProvider
    self.now = now
  }

  /// Whether a tap on `url` inside the app goes straight to `open(_:)`: a link the invite codec
  /// takes. iOS does not hand such a link back to the app that opens it, so Safari would show the
  /// install page. Any other page of the domain still opens in the browser, and a verification
  /// link only verifies from a channel outside Nyx.
  static func routesIntoApp(_ url: URL) -> Bool {
    InviteLinkCodec.decode(url.absoluteString) != nil
  }

  /// Takes the link `url` is, from a Universal Link.
  /// The share extension's link says only that a share is staged.
  public func open(_ url: URL?) {
    if url == ShareHandoff.appLink {
      onShareLink()
      return
    }
    #if DEBUG
      if url?.scheme == "nyx" {
        open(link: url.flatMap { Self.debugRewrite($0.absoluteString) })
        return
      }
    #endif
    open(link: url?.absoluteString)
  }

  #if DEBUG
    /// `nyx://invite/i#<payload>` as the Universal Link it stands for, the fragment untouched; nil
    /// for any other `nyx://` URL.
    static func debugRewrite(_ link: String) -> String? {
      let prefix = "nyx://invite/i#"
      guard link.hasPrefix(prefix) else { return nil }
      return "https://invite.nyxchat.co/i#" + link.dropFirst(prefix.count)
    }
  #endif

  /// Takes `link` as text.
  public func open(link: String?) {
    let moment = now()
    if let link, let last, last.link == link, moment - last.at < Self.duplicateWindow { return }
    last = link.map { ($0, moment) }
    if intake.accept(link) == .refused {
      qrErrorProvider.showQrError(.resource(.inviteLinkInvalid))
    }
  }
}
