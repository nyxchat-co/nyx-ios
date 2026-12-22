import NyxDomain

/// The Kotlin text rules the Whistles screens apply beyond `KotlinText`'s.
enum WhistleText {
  /// Kotlin's `startsWith(prefix)`, code unit for code unit.
  static func startsWith(_ text: String, _ prefix: String) -> Bool {
    text.utf16.starts(with: prefix.utf16)
  }

  /// `text` unless it is blank: Kotlin's `takeIf { it.isNotBlank() }`.
  static func nonBlank(_ text: String) -> String? {
    KotlinText.isBlank(text) ? nil : text
  }
}
