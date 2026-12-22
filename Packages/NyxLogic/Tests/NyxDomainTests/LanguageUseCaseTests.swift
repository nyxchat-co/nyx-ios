import NyxFoundation
import NyxLogicTestSupport
import Testing

@testable import NyxDomain

/// `GetAvailableLanguagesUseCase` and `SetLanguageUseCase`: the current language marked among the
/// offered ones, a blank code refused before the repository, and a failure as an error result.
/// Ported from nyx-android's `GetAvailableLanguagesUseCaseTest` and `SetLanguageUseCaseTest`.
@Suite(.timeLimit(.minutes(1)))
struct LanguageUseCaseTests {
  private let languageRepository = FakeLanguageRepository()

  private let sampleLanguages = [
    Language(code: "en", displayName: "English", isSelected: false),
    Language(code: "es", displayName: "Español", isSelected: false),
    Language(code: "fr", displayName: "Français", isSelected: false),
  ]

  private func getAvailableLanguages() async -> GetAvailableLanguagesUseCase.Result {
    await GetAvailableLanguagesUseCase(languageRepository: languageRepository)()
  }

  private func setLanguage(_ code: String) async -> SetLanguageUseCase.Result {
    await SetLanguageUseCase(languageRepository: languageRepository)(.init(languageCode: code))
  }

  private func stub(available: [Language], current: Language) {
    languageRepository.stub {
      $0.getAvailableLanguages = { available }
      $0.getCurrentLanguage = { current }
    }
  }

  private func languages(of result: GetAvailableLanguagesUseCase.Result) -> [Language]? {
    if case .success(let languages) = result { return languages }
    return nil
  }

  private var setCalls: [FakeLanguageRepository.Call] {
    languageRepository.calls.filter {
      if case .setCurrentLanguage = $0 { return true }
      return false
    }
  }

  // MARK: GetAvailableLanguagesUseCase

  @Test("successful operation returns available languages with current selection marked")
  func marksTheCurrentLanguage() async throws {
    stub(
      available: sampleLanguages,
      current: Language(code: "es", displayName: "Español", isSelected: true))

    let languages = try #require(languages(of: await getAvailableLanguages()), "Should succeed")

    #expect(languages.count == 3, "Should return all languages")
    let english = try #require(languages.first { $0.code == "en" }, "Should have English")
    let spanish = try #require(languages.first { $0.code == "es" }, "Should have Spanish")
    let french = try #require(languages.first { $0.code == "fr" }, "Should have French")
    #expect(!english.isSelected, "English should not be selected")
    #expect(spanish.isSelected, "Spanish should be selected")
    #expect(!french.isSelected, "French should not be selected")
  }

  @Test("empty language list is handled correctly")
  func emptyList() async throws {
    stub(available: [], current: Language(code: "en", displayName: "English", isSelected: true))

    let languages = try #require(
      languages(of: await getAvailableLanguages()), "Should succeed with empty list")

    #expect(languages.isEmpty, "Should return empty list")
  }

  @Test("current language not in available list does not crash")
  func currentNotOffered() async throws {
    stub(
      available: sampleLanguages,
      current: Language(code: "de", displayName: "Deutsch", isSelected: true))

    let languages = try #require(languages(of: await getAvailableLanguages()), "Should succeed")

    #expect(languages.count == 3, "Should return all languages")
    #expect(!languages.contains { $0.isSelected }, "No languages should be selected")
  }

  @Test("repository exception returns error result")
  func availableThrows() async {
    languageRepository.stub {
      $0.getAvailableLanguages = { throw TestFailure("Database connection failed") }
    }

    let result = await getAvailableLanguages()

    #expect(result == .error(message: "Database connection failed"))
  }

  @Test("current language repository exception returns error result")
  func currentThrows() async {
    languageRepository.stub {
      $0.getAvailableLanguages = { [sampleLanguages] in sampleLanguages }
      $0.getCurrentLanguage = { throw TestFailure("Preferences access denied") }
    }

    let result = await getAvailableLanguages()

    #expect(result == .error(message: "Preferences access denied"))
  }

  @Test("null exception message provides fallback error")
  func messagelessAvailableError() async {
    languageRepository.stub { $0.getAvailableLanguages = { throw MessagelessFailure() } }

    let result = await getAvailableLanguages()

    #expect(result == .error(message: "Failed to get available languages"))
  }

  @Test("selection state is correctly mapped for multiple calls")
  func selectionAcrossCalls() async throws {
    stub(
      available: sampleLanguages,
      current: Language(code: "en", displayName: "English", isSelected: true))

    let firstCall = try #require(
      languages(of: await getAvailableLanguages()), "First call should succeed")
    #expect(
      firstCall.first { $0.code == "en" }?.isSelected == true,
      "English should be selected in first call")

    stub(
      available: sampleLanguages,
      current: Language(code: "fr", displayName: "Français", isSelected: true))

    let secondCall = try #require(
      languages(of: await getAvailableLanguages()), "Second call should succeed")
    let englishSecond = try #require(secondCall.first { $0.code == "en" })
    let frenchSecond = try #require(secondCall.first { $0.code == "fr" })
    #expect(!englishSecond.isSelected, "English should not be selected in second call")
    #expect(frenchSecond.isSelected, "French should be selected in second call")
  }

  // MARK: SetLanguageUseCase

  @Test("any language code is passed to the repository, which does the validating")
  func setsEachCode() async {
    let codes = [
      "en", "fr", "de", "it", "pt", "zh", "ja", "ko", "ru", "sr", "es", "xyz", "en-US", "es-ES",
      "fr-CA", "zh-CN", "pt-BR",
    ]
    for code in codes {
      #expect(await setLanguage(code) == .success, "Should succeed for \(code)")
    }

    #expect(setCalls == codes.map { .setCurrentLanguage(languageCode: $0) })
  }

  @Test("an empty or blank language code returns validation error", arguments: ["", "   "])
  func emptyCode(code: String) async {
    let result = await setLanguage(code)

    #expect(result == .error(message: "Language code cannot be empty"))
    #expect(setCalls.isEmpty)
  }

  @Test("repository exception returns error result")
  func setThrows() async {
    languageRepository.stub {
      $0.setCurrentLanguage = { _ in throw TestFailure("Preferences write failed") }
    }

    let result = await setLanguage("fr")

    #expect(result == .error(message: "Preferences write failed"))
    #expect(setCalls == [.setCurrentLanguage(languageCode: "fr")])
  }

  @Test("null exception message provides fallback error")
  func messagelessSetError() async {
    languageRepository.stub { $0.setCurrentLanguage = { _ in throw MessagelessFailure() } }

    let result = await setLanguage("de")

    #expect(result == .error(message: "Failed to set language"))
    #expect(setCalls == [.setCurrentLanguage(languageCode: "de")])
  }

  @Test("case sensitive language codes are preserved")
  func caseKept() async {
    let codes = ["EN", "Es", "fr", "DE"]
    for code in codes {
      #expect(await setLanguage(code) == .success, "Should succeed for \(code)")
    }

    #expect(setCalls == codes.map { .setCurrentLanguage(languageCode: $0) })
  }

  // MARK: Not on Android

  @Test("should mark the current language by the code's code units, as Kotlin's == compares")
  func marksByCodeUnits() async throws {
    // "e\u{301}" and "\u{E9}" are the same text to Swift's ==, two codes to Kotlin's
    stub(
      available: [Language(code: "e\u{301}", displayName: "Decomposed")],
      current: Language(code: "\u{E9}", displayName: "Composed", isSelected: true))

    let languages = try #require(languages(of: await getAvailableLanguages()))

    #expect(!languages.contains { $0.isSelected })
  }

  @Test("should report a cancellation as an error, as Android's catch-all does")
  func cancellationIsAnError() async {
    languageRepository.stub { $0.setCurrentLanguage = { _ in throw CancellationError() } }

    #expect(await setLanguage("fr") == .error(message: "Failed to set language"))
  }
}
