import Foundation
import NyxDomain
import NyxL10n

/// A language tag as its name in the reader's locale.
///
/// Read from `locale`, the app's language by default (`L10n.locale`), rather than the system's,
/// so it re-resolves when the user changes the app language. Tags arrive as lowercase BCP 47
/// primary tags, so a Serbian reader sees "Engleski" rather than "en".
///
/// `Locale.forLanguageTag(tag).getDisplayLanguage(locale)`: the language of a well-formed tag (its
/// first subtag, two to eight letters, lowercased, "und" naming none), by the name `locale` gives
/// it, or its code when the locale has no name for it, as Java writes an unknown code. A tag with
/// no language, the empty name, falls back to the tag upper-cased. The first character is
/// title-cased in `locale` either way.
func languageDisplayName(_ tag: String, locale: Locale = L10n.locale) -> String {
  let display: String
  if let code = primaryLanguageSubtag(tag) {
    display = locale.localizedString(forLanguageCode: code) ?? code
  } else {
    display = ""
  }
  let name = KotlinText.isBlank(display) ? tag.uppercased(with: locale) : display
  guard let first = name.first else { return name }
  return String(first).capitalized(with: locale) + name.dropFirst()
}

/// The language subtag `Locale.forLanguageTag` reads out of `tag`: the first `-`-separated subtag
/// when it is two to eight ASCII letters, lowercased, and nil when there is none, for an
/// ill-formed tag or "und".
private func primaryLanguageSubtag(_ tag: String) -> String? {
  let first = tag.split(separator: "-", omittingEmptySubsequences: false).first ?? ""
  guard (2...8).contains(first.utf16.count),
    first.unicodeScalars.allSatisfy({ $0.isASCII && $0.properties.isAlphabetic })
  else { return nil }
  let code = first.lowercased()
  return code == "und" ? nil : code
}
