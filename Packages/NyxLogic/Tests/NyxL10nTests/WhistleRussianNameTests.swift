import Testing

@testable import NyxL10n

/// A whistle is an «обращение» in Russian. «Сообщения» is what Messages is called, so a tab or a
/// title with that word cannot be told apart from it, and the English «Whistle» is not left in a
/// sentence. nyx-android's `WhistleRussianNameTest`, with the iOS-only texts beside its own.
struct WhistleRussianNameTests {
  @Test("the Whistles tab, its title and states, and the keyboard note, have their own word")
  func ownWord() throws {
    let catalog = try Catalog.localizable()

    let russian = { (key: String) in
      catalog.strings[key]?.localizations?[AppLanguage.russian.rawValue]?.stringUnit?.value
    }
    #expect(russian("nav_whistles") == "Обращения")
    #expect(russian("whistles_title") == "Обращения")
    #expect(russian("content_desc_no_whistles") == "Нет обращений")
    #expect(russian("whistles_load_failed_title") == "Не удалось загрузить обращения")
    #expect(russian("error_whistles_load_failed") == "Не удалось загрузить обращения.")
    let keyboard = try #require(russian("settings_privacy_incognito_keyboard_description"))
    #expect(keyboard.hasSuffix("В обращениях так всегда."))
  }

  @Test("no Russian text leaves the English name in")
  func noEnglishName() throws {
    let catalog = try Catalog.localizable()

    let left = catalog.strings.compactMap { key, entry -> String? in
      let text = entry.localizations?[AppLanguage.russian.rawValue]?.stringUnit?.value ?? ""
      return text.contains(#/[Ww]histles?\b|[Вв]истл/#) ? key : nil
    }

    #expect(catalog.strings.count > 500, "the catalog was not read")
    #expect(left.sorted() == [])
  }
}
