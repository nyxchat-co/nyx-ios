/// Every language the app offers, the one selected now marked: nyx-android's
/// `GetAvailableLanguagesUseCase`.
public struct GetAvailableLanguagesUseCase: NoParamsUseCase {
  public enum Result: Sendable, Hashable {
    case success(languages: [Language])
    case error(message: String)
  }

  private let languageRepository: any LanguageRepository

  public init(languageRepository: any LanguageRepository) {
    self.languageRepository = languageRepository
  }

  /// Every failure is `Result.error`, a cancellation included, as Android's catches every
  /// exception.
  public func callAsFunction() async -> Result {
    do {
      let availableLanguages = try await languageRepository.getAvailableLanguages()
      let currentLanguage = try await languageRepository.getCurrentLanguage()

      let languagesWithSelection = availableLanguages.map { language in
        var marked = language
        marked.isSelected = language.code.isSameText(as: currentLanguage.code)
        return marked
      }

      return .success(languages: languagesWithSelection)
    } catch {
      return .error(message: throwableMessage(error) ?? "Failed to get available languages")
    }
  }
}

/// Selects the app's language.
public struct SetLanguageUseCase: UseCase {
  public struct Params: Sendable, Hashable {
    public var languageCode: String

    public init(languageCode: String) {
      self.languageCode = languageCode
    }
  }

  public enum Result: Sendable, Hashable {
    case success
    case error(message: String)
  }

  private let languageRepository: any LanguageRepository

  public init(languageRepository: any LanguageRepository) {
    self.languageRepository = languageRepository
  }

  /// Every failure is `Result.error`, a cancellation included, as Android's catches every
  /// exception. A code the app does not offer is the repository's to handle.
  public func callAsFunction(_ params: Params) async -> Result {
    do {
      if params.languageCode.isBlank {
        return .error(message: "Language code cannot be empty")
      }

      try await languageRepository.setCurrentLanguage(languageCode: params.languageCode)
      return .success
    } catch {
      return .error(message: throwableMessage(error) ?? "Failed to set language")
    }
  }
}
