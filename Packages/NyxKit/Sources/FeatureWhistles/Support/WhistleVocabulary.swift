import Foundation
import NyxL10n

/// The kinds and topics the signed directory may name, in the order the screens list them. A key
/// outside these, from a directory newer than the app, has no label and is left out.
enum WhistleVocabulary {
  static let kinds = ["media", "ngo", "public_body", "company", "union", "legal"]

  static let topics = [
    "corruption", "public_procurement", "finance", "environment", "health", "food_product_safety",
    "consumer", "privacy_tech", "labour", "human_rights", "justice_police", "security_defence",
    "politics", "education", "transport",
  ]

  static func kindLabel(_ kind: String) -> String? {
    guard kinds.contains(kind) else { return nil }
    return L10nKey(rawValue: "whistles_kind_\(kind)").map { L10n.string($0) }
  }

  static func topicLabel(_ topic: String) -> String? {
    guard topics.contains(topic) else { return nil }
    return L10nKey(rawValue: "whistles_topic_\(topic)").map { L10n.string($0) }
  }
}

/// A region code as its name in the reader's locale, or the code when the locale has no name.
func countryDisplayName(_ code: String, locale: Locale = L10n.locale) -> String {
  locale.localizedString(forRegionCode: code) ?? code
}
