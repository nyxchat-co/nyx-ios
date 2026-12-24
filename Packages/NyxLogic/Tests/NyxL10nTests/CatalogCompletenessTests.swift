import Foundation
import Testing

@testable import NyxL10n

/// Pins `Localizable.xcstrings` as `scripts/l10n/android_to_xcstrings.py` writes it from the
/// Android resources: every key translated into the 13 languages (but the untranslatable ones),
/// the same format arguments in every language, the plural categories each language needs, and
/// every string resolving from the built bundle.
struct CatalogCompletenessTests {
  /// The CLDR plural categories each language uses for whole numbers.
  static let pluralCategories: [AppLanguage: Set<String>] = [
    .english: ["one", "other"],
    .german: ["one", "other"],
    .spanish: ["one", "many", "other"],
    .french: ["one", "many", "other"],
    .italian: ["one", "many", "other"],
    .portuguese: ["one", "many", "other"],
    .russian: ["one", "few", "many", "other"],
    .serbian: ["one", "few", "other"],
    .japanese: ["other"],
    .korean: ["other"],
    .chinese: ["other"],
    .arabic: ["zero", "one", "two", "few", "many", "other"],
    .persian: ["one", "other"],
  ]

  @Test("the catalog is in English and the 12 other languages the app ships")
  func languages() throws {
    let catalog = try Catalog.localizable()
    let languages = Set(
      catalog.strings.values.flatMap { $0.localizations.map { Array($0.keys) } ?? [] }
    )
    #expect(catalog.sourceLanguage == "en")
    #expect(languages == Set(AppLanguage.allCases.map(\.rawValue)))
  }

  @Test("the generated keys are the catalog's strings and plurals")
  func generatedKeys() throws {
    let catalog = try Catalog.localizable()
    let plurals = catalog.strings.filter { $0.value.localizations?["en"]?.variations != nil }
    let strings = catalog.strings.filter { $0.value.localizations?["en"]?.stringUnit != nil }
    #expect(Set(strings.keys) == Set(L10nKey.allCases.map(\.rawValue)))
    #expect(Set(plurals.keys) == Set(L10nPluralKey.allCases.map(\.rawValue)))
    #expect(strings.count + plurals.count == catalog.strings.count)
  }

  @Test("every key is translated into every language, but the untranslatable ones")
  func everyKeyTranslated() throws {
    let catalog = try Catalog.localizable()
    var untranslated: [String] = []
    for (key, entry) in catalog.strings where entry.shouldTranslate != false {
      for language in AppLanguage.allCases {
        let units = Self.units(of: entry.localizations?[language.rawValue])
        let translated = units.allSatisfy { $0.state == "translated" && !$0.value.isEmpty }
        if units.isEmpty || !translated {
          untranslated.append("\(language.rawValue): \(key)")
        }
      }
    }
    let report = untranslated.sorted().joined(separator: "\n")
    #expect(untranslated.isEmpty, "untranslated:\n\(report)")
  }

  @Test("an untranslatable key is in English only")
  func untranslatableKeys() throws {
    let catalog = try Catalog.localizable()
    let untranslatable = catalog.strings.filter { $0.value.shouldTranslate == false }
    // Android marked two debug strings untranslatable, and both are gone; the generator still
    // writes a `translatable="false"` string in English only
    #expect(untranslatable.isEmpty)
    for (key, entry) in untranslatable {
      #expect(entry.localizations.map { Array($0.keys) } == ["en"], "\(key)")
    }
  }

  @Test("every language has the format arguments of English, of the same types")
  func placeholdersMatchEnglish() throws {
    let catalog = try Catalog.localizable()
    var mismatches: [String] = []
    for (key, entry) in catalog.strings {
      guard let english = Self.units(of: entry.localizations?["en"]).last else { continue }
      let expected = Placeholder.all(in: english.value)
      for language in AppLanguage.allCases {
        // A plural's "one" may leave the number out, as Android's "Delete message?" does
        for unit in Self.units(of: entry.localizations?[language.rawValue]) {
          let found = Placeholder.all(in: unit.value)
          if !found.isEmpty && found != expected {
            mismatches.append("\(language.rawValue): \(key): \(unit.value)")
          }
        }
      }
    }
    let report = mismatches.sorted().joined(separator: "\n")
    #expect(mismatches.isEmpty, "mismatched arguments:\n\(report)")
  }

  @Test("every format argument is %@ or %lld, none left in Android's form")
  func placeholderTypes() throws {
    let catalog = try Catalog.localizable()
    let units = catalog.strings.values.flatMap { entry in
      entry.localizations?.values.flatMap { Self.units(of: $0) } ?? []
    }
    let types = Set(units.flatMap { Placeholder.all(in: $0.value).map(\.type) })
    #expect(types == ["@", "lld"])
  }

  @Test("every plural variant formats in its count alone, as one %lld or none")
  func pluralPlaceholders() throws {
    let catalog = try Catalog.localizable()
    let count = Placeholder(position: 1, type: "lld")
    var wrong: [String] = []
    for key in L10nPluralKey.allCases {
      let localizations = try #require(catalog.strings[key.rawValue]?.localizations)
      for (language, localization) in localizations {
        for unit in Self.units(of: localization)
        where ![[], [count]].contains(Placeholder.all(in: unit.value)) {
          wrong.append("\(language): \(key.rawValue): \(unit.value)")
        }
      }
    }
    let report = wrong.sorted().joined(separator: "\n")
    #expect(wrong.isEmpty, "a plural variant with other arguments than its count:\n\(report)")
  }

  @Test("every plural has the categories its language needs, and no other")
  func pluralCategoriesPerLanguage() throws {
    let catalog = try Catalog.localizable()
    var wrong: [String] = []
    for key in L10nPluralKey.allCases {
      let localizations = try #require(catalog.strings[key.rawValue]?.localizations)
      for language in AppLanguage.allCases {
        let variants = localizations[language.rawValue]?.variations?.plural ?? [:]
        let categories = Set(variants.keys)
        if categories != Self.pluralCategories[language] {
          wrong.append("\(language.rawValue): \(key.rawValue): \(categories.sorted())")
        }
      }
    }
    #expect(wrong.isEmpty, "wrong categories:\n\(wrong.joined(separator: "\n"))")
  }

  @Test("the built bundle has every string and plural in every language")
  func bundleResolvesEveryKey() throws {
    let localizer = try isolatedLocalizer()
    var missing: [String] = []
    let keys = L10nKey.allCases.map(\.rawValue)
    for language in AppLanguage.allCases {
      for key in keys + L10nPluralKey.allCases.map(\.rawValue)
      where localizer.format(key, in: language) == nil {
        missing.append("\(language.rawValue): \(key)")
      }
    }
    #expect(missing.isEmpty, "missing from the bundle:\n\(missing.joined(separator: "\n"))")
  }

  @Test(
    "the language's plural rules pick the variant",
    arguments: [
      (AppLanguage.english, 1, "1 second"),
      (.english, 2, "2 seconds"),
      (.russian, 1, "1 секунду"),
      (.russian, 3, "3 секунды"),
      (.russian, 5, "5 секунд"),
      (.russian, 11, "11 секунд"),
      (.russian, 21, "21 секунду"),
      (.japanese, 1, "1秒"),
      (.arabic, 1, "ثانية واحدة"),
      (.arabic, 2, "ثانيتين"),
      (.arabic, 5, "5 ثوانٍ"),
      (.arabic, 11, "11 ثانية"),
      (.persian, 1, "۱ ثانیه"),
    ]
  )
  func pluralRules(language: AppLanguage, count: Int, expected: String) throws {
    let localizer = try isolatedLocalizer()
    #expect(localizer.plural(.lockoutSeconds, count: count, in: language) == expected)
  }

  @Test(
    "a plural with an indexed argument picks the variant too",
    arguments: [(1, "Čuva se 1 dan"), (3, "Čuva se 3 dana"), (5, "Čuva se 5 dana")]
  )
  func indexedPlural(count: Int, expected: String) throws {
    let localizer = try isolatedLocalizer()
    #expect(localizer.plural(.whistlesOrgRetentionDays, count: count, in: .serbian) == expected)
  }

  @Test(
    "integers in a string have no digit grouping, as on Android",
    arguments: AppLanguage.allCases
  )
  func noDigitGrouping(language: AppLanguage) throws {
    let localizer = try isolatedLocalizer()
    let text = localizer.string(.whistlesStartErrorTooLong, in: language, arguments: [16_000])
    #expect(text.contains("16000"), "\(language.rawValue): \(text)")
  }

  @Test("string arguments are formatted in by position")
  func stringArguments() throws {
    let localizer = try isolatedLocalizer()
    let text = localizer.string(.settingsAboutVersionValue, in: .german, arguments: ["1.4.2", 87])
    #expect(text == "1.4.2 (87)")
  }

  /// The string units of a localization: the one of a string, or one per plural variant.
  static func units(of localization: Catalog.Localization?) -> [Catalog.StringUnit] {
    guard let localization else { return [] }
    if let unit = localization.stringUnit { return [unit] }
    let variants = localization.variations?.plural ?? [:]
    return variants.keys.sorted().compactMap { variants[$0]?.stringUnit }
  }
}
