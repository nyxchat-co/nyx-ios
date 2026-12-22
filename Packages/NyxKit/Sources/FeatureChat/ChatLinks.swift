import Foundation
import NyxL10n
import NyxProtocol
import SwiftUI

/// Where a link leaves the app: nyx-android's `LinkOpener`. Only http and https are opened, in
/// whatever app takes them: nothing of Nyx's inside the page, and never a verification link,
/// which would come back to Nyx's own link handler: a link only verifies from the channel
/// outside Nyx.
enum LinkOpener {
  /// Opens `link` the way a tap on it does, and says through `refused` why it did not: the words
  /// of a verification link, or those of a link no app takes.
  @MainActor
  static func open(
    _ link: String, using openURL: OpenURLAction,
    refused: @escaping @MainActor @Sendable (L10nKey) -> Void
  ) {
    guard let target = urlToOpen(link) else {
      refused(VerifyLinkCodec.pointsAtVerification(link) ? .chatLinkVerifyOutside : .chatLinkNoApp)
      return
    }
    openURL(target) { accepted in
      if !accepted { refused(.chatLinkNoApp) }
    }
  }

  /// The URL to hand the system for `link`, or nil when it is not a web link: the scheme is read
  /// without case, as `normalizeScheme` does, and the address must name a host. A verification
  /// link is none.
  ///
  /// Stricter than Android's `toUri()`, which takes whatever parses: a `URL` that has no host, or
  /// does not read as a URL at all, is not opened. Neither is one whose host is not the host the
  /// confirm modal and the domain card name (`LinkDetector.hostOf`): `URL(string:)` keeps a
  /// backslash in the user info where a browser ends the authority at it, so
  /// `https://bank.com\@evil.com/` shows `bank.com` and would open `evil.com`.
  static func urlToOpen(_ link: String) -> URL? {
    guard !VerifyLinkCodec.pointsAtVerification(link), let url = URL(string: link),
      let scheme = url.scheme?.lowercased(),
      scheme == "https" || scheme == "http",
      let host = url.host, !host.isEmpty,
      host.lowercased() == LinkDetector.hostOf(link).lowercased()
    else { return nil }
    return url
  }
}

/// What a tap on a link or on a preview card does: it opens the page, or, in a whistle thread or
/// over Tor, first asks with the whole address on screen: in a whistle thread a link can come from
/// anyone who got hold of the thread, and over Tor the page opens outside Tor.
enum LinkTapAction: Equatable {
  case open(String)
  case confirm(String)

  static func of(_ url: String, confirmsLinks: Bool) -> LinkTapAction {
    confirmsLinks ? .confirm(url) : .open(url)
  }

  /// Whether links ask first. Until the conversation is known it may be a whistle, so the link
  /// asks. Over Tor it asks too: the browser reaches the site without Tor.
  static func confirmsLinks(isWhistle: Bool, isConversationLoaded: Bool, torForAll: Bool) -> Bool {
    isWhistle || !isConversationLoaded || torForAll
  }
}

/// The links of a bubble's text as the text view tells them apart: each is a `nyx-link:` URL
/// carrying the index of its `LinkDetector.TextLink`, so a tap that reaches the view's `openURL`
/// is resolved against the links of the text it came from and nothing else. The system never
/// opens one of these itself.
enum LinkTag {
  static let scheme = "nyx-link"

  static func url(index: Int) -> URL? { URL(string: "\(scheme):\(index)") }

  /// The index `url` carries, or nil for any URL this view did not make.
  static func index(of url: URL) -> Int? {
    guard url.scheme == scheme, let index = Int(url.absoluteString.dropFirst(scheme.count + 1)),
      index >= 0
    else { return nil }
    return index
  }

  /// The address behind a tap on `url` in a text with `links`, or nil when `url` is not one of
  /// theirs.
  static func address(of url: URL, in links: [LinkDetector.TextLink]) -> String? {
    guard let index = index(of: url), links.indices.contains(index) else { return nil }
    return links[index].url
  }

  /// The link a bubble offers VoiceOver's "Copy link" for: the one link of a text that has exactly
  /// one. With more, the context menu names each.
  static func onlyLink(in links: [LinkDetector.TextLink]) -> LinkDetector.TextLink? {
    links.count == 1 ? links[0] : nil
  }
}
