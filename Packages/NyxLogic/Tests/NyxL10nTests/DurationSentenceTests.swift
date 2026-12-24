import Foundation
import Testing

@testable import NyxL10n

/// The line a chat draws when a timer is set, with the duration the system formats in the
/// duration's dictionary form: every language words it so that form fits.
struct DurationSentenceTests {
  private static let expected: [String: [String]] = [
    "en": [
      "Messages now disappear after 1 week.",
      "Messages now disappear after 2 weeks.",
      "Messages now disappear after 5 weeks.",
      "Messages now disappear after 21 weeks.",
    ],
    "ar": [
      "أصبح اختفاء الرسائل مضبوطًا الآن: أسبوع.",
      "أصبح اختفاء الرسائل مضبوطًا الآن: أسبوعان.",
      "أصبح اختفاء الرسائل مضبوطًا الآن: 5 أسابيع.",
      "أصبح اختفاء الرسائل مضبوطًا الآن: 21 أسبوعًا.",
    ],
    "de": [
      "Verschwindende Nachrichten sind jetzt auf 1 Woche festgelegt.",
      "Verschwindende Nachrichten sind jetzt auf 2 Wochen festgelegt.",
      "Verschwindende Nachrichten sind jetzt auf 5 Wochen festgelegt.",
      "Verschwindende Nachrichten sind jetzt auf 21 Wochen festgelegt.",
    ],
    "es": [
      "Los mensajes ahora desaparecen después de 1 semana.",
      "Los mensajes ahora desaparecen después de 2 semanas.",
      "Los mensajes ahora desaparecen después de 5 semanas.",
      "Los mensajes ahora desaparecen después de 21 semanas.",
    ],
    "fa": [
      "اکنون پیام‌ها پس از ۱ هفته ناپدید می‌شوند.",
      "اکنون پیام‌ها پس از ۲ هفته ناپدید می‌شوند.",
      "اکنون پیام‌ها پس از ۵ هفته ناپدید می‌شوند.",
      "اکنون پیام‌ها پس از ۲۱ هفته ناپدید می‌شوند.",
    ],
    "fr": [
      "Les messages disparaissent désormais après 1 semaine.",
      "Les messages disparaissent désormais après 2 semaines.",
      "Les messages disparaissent désormais après 5 semaines.",
      "Les messages disparaissent désormais après 21 semaines.",
    ],
    "it": [
      "I messaggi ora scompaiono dopo 1 settimana.",
      "I messaggi ora scompaiono dopo 2 settimane.",
      "I messaggi ora scompaiono dopo 5 settimane.",
      "I messaggi ora scompaiono dopo 21 settimane.",
    ],
    "ja": [
      "メッセージは 1週間後に消えます。",
      "メッセージは 2週間後に消えます。",
      "メッセージは 5週間後に消えます。",
      "メッセージは 21週間後に消えます。",
    ],
    "ko": [
      "이제 메시지는 1주 후에 사라집니다.",
      "이제 메시지는 2주 후에 사라집니다.",
      "이제 메시지는 5주 후에 사라집니다.",
      "이제 메시지는 21주 후에 사라집니다.",
    ],
    "pt": [
      "As mensagens agora desaparecem após 1 semana.",
      "As mensagens agora desaparecem após 2 semanas.",
      "As mensagens agora desaparecem após 5 semanas.",
      "As mensagens agora desaparecem após 21 semanas.",
    ],
    "ru": [
      "Исчезновение сообщений теперь настроено: 1 неделя.",
      "Исчезновение сообщений теперь настроено: 2 недели.",
      "Исчезновение сообщений теперь настроено: 5 недель.",
      "Исчезновение сообщений теперь настроено: 21 неделя.",
    ],
    "sr-Latn": [
      "Nestajanje poruka je sada podešeno: 1 nedelja.",
      "Nestajanje poruka je sada podešeno: 2 nedelje.",
      "Nestajanje poruka je sada podešeno: 5 nedelja.",
      "Nestajanje poruka je sada podešeno: 21 nedelja.",
    ],
    "zh-Hans": [
      "消息现在会在 1周后消失。",
      "消息现在会在 2周后消失。",
      "消息现在会在 5周后消失。",
      "消息现在会在 21周后消失。",
    ],
  ]

  @Test("the timer line reads right for 1, 2, 5 and 21 weeks in every language")
  func timerLine() {
    var found: [String: [String]] = [:]
    for language in AppLanguage.allCases {
      found[language.rawValue] = [1, 2, 5, 21].map { weeks in
        let duration = Duration.seconds(weeks * 604_800)
          .formatted(.units(allowed: [.weeks], width: .wide).locale(language.locale))
        return Localizer.shared.string(
          .chatTimerSetUnknown, in: language, arguments: [duration])
      }
    }
    #expect(found == Self.expected)
  }
}
