import Foundation

/// The one kind of link the Whistles screens let leave the app: an https URL, opened in the
/// system's browser only after the source has confirmed it (`ExternalLinkConfirmationModal`).
///
/// Links go over TLS or they are not offered: the directory only ever publishes https, so anything
/// else is a malformed entry rather than a user choice. Android's `HTTPS_PREFIX` check, matched
/// as Kotlin's `startsWith` matches it, case for case.
enum ExternalLink {
  /// `HTTPS_PREFIX`.
  static let httpsPrefix = "https://"

  /// `link` when it is https, nil otherwise: `takeIf { it.startsWith(HTTPS_PREFIX) }`.
  static func httpsOnly(_ link: String) -> String? {
    WhistleText.startsWith(link, httpsPrefix) ? link : nil
  }

  /// The URL to hand the browser once `link` has been confirmed, or nil for one that is not
  /// https or does not read as a URL, which then fails quietly, as Android's `openUri` failure
  /// does: the link is a courtesy.
  static func urlToOpen(_ link: String) -> URL? {
    guard httpsOnly(link) != nil, let url = URL(string: link), url.scheme == "https" else {
      return nil
    }
    return url
  }
}
