import NyxL10n
import SwiftUI

/// Up to two initials of an organisation's name (`orgInitials` of `OrgLogo.kt`): the first letter,
/// upper-cased, of each of the first two words that have one, "?" when none has.
///
/// The name is trimmed of Kotlin's whitespace and split at each space, tab, line feed, hyphen and
/// underscore; a word without letters, such as "—" or an emoji, is skipped, and every other word
/// counts, a leading "The" included. A letter is a UTF-16 code unit Java's `Character.isLetter`
/// accepts, as Kotlin's `Char.isLetter` tests it.
public func orgInitials(_ name: String) -> String {
  let units = Array(name.utf16)
  let start = units.firstIndex { !AvatarInitials.isKotlinWhitespace($0) } ?? units.endIndex
  let end = units.lastIndex { !AvatarInitials.isKotlinWhitespace($0) } ?? units.startIndex
  guard start <= end, start < units.endIndex else {
    return "?"
  }
  let separators: Set<UInt16> = [0x20, 0x09, 0x0A, 0x2D, 0x5F]
  let letters = units[start...end]
    .split(omittingEmptySubsequences: true) { separators.contains($0) }
    .compactMap { word in
      word.lazy.compactMap(Unicode.Scalar.init).first(where: AvatarInitials.isJavaLetter)
        .map { String(Character($0)).uppercased() }
    }
  return letters.isEmpty ? "?" : letters.prefix(2).joined()
}

/// An organisation's logo, falling back to its initials, inside the glass ring of
/// `GlassButton` (`AvatarRing`).
///
/// Not `AvatarImage`, which takes initials from a person's name: a logo is artwork the
/// organisation supplies, and its fallback is `titleMedium` initials in `onContent`. The initials show while the logo loads and for good when it has
/// none or it fails. The logo loads through the environment's `RemoteImageLoading`, which the app
/// sets to a fetcher of the mediator's origin alone (`OrgLogoFetcher`); with none set, only the
/// initials show.
public struct OrgLogo: View {
  /// `WhistleDefaults.SURFACE_ALPHA`.
  static let surfaceAlpha = WhistleDefaults.surfaceAlpha
  /// The scheme of the one kind of logo URL `OrgLogo.kt` loads, `HTTPS_PREFIX`.
  nonisolated static let httpsPrefix = "https://"

  /// The URL of `logoUrl` when it is one `OrgLogo.kt` loads (its `safeLogoUrl`), and nil for none
  /// or any other: the directory only ever publishes absolute https URLs on the mediator origin,
  /// so anything else is a malformed entry rather than a logo, and fetching it would be a
  /// plaintext request that names the organisation the device is looking at. The prefix is
  /// matched as Kotlin's `startsWith` does, case for case.
  public nonisolated static func safeLogoURL(_ logoUrl: String?) -> URL? {
    guard let logoUrl, logoUrl.utf8.starts(with: httpsPrefix.utf8) else { return nil }
    return URL(string: logoUrl)
  }

  let name: String
  let logoURL: URL?
  let size: CGFloat
  let cornerRadius: CGFloat
  let contentDescription: String?
  let onList: Bool

  @State private var loadedURL: URL?

  /// A logo VoiceOver reads as "Logo of `name`" (`content_desc_org_logo`).
  public init(
    name: String,
    logoURL: URL?,
    size: CGFloat = NyxDimensions.orgLogoSize,
    cornerRadius: CGFloat = NyxDimensions.cornerRadiusXLarge,
    onList: Bool = false
  ) {
    self.init(
      name: name,
      logoURL: logoURL,
      size: size,
      cornerRadius: cornerRadius,
      contentDescription: L10n.string(.contentDescOrgLogo, name),
      onList: onList
    )
  }

  /// A logo VoiceOver reads as `contentDescription`, or skips when it is nil.
  public init(
    name: String,
    logoURL: URL?,
    size: CGFloat = NyxDimensions.orgLogoSize,
    cornerRadius: CGFloat = NyxDimensions.cornerRadiusXLarge,
    contentDescription: String?,
    onList: Bool = false
  ) {
    self.name = name
    self.logoURL = logoURL
    self.size = size
    self.cornerRadius = cornerRadius
    self.contentDescription = contentDescription
    self.onList = onList
  }

  public var body: some View {
    AvatarRing(size: size, cornerRadius: cornerRadius, onList: onList) { inner in
      ZStack {
        if logoURL == nil || loadedURL != logoURL {
          Text(orgInitials(name))
            .nyxTextStyle(ComponentTextStyles.orgInitials)
        }
        if let logoURL {
          RemoteImage(url: logoURL, size: inner, label: contentDescription) { loaded in
            loadedURL = loaded ? logoURL : nil
          }
        }
      }
    }
  }
}

#Preview("OrgLogo") {
  HStack(spacing: NyxDimensions.spacingMedium) {
    OrgLogo(name: "The Daily Desk", logoURL: nil)
    OrgLogo(name: "— 123", logoURL: nil)
    OrgLogo(name: "Reuters", logoURL: nil, size: NyxDimensions.orgLogoSizeLarge)
  }
  .frame(maxWidth: .infinity, maxHeight: .infinity)
  .background(NyxPalette.dark.background)
  .nyxTheme()
}
