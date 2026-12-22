import Foundation
import Testing

/// The `loc-key` of the mediator's APNs alert. The system looks it up in the main app bundle's
/// `Localizable` strings when the notification service extension has not replaced the alert, so
/// the app's own catalog holds it in every language the app ships, with nyx-android's texts.
@Suite
struct ApnsAlertLocKeyTests {
  static let locKey = "notification_new_message"

  /// `notification_new_message` in nyx-android's `values*/strings_notifications.xml`.
  static let androidTexts: [String: String] = [
    "en": "New message", "de": "Neue Nachricht", "es": "Nuevo mensaje", "fr": "Nouveau message",
    "it": "Nuovo messaggio", "ja": "新しいメッセージ", "ko": "새 메시지", "pt": "Nova mensagem",
    "ru": "Новое сообщение", "sr-Latn": "Nova poruka", "zh-Hans": "新消息",
    "ar": "رسالة جديدة", "fa": "پیام جدید",
  ]

  @Test("should hold the alert's loc-key in the app bundle's catalog in every shipped language")
  func appCatalogHoldsTheLocKey() throws {
    let data = try Data(contentsOf: repositoryRoot.appending(path: "App/Localizable.xcstrings"))
    let catalog = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    let strings = try #require(catalog["strings"] as? [String: [String: Any]])
    let localizations = try #require(
      strings[Self.locKey]?["localizations"] as? [String: [String: Any]])
    let shipped = try #require(
      try propertyList("App/Info.plist")["CFBundleLocalizations"] as? [String])

    let texts = localizations.compactMapValues { ($0["stringUnit"] as? [String: String])?["value"] }

    #expect(Set(shipped) == Set(Self.androidTexts.keys))
    #expect(texts == Self.androidTexts)
  }
}
